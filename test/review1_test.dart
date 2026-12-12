import 'dart:convert';
import 'dart:io';

import 'package:dox_core/dox_core.dart';
import 'package:dox_core/testing.dart';
import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

import 'support/app.dart';
import 'support/receiver.dart';
import 'support/tracing.dart';

IdGenerator ids = IdGenerator();

Span newSpan() => Span(
  traceId: ids.traceId(),
  spanId: ids.spanId(),
  name: 'work',
  kind: SpanKind.internal,
  startMicros: 1765500000000000,
  endMicros: 1765500000001000,
);

OtlpExporter exporterTo(Uri url, StringSink errors, {SpanBuffer? buffer}) =>
    OtlpExporter(
      url: url,
      client: DoxHttpClient(),
      encoder: OtlpEncoder(serviceName: 't'),
      buffer: buffer ?? SpanBuffer(),
      interval: const Duration(milliseconds: 20),
      errors: errors,
    );

Future<void> close(OtlpExporter e) async {
  await e.shutdown();
  e.client.close();
}

void main() {
  group('1: error data', () {
    test('the text of an error is not sent by default', () async {
      Tracing t = await Tracing.start();
      t.inTrace(
        () => t.tracer.recordException(
          StateError('Key (email)=(alice@x.com) already exists.'),
          StackTrace.current,
        ),
      );
      t.tracer.end(t.root);
      Map<String, Object?> span = (await t.spans()).single;
      expect('$span', isNot(contains('alice@x.com')));
      Map<String, Object?> event =
          (span['events'] as List<Object?>).single as Map<String, Object?>;
      Map<String, Object?> a = attributesOf(event);
      expect(a['exception.type'], 'StateError');
      expect(a.containsKey('exception.message'), isFalse);
      expect(attributesOf(span)['error.type'], 'StateError');
      expect(span['status'], <String, Object?>{'code': 2});
    });

    test(
      'with captureExceptionMessage the text is sent, cut to 4 KB',
      () async {
        Tracing t = await Tracing.start(
          (String endpoint) => OtelConfig(
            enabled: true,
            endpoint: endpoint,
            captureExceptionMessage: true,
          ),
        );
        t.inTrace(
          () => t.tracer.recordException(
            StateError('m' * 10000),
            StackTrace.current,
          ),
        );
        t.tracer.end(t.root);
        Map<String, Object?> span = (await t.spans()).single;
        Map<String, Object?> event =
            (span['events'] as List<Object?>).single as Map<String, Object?>;
        expect(attributesOf(event)['exception.message'], hasLength(4096));
        expect(
          (span['status'] as Map<String, Object?>).containsKey('message'),
          isFalse,
        );
      },
    );

    test('a 100 KB stack trace still gives an exported span', () async {
      Tracing t = await Tracing.start(null, SpanBuffer(maxBytes: 64 * 1024));
      t.inTrace(
        () => t.tracer.recordException(
          StateError('x'),
          StackTrace.fromString('s' * 100000),
        ),
      );
      t.tracer.end(t.root);
      Map<String, Object?> span = (await t.spans()).single;
      Map<String, Object?> event =
          (span['events'] as List<Object?>).single as Map<String, Object?>;
      expect(attributesOf(event)['exception.stacktrace'], hasLength(16 * 1024));
    });
  });

  group('2: numbers out of range', () {
    test('the exporter refuses a batch size under 1 and negative times', () {
      Uri url = Uri.parse('http://127.0.0.1:1/v1/traces');
      DoxHttpClient client = DoxHttpClient();
      addTearDown(client.close);
      OtlpExporter make({
        int batchSize = 1,
        Duration interval = const Duration(seconds: 1),
        Duration timeout = const Duration(seconds: 1),
        Duration maxBackoff = const Duration(seconds: 1),
      }) => OtlpExporter(
        url: url,
        client: client,
        encoder: OtlpEncoder(serviceName: 't'),
        buffer: SpanBuffer(),
        batchSize: batchSize,
        interval: interval,
        timeout: timeout,
        maxBackoff: maxBackoff,
      );
      expect(() => make(batchSize: 0), throwsArgumentError);
      expect(
        () => make(interval: const Duration(seconds: -1)),
        throwsArgumentError,
      );
      expect(
        () => make(timeout: const Duration(seconds: -1)),
        throwsArgumentError,
      );
      expect(
        () => make(maxBackoff: const Duration(seconds: -1)),
        throwsArgumentError,
      );
      make();
    });

    test('the config refuses numbers out of range', () {
      expect(() => OtelConfig(maxBatchSpans: 0), throwsArgumentError);
      expect(() => OtelConfig(maxQueueSpans: 0), throwsArgumentError);
      expect(() => OtelConfig(maxQueueBytes: 0), throwsArgumentError);
      expect(() => OtelConfig(sampleRatio: 1.5), throwsArgumentError);
      expect(() => OtelConfig(sampleRatio: double.nan), throwsArgumentError);
      expect(
        () => OtelConfig(maxExceptionMessageLength: -1),
        throwsArgumentError,
      );
      expect(() => OtelConfig(maxStackTraceLength: -1), throwsArgumentError);
      expect(() => OtelConfig(maxQueryTextLength: -1), throwsArgumentError);
      expect(
        () => OtelConfig(exportInterval: const Duration(seconds: -1)),
        throwsArgumentError,
      );
      expect(
        () => OtelConfig(exportTimeout: const Duration(seconds: -1)),
        throwsArgumentError,
      );
    });
  });

  group('3, 4, 7: exporter', () {
    late Receiver receiver;
    setUp(() async => receiver = await Receiver.start());
    tearDown(() => receiver.close());

    test('rejectedSpans over the batch size is clamped', () async {
      receiver.answers.add(
        Answer(
          200,
          body: jsonEncode(<String, Object>{
            'partialSuccess': <String, Object>{'rejectedSpans': 10},
          }),
        ),
      );
      OtlpExporter e = exporterTo(receiver.tracesUrl, StringBuffer());
      e.add(newSpan());
      await receiver.waitFor(1);
      await until(() => e.dropped > 0);
      expect(e.exported, 0);
      expect(e.dropped, 1);
      await close(e);
    });

    test('Retry-After is the shortest wait, jitter only above it', () async {
      receiver.answers.add(
        const Answer(503, headers: <String, String>{'retry-after': '2'}),
      );
      OtlpExporter e = exporterTo(receiver.tracesUrl, StringBuffer());
      e.add(newSpan());
      await receiver.waitFor(2, limit: const Duration(seconds: 5));
      Duration gap = receiver.requests[1].at.difference(
        receiver.requests[0].at,
      );
      expect(gap, greaterThanOrEqualTo(const Duration(milliseconds: 1950)));
      await close(e);
    });

    test('a span dropped for its size sets no timer', () async {
      OtlpExporter e = exporterTo(
        receiver.tracesUrl,
        StringBuffer(),
        buffer: SpanBuffer(maxBytes: 300),
      );
      e.add(newSpan()..attributes.add(Attribute.string('big', 'x' * 1000)));
      expect(e.dropped, 1);
      expect(e.hasTimer, isFalse);
      e.add(newSpan());
      expect(e.hasTimer, isTrue);
      await close(e);
    });

    test('the shutdown line is always written', () async {
      ServerSocket free = await ServerSocket.bind('127.0.0.1', 0);
      int port = free.port;
      await free.close();
      StringBuffer errors = StringBuffer();
      OtlpExporter e = exporterTo(
        Uri.parse('http://127.0.0.1:$port/v1/traces'),
        errors,
      );
      e.add(newSpan());
      await until(() => errors.isNotEmpty);
      await close(e);
      List<String> lines = '$errors'.trim().split('\n');
      expect(lines, hasLength(2));
      expect(lines.last, contains('shutdown'));
      expect(e.dropped, 1);
    });
  });

  test('5: a second setup in one isolate: one middleware, one span', () async {
    Receiver receiver = await Receiver.start();
    DoxTestClient client = await DoxTestClient.start(
      testApp(receiver.endpoint),
    );
    OtelProvider provider = Dox().doxProviders.whereType<OtelProvider>().single;
    OtelTracer first = provider.tracer!;
    provider.setup();
    expect(provider.tracer, isNot(same(first)));
    expect(GlobalMiddleware.items.whereType<Object>(), hasLength(1));
    await client.get('/users/1');
    await until(() => receiver.spans.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(
      receiver.spans.where((Map<String, Object?> s) => s['kind'] == 2),
      hasLength(1),
    );
    await client.close();
    await receiver.close();
  });

  test('8: env headers merge; the later wins, any case', () {
    expect(
      OtelConfig.mergeHeaders(
        const <OtelHeader>[OtelHeader('X-Key', 'a'), OtelHeader('b', '1')],
        const <OtelHeader>[OtelHeader('x-key', 'c')],
      ),
      const <OtelHeader>[OtelHeader('b', '1'), OtelHeader('x-key', 'c')],
    );
  });
}

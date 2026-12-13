import 'dart:async';
import 'dart:io';

import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

import 'support/receiver.dart';

IdGenerator ids = IdGenerator();

Span newSpan([String name = 'work']) => Span(
  traceId: ids.traceId(),
  spanId: ids.spanId(),
  name: name,
  kind: SpanKind.internal,
  startMicros: 1765500000000000,
  endMicros: 1765500000001000,
);

/// counts the spans it encodes
class CountingEncoder extends OtlpEncoder {
  CountingEncoder() : super(serviceName: 'test');

  int encoded = 0;

  @override
  int writeRecord(Span span) {
    encoded++;
    return super.writeRecord(span);
  }
}

/// one exporter of a test, with its own client and error lines
class Setup {
  Setup(
    Uri url, {
    Duration interval = const Duration(milliseconds: 50),
    int batchSize = 512,
    SpanBuffer? buffer,
    List<OtelHeader> headers = const <OtelHeader>[],
    OtlpEncoder? encoder,
  }) : client = DoxHttpClient() {
    exporter = OtlpExporter(
      url: url,
      headers: headers,
      client: client,
      encoder: encoder ?? OtlpEncoder(serviceName: 'test'),
      buffer: buffer ?? SpanBuffer(),
      interval: interval,
      batchSize: batchSize,
      errors: errors,
    );
  }

  final DoxHttpClient client;
  final StringBuffer errors = StringBuffer();
  late final OtlpExporter exporter;

  Future<void> close() async {
    await exporter.shutdown();
    client.close();
  }
}

void main() {
  late Receiver receiver;

  setUp(() async => receiver = await Receiver.start());
  tearDown(() => receiver.close());

  test('a POST of JSON to /v1/traces with the config headers', () async {
    Setup s = Setup(
      receiver.tracesUrl,
      headers: const <OtelHeader>[OtelHeader('x-api-key', 'k1')],
    );
    for (int i = 0; i < 3; i++) {
      s.exporter.add(newSpan('s$i'));
    }
    expect(receiver.requests, isEmpty, reason: 'add never sends at once');
    await receiver.waitFor(1);
    Received r = receiver.requests.single;
    expect(r.method, 'POST');
    expect(r.path, '/v1/traces');
    expect(r.headers['content-type'], 'application/json');
    expect(r.headers['x-api-key'], 'k1');
    expect(r.spans.map((Map<String, Object?> s) => s['name']), <String>[
      's0',
      's1',
      's2',
    ]);
    await until(() => s.exporter.exported == 3);
    expect(s.exporter.dropped, 0);
    await s.close();
  });

  test('a full batch goes at once, the rest after the interval', () async {
    Setup s = Setup(
      receiver.tracesUrl,
      interval: const Duration(seconds: 30),
      batchSize: 2,
    );
    for (int i = 0; i < 5; i++) {
      s.exporter.add(newSpan());
    }
    await receiver.waitFor(2);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(receiver.requests.map((Received r) => r.spans.length), <int>[2, 2]);
    expect(s.exporter.pending, 1);
    // the last one goes with the shutdown
    await s.close();
    expect(receiver.requests.map((Received r) => r.spans.length), <int>[
      2,
      2,
      1,
    ]);
    expect(s.exporter.exported, 5);
  });

  test('no timer and no request while the buffer is empty', () async {
    Setup s = Setup(receiver.tracesUrl);
    s.exporter.add(newSpan());
    await receiver.waitFor(1);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(receiver.requests, hasLength(1));
    s.exporter.add(newSpan());
    await receiver.waitFor(2);
    await s.close();
  });

  test('a 503 sends the same batch again; a later 200 takes it', () async {
    receiver.answers.add(const Answer(503));
    Setup s = Setup(receiver.tracesUrl);
    Span span = newSpan();
    s.exporter.add(span);
    await receiver.waitFor(2);
    expect(receiver.requests[0].spans.single['spanId'], span.spanId);
    expect(receiver.requests[1].spans.single['spanId'], span.spanId);
    await until(() => s.exporter.exported == 1);
    expect(s.exporter.dropped, 0);
    expect(s.errors.toString(), contains('got 503; it is tried again'));
    await s.close();
  });

  test('a 503 with Retry-After waits that many seconds', () async {
    receiver.answers.add(
      const Answer(503, headers: <String, String>{'retry-after': '1'}),
    );
    Setup s = Setup(receiver.tracesUrl);
    s.exporter.add(newSpan());
    await receiver.waitFor(2);
    Duration gap = receiver.requests[1].at.difference(receiver.requests[0].at);
    // the jitter makes it half to all of the wait
    expect(gap, greaterThanOrEqualTo(const Duration(milliseconds: 450)));
    await s.close();
  });

  test('no answer (connection refused) keeps the batch for later', () async {
    ServerSocket free = await ServerSocket.bind('127.0.0.1', 0);
    int port = free.port;
    await free.close();
    Setup s = Setup(Uri.parse('http://127.0.0.1:$port/v1/traces'));
    s.exporter.add(newSpan());
    // the first try failed: not a fixed sleep, a loaded machine is slow
    await until(() => s.errors.toString().contains('it is tried again'));
    expect(s.exporter.pending, 1);
    expect(s.exporter.dropped, 0);
    expect(s.errors.toString(), contains('it is tried again'));
    await s.close();
    expect(s.exporter.dropped, 1, reason: 'not sent at shutdown');
  });

  test('a 400 drops the batch and counts it; no second try', () async {
    receiver.answers.add(const Answer(400));
    Setup s = Setup(receiver.tracesUrl);
    s.exporter.add(newSpan());
    s.exporter.add(newSpan());
    await receiver.waitFor(1);
    // the answer is read after the receiver got the request
    await until(() => s.exporter.dropped == 2);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(receiver.requests, hasLength(1));
    expect(s.exporter.dropped, 2);
    expect(s.exporter.exported, 0);
    expect(s.exporter.pending, 0);
    await s.close();
  });

  test('the spans of a partial success are dropped, not sent again', () async {
    receiver.answers.add(
      const Answer(
        200,
        body: '{"partialSuccess":{"rejectedSpans":"2","errorMessage":"bad"}}',
      ),
    );
    Setup s = Setup(receiver.tracesUrl);
    for (int i = 0; i < 3; i++) {
      s.exporter.add(newSpan());
    }
    await receiver.waitFor(1);
    await until(() => s.exporter.dropped == 2);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(receiver.requests, hasLength(1));
    expect(s.exporter.exported, 1);
    expect(s.exporter.dropped, 2);
    await s.close();
  });

  test('a full buffer drops the new spans, counted and not encoded', () async {
    CountingEncoder encoder = CountingEncoder();
    Setup s = Setup(
      receiver.tracesUrl,
      interval: const Duration(seconds: 30),
      buffer: SpanBuffer(maxSpans: 2),
      encoder: encoder,
    );
    for (int i = 0; i < 5; i++) {
      s.exporter.add(newSpan('s$i'));
    }
    expect(s.exporter.dropped, 3);
    expect(encoder.encoded, 2);
    await s.close();
    expect(receiver.spans.map((Map<String, Object?> s) => s['name']), <String>[
      's0',
      's1',
    ]);
  });

  test('a full buffer by bytes drops the new span before its encode', () async {
    CountingEncoder encoder = CountingEncoder();
    // one span fills it: the bytes are at the limit
    int size = OtlpEncoder(serviceName: 'test').writeRecord(newSpan('s0'));
    Setup s = Setup(
      receiver.tracesUrl,
      interval: const Duration(seconds: 30),
      buffer: SpanBuffer(maxBytes: size),
      encoder: encoder,
    );
    s.exporter.add(newSpan('s0'));
    expect(s.exporter.pending, 1);
    s.exporter.add(newSpan('s1'));
    s.exporter.add(newSpan('s2'));
    expect(s.exporter.dropped, 2);
    expect(encoder.encoded, 1);
    await s.close();
  });

  test('a buffer full by bytes sends before the interval', () async {
    Setup s = Setup(receiver.tracesUrl, interval: const Duration(seconds: 30));
    // 12 KB spans: 4 MiB is full at about 340, far below a batch of 512
    for (int i = 0; i < 1000; i++) {
      s.exporter.add(
        newSpan('big$i')
          ..attributes.add(Attribute.string('db.query.text', 'x' * 12000)),
      );
    }
    await receiver.waitFor(1, limit: const Duration(seconds: 5));
    expect(receiver.spans.length, greaterThan(300));
    await s.close();
  });

  test('a buffer full by maxQueueSpans below the batch sends', () async {
    Setup s = Setup(
      receiver.tracesUrl,
      interval: const Duration(seconds: 30),
      buffer: SpanBuffer(maxSpans: 4),
    );
    for (int i = 0; i < 4; i++) {
      s.exporter.add(newSpan('s$i'));
    }
    await receiver.waitFor(1, limit: const Duration(seconds: 5));
    expect(receiver.spans, hasLength(4));
    await s.close();
  });

  test('at most one error line per minute', () async {
    receiver.answers.addAll(<Answer>[const Answer(400), const Answer(400)]);
    Setup s = Setup(receiver.tracesUrl);
    s.exporter.add(newSpan());
    await receiver.waitFor(1);
    s.exporter.add(newSpan());
    await receiver.waitFor(2);
    // the second answer is read after the receiver got the request
    await until(() => s.exporter.dropped == 2);
    expect('\n'.allMatches(s.errors.toString()), hasLength(1));
    expect(s.exporter.dropped, 2);
    await s.close();
  });

  test('a span after shutdown is dropped', () async {
    Setup s = Setup(receiver.tracesUrl);
    await s.close();
    s.exporter.add(newSpan());
    expect(s.exporter.dropped, 1);
    expect(receiver.requests, isEmpty);
  });

  test(
    'the export runs in the root zone: no zone value of the caller',
    () async {
      List<Object?> seen = <Object?>[];
      void listen(
        String method,
        Uri url,
        Map<String, String> headers,
        DoxHttpClientResponseHead? response,
        Duration elapsed,
      ) {
        seen.add(Zone.current[#request]);
      }

      DoxHttpClient.requestListener = listen;
      addTearDown(() => DoxHttpClient.requestListener = null);
      Setup s = Setup(receiver.tracesUrl, batchSize: 1);
      // a full batch, added inside the zone of a "request"
      runZoned(
        () => s.exporter.add(newSpan()),
        zoneValues: <Object, Object>{#request: 'trace'},
      );
      await receiver.waitFor(1);
      // the timer send, added inside the zone too
      Setup t = Setup(receiver.tracesUrl);
      runZoned(
        () => t.exporter.add(newSpan()),
        zoneValues: <Object, Object>{#request: 'trace'},
      );
      await receiver.waitFor(2);
      // and the send of the shutdown, called inside the zone
      Setup u = Setup(receiver.tracesUrl, interval: const Duration(minutes: 1));
      await runZoned(() {
        u.exporter.add(newSpan());
        return u.close();
      }, zoneValues: <Object, Object>{#request: 'trace'});
      expect(seen, <Object?>[null, null, null]);
      await s.close();
      await t.close();
    },
  );

  test('shutdown waits at most 5 seconds for a receiver that hangs', () async {
    receiver.answers.add(const Answer.hang());
    Setup s = Setup(receiver.tracesUrl, interval: const Duration(minutes: 1));
    s.exporter.add(newSpan());
    Stopwatch watch = Stopwatch()..start();
    await s.exporter.shutdown();
    Duration took = watch.elapsed;
    s.client.close();
    expect(took, greaterThanOrEqualTo(const Duration(milliseconds: 4900)));
    // the 5 s timer, plus room for a loaded machine
    expect(took, lessThan(const Duration(seconds: 8)));
    expect(receiver.requests, hasLength(1));
    // the request that never got an answer ends as dropped, when the
    // closed client fails it
    await until(() => s.exporter.dropped == 1);
    expect(s.exporter.exported, 0);
  });
}

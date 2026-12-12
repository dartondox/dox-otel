import 'dart:io';

import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:dox_otel/src/instruments/http_client_instrument.dart';
import 'package:test/test.dart';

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

void main() {
  group('3: zero times', () {
    test('the config and the exporter refuse a zero interval or timeout', () {
      expect(
        () => OtelConfig(exportInterval: Duration.zero),
        throwsArgumentError,
      );
      expect(
        () => OtelConfig(exportTimeout: Duration.zero),
        throwsArgumentError,
      );
      DoxHttpClient client = DoxHttpClient();
      addTearDown(client.close);
      for (List<Duration> d in <List<Duration>>[
        <Duration>[Duration.zero, const Duration(seconds: 1)],
        <Duration>[const Duration(seconds: 1), Duration.zero],
      ]) {
        expect(
          () => OtlpExporter(
            url: Uri.parse('http://127.0.0.1:1/v1/traces'),
            client: client,
            encoder: OtlpEncoder(serviceName: 't'),
            buffer: SpanBuffer(),
            interval: d[0],
            timeout: d[1],
          ),
          throwsArgumentError,
        );
      }
    });

    test('a short interval still waits for Retry-After', () async {
      Receiver receiver = await Receiver.start();
      for (int i = 0; i < 50; i++) {
        receiver.answers.add(
          const Answer(503, headers: <String, String>{'retry-after': '2'}),
        );
      }
      OtlpExporter e = OtlpExporter(
        url: receiver.tracesUrl,
        client: DoxHttpClient(),
        encoder: OtlpEncoder(serviceName: 't'),
        buffer: SpanBuffer(),
        interval: const Duration(milliseconds: 1),
        errors: StringBuffer(),
      );
      e.add(newSpan());
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      expect(receiver.requests, hasLength(1));
      await e.shutdown(limit: const Duration(milliseconds: 200));
      e.client.close();
      await receiver.close();
    });

    test('a receiver that never answers: the timeout ends the request and '
        'the batch is sent again', () async {
      Receiver receiver = await Receiver.start();
      receiver.answers.add(const Answer.hang());
      OtlpExporter e = OtlpExporter(
        url: receiver.tracesUrl,
        client: DoxHttpClient(),
        encoder: OtlpEncoder(serviceName: 't'),
        buffer: SpanBuffer(),
        interval: const Duration(milliseconds: 20),
        timeout: const Duration(milliseconds: 300),
        errors: StringBuffer(),
      );
      e.add(newSpan());
      await receiver.waitFor(2);
      await until(() => e.exported == 1);
      await e.shutdown();
      e.client.close();
      await receiver.close();
    });
  });

  test('4: a later hook that copies the headers: the CLIENT span has the '
      'span ID of the header', () async {
    Tracing t = await Tracing.start();
    HttpClientInstrument http = HttpClientInstrument(t.tracer)..start();
    addTearDown(http.stop);
    DoxHttpRequestHeaders? otel = DoxHttpClient.requestHeaders;
    DoxHttpClient.requestHeaders = (String m, Uri u, Map<String, String>? h) {
      Map<String, String>? given = otel?.call(m, u, h);
      // a copy, with the name in another letter case
      Map<String, String> copy = <String, String>{'x-app': '1'};
      (given ?? h)?.forEach((String k, String v) {
        copy[k == 'traceparent' ? 'TraceParent' : k] = v;
      });
      return copy;
    };
    addTearDown(() => DoxHttpClient.requestHeaders = otel);
    HttpServer other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    String? sent;
    other.listen((HttpRequest q) {
      sent = q.headers.value('traceparent');
      q.response.close();
    });
    DoxHttpClient client = DoxHttpClient();
    await t.inTrace(
      () => client.get(Uri.parse('http://127.0.0.1:${other.port}/x')),
    );
    client.close();
    await other.close(force: true);
    Map<String, Object?> span = (await t.spans()).singleWhere(
      (Map<String, Object?> x) => x['kind'] == 3,
    );
    expect(sent!.split('-')[2], span['spanId']);
  });
}

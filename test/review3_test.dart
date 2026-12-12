import 'dart:io';

import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:dox_otel/src/instruments/http_client_instrument.dart';
import 'package:test/test.dart';

import 'support/receiver.dart';
import 'support/tracing.dart';

void main() {
  late HttpServer server;
  late DoxHttpClient client;
  List<String> sent = <String>[];

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((HttpRequest req) async {
      sent.add(req.headers.value('traceparent') ?? '');
      await req.response.close();
    });
    client = DoxHttpClient();
  });

  tearDownAll(() async {
    client.close();
    await server.close(force: true);
  });

  setUp(sent.clear);

  test('2: a forwarded traceparent of the same trace: the CLIENT spans get '
      'their own IDs, no cycle', () async {
    Tracing t = await Tracing.start();
    HttpClientInstrument instrument = HttpClientInstrument(t.tracer)..start();
    addTearDown(instrument.stop);
    String caller = 'aaaaaaaaaaaaaaaa';
    String incoming = '00-${t.root.traceId}-$caller-01';
    Uri url = Uri.parse('http://127.0.0.1:${server.port}/x');
    await t.inTrace(() async {
      await client.get(url, headers: <String, String>{'traceparent': incoming});
      await client.get(url, headers: <String, String>{'traceparent': incoming});
    });
    t.tracer.end(t.root);
    List<Map<String, Object?>> spans = await t.spans();
    Set<Object?> ids = <Object?>{
      for (Map<String, Object?> s in spans) s['spanId'],
    };
    expect(ids, hasLength(spans.length));
    expect(ids, isNot(contains(caller)));
    expect(sent, <String>[incoming, incoming]);
    for (Map<String, Object?> s in spans) {
      expect(s['parentSpanId'], isNot(s['spanId']));
    }
  });

  test('2: many calls at once in one trace each get their own ID, the one '
      'of their header', () async {
    Tracing t = await Tracing.start();
    HttpClientInstrument instrument = HttpClientInstrument(t.tracer)..start();
    addTearDown(instrument.stop);
    Uri url = Uri.parse('http://127.0.0.1:${server.port}/x');
    await t.inTrace(
      () => Future.wait(<Future<DoxHttpClientResponse>>[
        for (int i = 0; i < 20; i++) client.get(url),
      ]),
    );
    List<Map<String, Object?>> spans = await t.spans();
    expect(spans, hasLength(20));
    Set<String> fromHeaders = <String>{for (String h in sent) h.split('-')[2]};
    Set<Object?> fromSpans = <Object?>{
      for (Map<String, Object?> s in spans) s['spanId'],
    };
    expect(fromHeaders, hasLength(20));
    expect(fromSpans, fromHeaders);
  });

  test(
    '6: the exporter does not follow a redirect; a 3xx drops the batch',
    () async {
      Receiver receiver = await Receiver.start();
      receiver.answers.add(
        const Answer(
          307,
          headers: <String, String>{'location': 'http://127.0.0.1:1/v1/traces'},
        ),
      );
      IdGenerator ids = IdGenerator();
      OtlpExporter e = OtlpExporter(
        url: receiver.tracesUrl,
        headers: const <OtelHeader>[OtelHeader('x-api-key', 'k')],
        client: DoxHttpClient(),
        encoder: OtlpEncoder(serviceName: 't'),
        buffer: SpanBuffer(),
        interval: const Duration(milliseconds: 20),
        errors: StringBuffer(),
      );
      e.add(
        Span(
          traceId: ids.traceId(),
          spanId: ids.spanId(),
          name: 'x',
          kind: SpanKind.internal,
          startMicros: 1,
          endMicros: 2,
        ),
      );
      await receiver.waitFor(1);
      await until(() => e.dropped == 1);
      expect(e.exported, 0);
      await e.shutdown();
      e.client.close();
      expect(receiver.requests, hasLength(1));
      await receiver.close();
    },
  );
}

import 'dart:io';

import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:dox_otel/src/instruments/http_client_instrument.dart';
import 'package:test/test.dart';

import 'support/tracing.dart';

void main() {
  late HttpServer server;
  late DoxHttpClient client;

  /// the trace headers of each request: `path traceparent tracestate`
  List<String> seen = <String>[];

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((HttpRequest req) async {
      seen.add(
        '${req.uri.path} ${req.headers.value('traceparent')} '
        '${req.headers.value('tracestate')}',
      );
      req.response.statusCode = int.parse(req.uri.pathSegments.last);
      await req.response.close();
    });
    client = DoxHttpClient();
  });

  tearDownAll(() async {
    client.close();
    await server.close(force: true);
  });

  test('a CLIENT span per request; 4xx and no answer are ERROR', () async {
    Tracing t = await Tracing.start();
    HttpClientInstrument instrument = HttpClientInstrument(t.tracer)..start();
    addTearDown(instrument.stop);
    Uri base = Uri.parse('http://u:pw@127.0.0.1:${server.port}');
    ServerSocket free = await ServerSocket.bind('127.0.0.1', 0);
    int closed = free.port;
    await free.close();
    await t.inTrace(() async {
      await client.get(base.resolve('/ok/200?token=abc123&page=1'));
      await client.post(base.resolve('/bad/404'));
      try {
        await client.get(Uri.parse('http://127.0.0.1:$closed/x'));
      } on DoxHttpClientException {
        // no answer
      }
    });
    await client.get(base.resolve('/ok/200'));
    await t.inUnsampled(() => client.get(base.resolve('/ok/200')));
    List<Map<String, Object?>> spans = await t.spans();
    expect(spans, hasLength(3));
    Map<String, Object?> ok = spans[0];
    expect(ok['name'], 'GET');
    expect(ok['kind'], 3);
    expect(ok['parentSpanId'], t.root.spanId);
    expect(ok.containsKey('status'), isFalse);
    expect(attributesOf(ok), <String, Object?>{
      'http.request.method': 'GET',
      'server.address': '127.0.0.1',
      'server.port': '${server.port}',
      'url.full':
          'http://127.0.0.1:${server.port}/ok/200?token=REDACTED&page=1',
      'http.response.status_code': '200',
    });
    Map<String, Object?> bad = spans[1];
    expect(bad['name'], 'POST');
    expect((bad['status'] as Map<String, Object?>)['code'], 2);
    expect(attributesOf(bad)['error.type'], '404');
    Map<String, Object?> none = spans[2];
    expect((none['status'] as Map<String, Object?>)['code'], 2);
    expect(attributesOf(none)['error.type'], 'no_response');
    expect('$spans', isNot(contains('abc123')));
    expect('$spans', isNot(contains('pw')));
  });

  test('traceparent goes out; its span ID is the CLIENT span', () async {
    seen.clear();
    Tracing t = await Tracing.start();
    HttpClientInstrument instrument = HttpClientInstrument(t.tracer)..start();
    addTearDown(instrument.stop);
    Uri base = Uri.parse('http://127.0.0.1:${server.port}');
    // sampled, with the tracestate of the caller
    await TraceScope.sampled(
      t.root,
      traceState: 'vendor=1',
    ).run(() => client.get(base.resolve('/sampled/200')));
    // a traceparent of the app stays
    String own = '00-${'a' * 32}-${'b' * 16}-01';
    await t.inTrace(
      () => client.get(
        base.resolve('/own/200'),
        headers: <String, String>{'TraceParent': own},
      ),
    );
    // not sampled: the context with flag 00
    TraceContext parent = TraceContext(
      t.tracer.ids.traceId(),
      t.tracer.ids.spanId(),
      sampled: false,
    );
    await TraceScope.unsampled(
      parent,
      t.tracer.ids,
    ).run(() => client.get(base.resolve('/unsampled/200')));
    // no trace: nothing
    await client.get(base.resolve('/none/200'));
    List<Map<String, Object?>> spans = await t.spans();
    Map<String, Object?> sampled = spans.first;
    expect(
      seen[0],
      '/sampled/200 00-${t.root.traceId}-${sampled['spanId']}-01 vendor=1',
    );
    expect(sampled['parentSpanId'], t.root.spanId);
    expect(seen[1], '/own/200 $own null');
    expect(spans[1]['spanId'], isNot('b' * 16));
    expect(seen[2], '/unsampled/200 ${parent.traceparent} null');
    expect(seen[3], '/none/200 null null');
    expect(spans, hasLength(2));
  });
}

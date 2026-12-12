import 'dart:io';

import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_otel/src/instruments/http_client_instrument.dart';
import 'package:test/test.dart';

import 'support/tracing.dart';

void main() {
  late HttpServer server;
  late DoxHttpClient client;

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((HttpRequest req) async {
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
}

import 'dart:io';

import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_otel/src/instruments/http_client_instrument.dart';
import 'package:test/test.dart';

import 'support/tracing.dart';

// its own file: the hooks keep their wrapper once per isolate, so the old
// hook must be there before the first start
void main() {
  late HttpServer server;
  late DoxHttpClient client;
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

  test(
    'a stopped instrument adds no header; the old hook still runs',
    () async {
      seen.clear();
      List<String> old = <String>[];
      Map<String, String>? oldHook(String m, Uri u, Map<String, String>? h) {
        old.add(u.path);
        return <String, String>{...?h, 'x-old': '1'};
      }

      DoxHttpClient.requestHeaders = oldHook;
      addTearDown(() => DoxHttpClient.requestHeaders = null);
      Tracing t = await Tracing.start();
      HttpClientInstrument instrument = HttpClientInstrument(t.tracer)..start();
      Uri base = Uri.parse('http://127.0.0.1:${server.port}');
      await t.inTrace(() => client.get(base.resolve('/on/200')));
      instrument.stop();
      await t.inTrace(() => client.get(base.resolve('/off/200')));
      await t.spans();
      // the export request runs it too, after these two
      expect(old.take(2), <String>['/on/200', '/off/200']);
      expect(seen[0], startsWith('/on/200 00-${t.root.traceId}-'));
      expect(seen[1], '/off/200 null null');
    },
  );
}

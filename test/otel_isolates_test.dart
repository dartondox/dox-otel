import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

import 'support/receiver.dart';

/// A real server with 3 isolates (test/support/otel_app.dart), with
/// `CoreFlags.isolateGroups` off and on. Each isolate has its own
/// exporter; the export interval is long, so every span comes with the
/// shutdown after SIGTERM.
void main() {
  for (bool groups in <bool>[false, true]) {
    test(
      'isolateGroups $groups: each request keeps its trace, SIGTERM sends all',
      () => _run(groups),
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }
}

Future<void> _run(bool groups) async {
  Receiver receiver = await Receiver.start();
  ServerSocket free = await ServerSocket.bind('127.0.0.1', 0);
  int port = free.port;
  await free.close();
  StringBuffer log = StringBuffer();
  Process app = await Process.start(
    Platform.resolvedExecutable,
    <String>['run', 'test/support/otel_app.dart'],
    environment: <String, String>{
      'APP_PORT': '$port',
      'APP_ISOLATE_GROUPS': '$groups',
      'OTEL_TEST_ENDPOINT': '${receiver.endpoint}',
    },
  );
  app.stdout.transform(utf8.decoder).listen(log.write);
  app.stderr.transform(utf8.decoder).listen(log.write);
  HttpClient http = HttpClient();
  try {
    await until(
      () => '$log'.contains('Server started'),
      limit: const Duration(minutes: 2),
    );
    expect('$log', isNot(contains('isolateGroups is on, but')));
    IdGenerator ids = IdGenerator();
    List<TraceContext> parents = <TraceContext>[
      for (int i = 0; i < 40; i++)
        TraceContext(ids.traceId(), ids.spanId(), sampled: true),
    ];
    List<Map<String, Object?>> bodies = await Future.wait(
      <Future<Map<String, Object?>>>[
        for (int i = 0; i < parents.length; i++)
          _get(http, port, '/users/$i', parents[i]),
      ],
    );
    Set<Object?> isolates = <Object?>{};
    for (int i = 0; i < bodies.length; i++) {
      expect(bodies[i]['trace'], parents[i].traceId);
      expect(bodies[i]['same'], isTrue);
      isolates.add(bodies[i]['isolate']);
    }
    // the other cases, in each mode
    TraceContext boom = TraceContext(
      ids.traceId(),
      ids.spanId(),
      sampled: true,
    );
    TraceContext health = TraceContext(
      ids.traceId(),
      ids.spanId(),
      sampled: true,
    );
    TraceContext unsampled = TraceContext(
      ids.traceId(),
      ids.spanId(),
      sampled: false,
    );
    String badTrace = ids.traceId();
    String bad = '00-${badTrace.toUpperCase()}-${ids.spanId()}-01';
    expect(await _status(http, port, '/boom', boom.traceparent), 500);
    expect(await _status(http, port, '/health', health.traceparent), 200);
    expect(await _status(http, port, '/users/u', unsampled.traceparent), 200);
    expect(await _status(http, port, '/users/bad', bad), 200);
    // the interval is 10 minutes: nothing is sent before the shutdown
    expect(receiver.requests, isEmpty);
    app.kill(); // SIGTERM
    await app.exitCode.timeout(const Duration(seconds: 30));
    List<Map<String, Object?>> spans = receiver.spans;
    // the users, /boom and the bad header; not /health, not unsampled
    expect(spans, hasLength(parents.length + 2), reason: '$log');
    Map<String, Map<String, Object?>> byTrace = <String, Map<String, Object?>>{
      for (Map<String, Object?> s in spans) s['traceId'] as String: s,
    };
    Map<String, Object?> boomSpan = byTrace[boom.traceId]!;
    expect((boomSpan['status'] as Map<String, Object?>)['code'], 2);
    Map<String, Object?> event =
        (boomSpan['events'] as List<Object?>).single as Map<String, Object?>;
    expect(event['name'], 'exception');
    expect(byTrace.containsKey(health.traceId), isFalse);
    expect(byTrace.containsKey(unsampled.traceId), isFalse);
    expect(byTrace.containsKey(badTrace), isFalse);
    expect(
      spans.where((Map<String, Object?> s) => !s.containsKey('parentSpanId')),
      hasLength(1),
      reason: 'the bad header starts a new trace',
    );
    for (TraceContext parent in parents) {
      Map<String, Object?>? s = byTrace[parent.traceId];
      expect(s, isNotNull);
      expect(s!['parentSpanId'], parent.spanId);
      expect(s['name'], 'GET /users/{id}');
    }
    // ignore: avoid_print
    print(
      'isolateGroups $groups: ${isolates.length} isolates served, '
      '${receiver.requests.length} export requests',
    );
  } finally {
    http.close(force: true);
    app.kill(ProcessSignal.sigkill);
    await receiver.close();
  }
}

/// GET [path] on a new connection, so the requests spread over the
/// isolates
Future<Map<String, Object?>> _get(
  HttpClient http,
  int port,
  String path,
  TraceContext parent,
) async {
  HttpClientRequest req = await http.get('127.0.0.1', port, path);
  req.persistentConnection = false;
  req.headers.set('traceparent', parent.traceparent);
  HttpClientResponse res = await req.close();
  String body = await res.transform(utf8.decoder).join();
  expect(res.statusCode, 200, reason: body);
  return json.decode(body) as Map<String, Object?>;
}

/// the status of GET [path] with the `traceparent` [header]
Future<int> _status(
  HttpClient http,
  int port,
  String path,
  String header,
) async {
  HttpClientRequest req = await http.get('127.0.0.1', port, path);
  req.persistentConnection = false;
  req.headers.set('traceparent', header);
  HttpClientResponse res = await req.close();
  await res.drain<void>();
  return res.statusCode;
}

import 'dart:math';

import 'package:dox_core/dox_core.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_otel/dox_otel.dart';

/// The routes of the request tests.
class TestRouter extends Router {
  @override
  void register() {
    Route.get('ping', ping);
    Route.get('users/{id}', user);
    Route.get('boom', boom);
    Route.get('health', health);
    Route.get('missing', missing);
    Route.get('not-json', notJson);
    Route.get('query', query);
  }

  static final Random _random = Random();

  String ping(DoxRequest req) => 'pong';

  /// the trace that this request sees, after two waits
  Future<Map<String, Object?>> user(DoxRequest req, String id) async {
    await Future<void>.delayed(Duration(milliseconds: _random.nextInt(15)));
    TraceContext? before = TraceScope.current?.context;
    await Future<void>.delayed(Duration(milliseconds: _random.nextInt(15)));
    TraceContext? after = TraceScope.current?.context;
    return <String, Object?>{
      'id': id,
      'trace': after?.traceId,
      'span': after?.spanId,
      'sampled': after?.sampled,
      'same': before == after,
      'isolate': Dox().isolateId,
    };
  }

  /// one query of dox_orm (the test sets up the database)
  Future<String> query(DoxRequest req) async {
    List<Map<String, dynamic>> rows = await QueryBuilder.table('items').get();
    return '${rows.length}';
  }

  Future<String> boom(DoxRequest req) async {
    await Future<void>.delayed(const Duration(milliseconds: 1));
    throw StateError('boom here');
  }

  String health(DoxRequest req) =>
      TraceScope.current == null ? 'no zone' : 'zone';

  DoxResponse missing(DoxRequest req) => response('nothing').statusCode(404);

  /// a value that is not JSON: the error comes while the answer is sent
  Map<String, Object> notJson(DoxRequest req) => <String, Object>{
    'a': Object(),
  };
}

/// an app of the tests, with dox_otel on and sending to [endpoint]
AppConfig testApp(
  Uri endpoint, {
  double sampleRatio = 1,
  Duration exportInterval = const Duration(milliseconds: 20),
  int totalIsolate = 1,
  bool isolateGroups = false,
  int serverPort = 0,
  int maxQueueSpans = 2048,
}) {
  return AppConfig(
    appKey: 'k' * 32,
    serverPort: serverPort,
    totalIsolate: totalIsolate,
    flags: CoreFlags(isolateGroups: isolateGroups),
    // the isolate test waits for the "Server started" line
    logger: LoggerConfig(enabled: totalIsolate > 1),
    routers: <Router>[TestRouter()],
    providers: <DoxProvider>[
      OtelProvider(
        OtelConfig(
          enabled: true,
          // the test receiver reads JSON
          protocol: OtlpProtocol.httpJson,
          endpoint: '$endpoint',
          serviceName: 'otel-test',
          sampleRatio: sampleRatio,
          ignorePaths: <String>['/health'],
          exportInterval: exportInterval,
          maxQueueSpans: maxQueueSpans,
        ),
      ),
    ],
  );
}

import 'package:dox_core/dox_core.dart';
import 'package:dox_core/testing.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

import 'support/app.dart';
import 'support/receiver.dart';

IdGenerator ids = IdGenerator();

/// the attributes of an OTLP span as key to plain value
Map<String, Object?> attributesOf(Map<String, Object?> span) {
  return <String, Object?>{
    for (Object? a in span['attributes'] as List<Object?>? ?? <Object?>[])
      (a as Map<String, Object?>)['key'] as String:
          (a['value'] as Map<String, Object?>).values.single,
  };
}

void main() {
  late Receiver receiver;
  late DoxTestClient client;

  setUpAll(() async {
    receiver = await Receiver.start();
    client = await DoxTestClient.start(testApp(receiver.endpoint));
  });

  tearDownAll(() async {
    await client.close();
    await receiver.close();
  });

  setUp(() => receiver.requests.clear());

  /// the SERVER spans that arrived for the path [path]
  List<Map<String, Object?>> serverSpans(String path) => <Map<String, Object?>>[
    for (Map<String, Object?> s in receiver.spans)
      if (s['kind'] == 2 && attributesOf(s)['url.path'] == path) s,
  ];

  Future<List<Map<String, Object?>>> waitSpans(String path, int count) async {
    await until(() => serverSpans(path).length >= count);
    return serverSpans(path);
  }

  test('many requests at once each keep their own trace', () async {
    List<TraceContext?> parents = <TraceContext?>[
      for (int i = 0; i < 60; i++)
        i.isEven
            ? TraceContext(ids.traceId(), ids.spanId(), sampled: true)
            : null,
    ];
    List<TestResponse> responses = await Future.wait(<Future<TestResponse>>[
      for (int i = 0; i < parents.length; i++)
        client.get(
          '/users/$i',
          headers: <String, String>{
            if (parents[i] != null) 'traceparent': parents[i]!.traceparent,
          },
        ),
    ]);
    Set<String> traces = <String>{};
    Map<String, String> spanOfTrace = <String, String>{};
    for (int i = 0; i < responses.length; i++) {
      Map<String, Object?> body = responses[i].json as Map<String, Object?>;
      expect(body['id'], '$i');
      expect(body['same'], isTrue, reason: 'the trace changed over an await');
      expect(body['sampled'], isTrue);
      String trace = body['trace'] as String;
      if (parents[i] != null) expect(trace, parents[i]!.traceId);
      expect(traces.add(trace), isTrue, reason: 'two requests share $trace');
      spanOfTrace[trace] = body['span'] as String;
    }
    List<Map<String, Object?>> spans = <Map<String, Object?>>[];
    for (int i = 0; i < 60; i++) {
      spans.addAll(await waitSpans('/users/$i', 1));
    }
    expect(spans, hasLength(60));
    for (Map<String, Object?> s in spans) {
      Map<String, Object?> a = attributesOf(s);
      int i = int.parse((a['url.path'] as String).split('/').last);
      TraceContext? parent = parents[i];
      expect(s['name'], 'GET /users/{id}');
      expect(s['spanId'], spanOfTrace[s['traceId']]);
      if (parent == null) {
        expect(s.containsKey('parentSpanId'), isFalse);
      } else {
        expect(s['traceId'], parent.traceId);
        expect(s['parentSpanId'], parent.spanId);
      }
    }
  });

  test('the SERVER span has the HTTP server attributes', () async {
    TestResponse res = await client.get(
      '/users/7?page=2',
      headers: <String, String>{'user-agent': 'otel-test-agent'},
    );
    expect(res.status, 200);
    Map<String, Object?> s = (await waitSpans('/users/7', 1)).single;
    expect(s['kind'], 2);
    expect(s.containsKey('status'), isFalse);
    expect(
      int.parse(s['endTimeUnixNano'] as String),
      greaterThan(int.parse(s['startTimeUnixNano'] as String)),
    );
    expect(attributesOf(s), <String, Object?>{
      'http.request.method': 'GET',
      'url.path': '/users/7',
      'url.query': 'page=2',
      'url.scheme': 'http',
      'http.route': '/users/{id}',
      'http.response.status_code': '200',
      'user_agent.original': 'otel-test-agent',
    });
  });

  test('no body, cookie, Authorization or query secret is sent', () async {
    await client.get(
      '/users/8?token=abc123&page=2&user[password]=pw456',
      headers: <String, String>{
        'authorization': 'Bearer secret-bearer',
        'cookie': 'session=cookie-value',
        'x-api-key': 'header-key',
      },
    );
    await waitSpans('/users/8', 1);
    String sent = receiver.requests.map((Received r) => '${r.body}').join();
    for (String secret in <String>[
      'abc123',
      'pw456',
      'secret-bearer',
      'cookie-value',
      'header-key',
      '"id":"8"',
    ]) {
      expect(sent, isNot(contains(secret)));
    }
    Map<String, Object?> a = attributesOf(serverSpans('/users/8').single);
    // the client sends the brackets encoded; the key is decoded to check it
    expect(a['url.query'], 'token=REDACTED&page=2&user%5Bpassword%5D=REDACTED');
  });

  test('a valid traceparent is continued', () async {
    TraceContext parent = TraceContext(
      ids.traceId(),
      ids.spanId(),
      sampled: true,
    );
    TestResponse res = await client.get(
      '/users/9',
      headers: <String, String>{'traceparent': parent.traceparent},
    );
    expect((res.json as Map<String, Object?>)['trace'], parent.traceId);
    Map<String, Object?> s = (await waitSpans('/users/9', 1)).single;
    expect(s['traceId'], parent.traceId);
    expect(s['parentSpanId'], parent.spanId);
    expect(s['spanId'], isNot(parent.spanId));
  });

  test('a bad traceparent starts a new trace', () async {
    String trace = ids.traceId();
    String upper = '00-${trace.toUpperCase()}-${ids.spanId()}-01';
    TestResponse res = await client.get(
      '/users/10',
      headers: <String, String>{'traceparent': upper},
    );
    expect((res.json as Map<String, Object?>)['trace'], isNot(trace));
    Map<String, Object?> s = (await waitSpans('/users/10', 1)).single;
    expect(s.containsKey('parentSpanId'), isFalse);
    expect(s['traceId'], isNot(trace.toUpperCase()));
  });

  test('an ignored path gets no trace and no zone', () async {
    TestResponse res = await client.get('/health');
    expect(res.body, 'no zone');
    // a request after it, so the export of a span of /health had time
    await client.get('/users/11');
    await waitSpans('/users/11', 1);
    expect(serverSpans('/health'), isEmpty);
  });

  test('a parent that is not sampled: the context goes on, no span', () async {
    TraceContext parent = TraceContext(
      ids.traceId(),
      ids.spanId(),
      sampled: false,
    );
    TestResponse res = await client.get(
      '/users/12',
      headers: <String, String>{'traceparent': parent.traceparent},
    );
    Map<String, Object?> body = res.json as Map<String, Object?>;
    expect(body['trace'], parent.traceId);
    expect(body['span'], parent.spanId);
    expect(body['sampled'], isFalse);
    await client.get('/users/13');
    await waitSpans('/users/13', 1);
    expect(serverSpans('/users/12'), isEmpty);
  });

  test('a 500 is ERROR with the exception event', () async {
    TestResponse res = await client.get('/boom');
    expect(res.status, 500);
    Map<String, Object?> s = (await waitSpans('/boom', 1)).single;
    expect(s['name'], 'GET /boom');
    Map<String, Object?> status = s['status'] as Map<String, Object?>;
    expect(status['code'], 2);
    expect(status.containsKey('message'), isFalse);
    Map<String, Object?> a = attributesOf(s);
    expect(a['http.response.status_code'], '500');
    expect(a['error.type'], 'StateError');
    Map<String, Object?> event =
        (s['events'] as List<Object?>).single as Map<String, Object?>;
    expect(event['name'], 'exception');
    Map<String, Object?> e = attributesOf(event);
    expect(e['exception.type'], 'StateError');
    expect(e.containsKey('exception.message'), isFalse);
    expect(e['exception.stacktrace'], contains('app.dart'));
  });

  test('a 404 is not an error on a SERVER span', () async {
    TestResponse res = await client.get('/missing');
    expect(res.status, 404);
    Map<String, Object?> s = (await waitSpans('/missing', 1)).single;
    expect(s.containsKey('status'), isFalse);
    expect(attributesOf(s).containsKey('error.type'), isFalse);
  });

  test('an exception outside a trace changes nothing', () {
    OtelProvider provider = Dox().doxProviders.whereType<OtelProvider>().single;
    // no zone: no span, no throw
    provider.tracer!.recordException(StateError('x'), StackTrace.current);
  });

  test(
    'the export request makes no span (HTTP client instrument on)',
    () async {
      await client.get('/users/14');
      await waitSpans('/users/14', 1);
      // more exports would come if an export made a span
      await Future<void>.delayed(const Duration(milliseconds: 300));
      int requests = receiver.requests.length;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(receiver.requests.length, requests);
      expect(
        receiver.spans.where((Map<String, Object?> s) => s['kind'] == 3),
        isEmpty,
      );
    },
  );

  test(
    'an error while the answer is sent: 500, ERROR, exception event',
    () async {
      TestResponse res = await client.get('/not-json');
      expect(res.status, 500);
      Map<String, Object?> s = (await waitSpans('/not-json', 1)).single;
      expect((s['status'] as Map<String, Object?>)['code'], 2);
      expect(attributesOf(s)['http.response.status_code'], '500');
      Map<String, Object?> event =
          (s['events'] as List<Object?>).single as Map<String, Object?>;
      expect(event['name'], 'exception');
    },
  );
}

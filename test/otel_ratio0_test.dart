import 'package:dox_core/dox_core.dart';
import 'package:dox_core/testing.dart';
import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_orm/dox_orm.dart' show SqlQueryBuilder;
import 'package:dox_otel/dox_otel.dart';
import 'package:ioredis/ioredis.dart';
import 'package:test/test.dart';

import 'support/app.dart';
import 'support/receiver.dart';

// its own file: one app per test isolate, the routes of an earlier app
// would stay
void main() {
  test('ratio 0: nothing is set up, no trace context, no span', () async {
    Receiver receiver = await Receiver.start();
    DoxTestClient client = await DoxTestClient.start(
      testApp(receiver.endpoint, sampleRatio: 0),
    );
    OtelProvider provider = Dox().doxProviders.whereType<OtelProvider>().single;
    expect(provider.tracer, isNull);
    expect(DoxRequest.around, isNull);
    expect(GlobalMiddleware.items, isEmpty);
    // no listener: the hooks of the other packages cost nothing
    expect(SqlQueryBuilder().startQueryWatch(null), isNull);
    expect(RedisConnection.commandListener, isNull);
    expect(DoxHttpClient.requestListener, isNull);
    expect(DoxHttpClient.requestHeaders, isNull);
    TraceContext parent = TraceContext(
      IdGenerator().traceId(),
      IdGenerator().spanId(),
      sampled: true,
    );
    TestResponse fresh = await client.get('/users/1');
    TestResponse continued = await client.get(
      '/users/2',
      headers: <String, String>{'traceparent': parent.traceparent},
    );
    // decided: at ratio 0 an incoming traceparent is not passed on
    expect((fresh.json as Map<String, Object?>)['trace'], isNull);
    expect((continued.json as Map<String, Object?>)['trace'], isNull);
    expect((await client.get('/boom')).status, 500);
    await client.close();
    expect(receiver.requests, isEmpty);
    await receiver.close();
  });
}

import 'package:dox_core/dox_core.dart';
import 'package:dox_core/testing.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

import 'support/app.dart';
import 'support/receiver.dart';

void main() {
  test('off: no middleware, no listener, no zone, no tracer', () async {
    Receiver receiver = await Receiver.start();
    OtelProvider provider = OtelProvider(
      OtelConfig(endpoint: '${receiver.endpoint}'),
    );
    DoxTestClient client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        routers: <Router>[TestRouter()],
        providers: <DoxProvider>[provider],
      ),
    );
    expect(provider.config.enabled, isFalse);
    expect(provider.tracer, isNull);
    expect(GlobalMiddleware.items, isEmpty);
    TestResponse res = await client.get('/users/1');
    expect((res.json as Map<String, Object?>)['trace'], isNull);
    expect((await client.get('/boom')).status, 500);
    await client.close();
    expect(receiver.requests, isEmpty);
    await receiver.close();
  });

  test('the config computes the traces URL and reads headers', () {
    expect(
      OtelConfig(endpoint: 'http://c:4318').tracesUrl.toString(),
      'http://c:4318/v1/traces',
    );
    expect(
      OtelConfig(endpoint: 'http://c:4318/my/').tracesUrl.toString(),
      'http://c:4318/my/v1/traces',
    );
    expect(
      OtelConfig(tracesEndpoint: 'https://x.io/api/1/otlp/v1/traces').tracesUrl
          .toString(),
      'https://x.io/api/1/otlp/v1/traces',
    );
    expect(
      OtelConfig.parseHeaders(
        'x-sentry-auth=sentry sentry_key=abc, dd-api-key=k%2C1,bad',
      ),
      const <OtelHeader>[
        OtelHeader('x-sentry-auth', 'sentry sentry_key=abc'),
        OtelHeader('dd-api-key', 'k,1'),
      ],
    );
    expect(OtelConfig().enabled, isFalse);
    expect(OtelConfig(serviceName: 'svc').serviceName, 'svc');
  });
}

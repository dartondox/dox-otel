import 'package:dox_core/dox_core.dart';
import 'package:dox_core/testing.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

import 'support/app.dart';
import 'support/receiver.dart';
import 'support/tracing.dart';

// its own file: one app per test isolate
void main() {
  test('captureClientAddress on sends client.address', () async {
    Receiver receiver = await Receiver.start();
    DoxTestClient client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        routers: <Router>[TestRouter()],
        providers: <DoxProvider>[
          OtelProvider(
            OtelConfig(
              enabled: true,
              protocol: OtlpProtocol.httpJson,
              endpoint: '${receiver.endpoint}',
              exportInterval: const Duration(milliseconds: 20),
              captureClientAddress: true,
            ),
          ),
        ],
      ),
    );
    await client.get('/users/1?x=1');
    await until(() => receiver.spans.isNotEmpty);
    Map<String, Object?> a = attributesOf(receiver.spans.single);
    expect(a['client.address'], '127.0.0.1');
    expect(a['url.scheme'], 'http');
    expect(a['url.query'], 'x=1');
    expect(receiver.spans.single['name'], 'GET /users/{id}');
    await client.close();
    await receiver.close();
  });
}

import 'package:dox_core/dox_core.dart';
import 'package:dox_core/testing.dart';
import 'package:test/test.dart';

import 'support/app.dart';
import 'support/receiver.dart';
import 'support/tracing.dart';

// its own file: one app per test isolate, and the wrapper slot is fresh
void main() {
  test('a wrapper put in before dox_otel fails: the span has the real '
      'status, ERROR and the exception event', () async {
    DoxRequest.around = (DoxRequest req, RequestHandling handle) async {
      await Future<void>.delayed(const Duration(milliseconds: 1));
      throw StateError('inner wrapper broke');
    };
    Receiver receiver = await Receiver.start();
    DoxTestClient client = await DoxTestClient.start(
      testApp(receiver.endpoint),
    );
    TestResponse res = await client
        .get('/users/1')
        .timeout(const Duration(seconds: 5));
    expect(res.status, 500);
    await until(() => receiver.spans.isNotEmpty);
    Map<String, Object?> span = receiver.spans.single;
    expect(attributesOf(span)['http.response.status_code'], '500');
    expect(span['status'], <String, Object?>{'code': 2});
    Map<String, Object?> event =
        (span['events'] as List<Object?>).single as Map<String, Object?>;
    expect(event['name'], 'exception');
    await client.close();
    await receiver.close();
  });
}

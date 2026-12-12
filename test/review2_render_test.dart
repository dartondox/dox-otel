import 'dart:io';

import 'package:dox_core/dox_core.dart';
import 'package:dox_core/testing.dart';
import 'package:test/test.dart';

import 'support/app.dart';
import 'support/receiver.dart';
import 'support/tracing.dart';

/// renders a StateError as a 409
class ConflictHandler extends ExceptionHandler {
  const ConflictHandler();

  @override
  dynamic render(Object error, HttpRequest req) {
    if (error is StateError) return response('conflict').statusCode(409);
    return super.render(error, req);
  }
}

// its own file: one app per test isolate
void main() {
  test('an error the app renders as 4xx: the SERVER span is not ERROR, '
      'the exception event stays', () async {
    Receiver receiver = await Receiver.start();
    AppConfig base = testApp(receiver.endpoint);
    DoxTestClient client = await DoxTestClient.start(
      AppConfig(
        appKey: base.appKey,
        routers: base.routers,
        providers: base.providers,
        exceptionHandler: const ConflictHandler(),
      ),
    );
    TestResponse res = await client.get('/boom');
    expect(res.status, 409);
    await until(() => receiver.spans.isNotEmpty);
    Map<String, Object?> span = receiver.spans.single;
    expect(span.containsKey('status'), isFalse);
    expect(attributesOf(span).containsKey('error.type'), isFalse);
    expect(attributesOf(span)['http.response.status_code'], '409');
    Map<String, Object?> event =
        (span['events'] as List<Object?>).single as Map<String, Object?>;
    expect(event['name'], 'exception');
    await client.close();
    await receiver.close();
  });
}

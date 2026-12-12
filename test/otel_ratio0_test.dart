import 'package:dox_core/testing.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:dox_otel/src/otel_request_hook.dart';
import 'package:test/test.dart';

import 'support/app.dart';
import 'support/receiver.dart';

// its own file: one app per test isolate, the routes of an earlier app
// would stay
void main() {
  test('ratio 0: the trace context is kept, no span is sent', () async {
    Receiver receiver = await Receiver.start();
    DoxTestClient client = await DoxTestClient.start(
      testApp(receiver.endpoint, sampleRatio: 0),
    );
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
    Map<String, Object?> a = fresh.json as Map<String, Object?>;
    Map<String, Object?> b = continued.json as Map<String, Object?>;
    if (zoneForUnsampledNewTraces) {
      // V1: a new trace that is not sampled still has its context
      expect(a['sampled'], isFalse);
      expect(a['trace'], hasLength(32));
    } else {
      // V2: no zone, no context
      expect(a['trace'], isNull);
    }
    expect(b['sampled'], isFalse);
    expect(b['trace'], parent.traceId);
    // the flag changes, so the span ID is new (W3C Trace Context)
    expect(b['span'], isNot(parent.spanId));
    expect((await client.get('/boom')).status, 500);
    await client.close();
    expect(receiver.requests, isEmpty);
    await receiver.close();
  });
}

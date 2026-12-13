import 'package:dox_core/testing.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

import 'support/app.dart';
import 'support/receiver.dart';

void main() {
  test('a request that starts with a full buffer makes no span, but its '
      'trace stays sampled', () async {
    Receiver receiver = await Receiver.start();
    addTearDown(receiver.close);
    // one span fills the buffer; no export before the shutdown
    DoxTestClient client = await DoxTestClient.start(
      testApp(
        receiver.endpoint,
        exportInterval: const Duration(hours: 1),
        maxQueueSpans: 1,
      ),
    );
    IdGenerator ids = IdGenerator();
    List<TraceContext> parents = <TraceContext>[
      for (int i = 0; i < 2; i++)
        TraceContext(ids.traceId(), ids.spanId(), sampled: true),
    ];
    List<Map<String, Object?>> bodies = <Map<String, Object?>>[];
    for (int i = 0; i < 2; i++) {
      TestResponse res = await client.get(
        '/users/$i',
        headers: <String, String>{'traceparent': parents[i].traceparent},
      );
      bodies.add(res.json as Map<String, Object?>);
    }
    // the second one: the decision and the trace go on unchanged, with
    // a new span ID that no span has
    expect(bodies[1]['sampled'], isTrue);
    expect(bodies[1]['trace'], parents[1].traceId);
    expect(bodies[1]['span'], isNot(parents[1].spanId));
    await client.close();
    List<Map<String, Object?>> spans = receiver.spans;
    expect(spans, hasLength(1));
    expect(spans.single['traceId'], parents[0].traceId);
    expect(spans.single['spanId'], bodies[0]['span']);
  });
}

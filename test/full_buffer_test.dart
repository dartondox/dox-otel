import 'package:dox_core/dox_core.dart';
import 'package:dox_core/testing.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

import 'support/app.dart';
import 'support/receiver.dart';

void main() {
  setUpAll(() async {
    SqlQueryBuilder.initializeWithDatabaseConfig(
      DatabaseConfig(
        connection: 'sqlite',
        connections: <String, ConnectionConfig>{
          'sqlite': ConnectionConfig(
            driver: Driver.sqlite,
            database: ':memory:',
            debug: false,
          ),
        },
      ),
    );
    await SqlQueryBuilder().getDBDriver().execute(
      'CREATE TABLE items (id INTEGER, name TEXT)',
    );
  });

  test('a request that starts with a full buffer makes no span, but its '
      'trace stays sampled', () async {
    Receiver receiver = await Receiver.start();
    addTearDown(receiver.close);
    // the first export fails with 503: its span waits for a new try,
    // an hour later, and keeps the buffer of one span full
    receiver.answers.add(const Answer(503));
    AppConfig config = testApp(
      receiver.endpoint,
      exportInterval: const Duration(hours: 1),
      maxQueueSpans: 1,
    );
    OtelProvider provider = config.providers.whereType<OtelProvider>().single;
    DoxTestClient client = await DoxTestClient.start(config);
    IdGenerator ids = IdGenerator();
    TraceContext first = TraceContext(
      ids.traceId(),
      ids.spanId(),
      sampled: true,
    );
    TraceContext second = TraceContext(
      ids.traceId(),
      ids.spanId(),
      sampled: true,
    );
    TestResponse res = await client.get(
      '/users/0',
      headers: <String, String>{'traceparent': first.traceparent},
    );
    Map<String, Object?> body0 = res.json as Map<String, Object?>;
    await receiver.waitFor(1);
    OtlpExporter exporter = provider.tracer!.exporter;
    await until(() => exporter.pending == 1);
    expect(exporter.dropped, 0);
    res = await client.get(
      '/users/1',
      headers: <String, String>{'traceparent': second.traceparent},
    );
    Map<String, Object?> body1 = res.json as Map<String, Object?>;
    // the decision and the trace go on unchanged, with a new span ID
    // that no span has
    expect(body1['sampled'], isTrue);
    expect(body1['trace'], second.traceId);
    expect(body1['span'], isNot(second.spanId));
    // exactly the SERVER span is dropped
    expect(exporter.dropped, 1);
    // a query in such a request makes no span and drops nothing more
    res = await client.get('/query');
    expect(res.body, '0');
    expect(exporter.dropped, 2);
    expect(exporter.pending, 1);
    await client.close();
    // the 503 batch, then the same span again at the shutdown
    List<Map<String, Object?>> spans = receiver.spans;
    expect(
      spans.map((Map<String, Object?> s) => s['spanId']).toSet(),
      <Object?>{body0['span']},
    );
    expect(spans.last['traceId'], first.traceId);
  });
}

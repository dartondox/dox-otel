import 'package:dox_orm/dox_orm.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:dox_otel/src/instruments/job_instrument.dart';
import 'package:dox_otel/src/instruments/query_instrument.dart';
import 'package:dox_queue/dox_queue.dart';
import 'package:test/test.dart';

import 'support/tracing.dart';

class QueryJob extends DoxJob {
  @override
  String get queue => 'reports';

  @override
  Future<void> handle() async {
    await QueryBuilder.table('items').get();
  }
}

class FailingJob extends DoxJob {
  @override
  Future<void> handle() async {
    await Future<void>.delayed(const Duration(milliseconds: 1));
    throw StateError('job broke');
  }
}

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
      'CREATE TABLE items (id INTEGER)',
    );
  });

  test('a job is a CONSUMER root span; its query sits below it', () async {
    Tracing t = await Tracing.start();
    JobInstrument jobs = JobInstrument(t.tracer)..start();
    QueryInstrument queries = QueryInstrument(t.tracer)..start();
    addTearDown(jobs.stop);
    addTearDown(queries.stop);
    // like a worker: the processing step, then the run. Inside a
    // request trace the job still starts its own trace.
    QueryJob job = QueryJob();
    await t.inTrace(() async {
      await QueueEvent(
        QueueEventType.processing,
        job: job,
        name: 'query-job',
        id: 'job-7',
        queue: 'emails',
        attempts: 2,
      ).fire();
      await job.dispatchSync();
    });
    // dispatchSync with no processing step
    await QueryJob().dispatchSync();
    List<Map<String, Object?>> spans = await t.spans();
    List<Map<String, Object?>> roots = <Map<String, Object?>>[
      for (Map<String, Object?> s in spans)
        if (s['kind'] == 5) s,
    ];
    expect(roots, hasLength(2));
    Map<String, Object?> worker = roots[0];
    expect(worker['name'], 'process emails');
    expect(worker.containsKey('parentSpanId'), isFalse);
    expect(worker['traceId'], isNot(t.root.traceId));
    expect(attributesOf(worker), <String, Object?>{
      'messaging.system.name': 'dox_queue',
      'messaging.operation.name': 'process',
      'messaging.operation.type': 'process',
      'messaging.destination.name': 'emails',
      'messaging.message.id': 'job-7',
      'dox.job.name': 'query-job',
      'dox.job.attempt': '2',
    });
    Map<String, Object?> sync = roots[1];
    expect(sync['name'], 'process reports');
    expect(attributesOf(sync)['dox.job.name'], 'QueryJob');
    expect(attributesOf(sync)['dox.job.attempt'], '1');
    for (Map<String, Object?> root in roots) {
      Map<String, Object?> query = spans.singleWhere(
        (Map<String, Object?> s) =>
            s['kind'] == 3 && s['traceId'] == root['traceId'],
      );
      expect(query['parentSpanId'], root['spanId']);
    }
  });

  test('a failing job is ERROR and its error goes on', () async {
    Tracing t = await Tracing.start();
    JobInstrument jobs = JobInstrument(t.tracer)..start();
    addTearDown(jobs.stop);
    await expectLater(FailingJob().dispatchSync(), throwsStateError);
    Map<String, Object?> span = (await t.spans()).single;
    expect(span['status'], <String, Object?>{'code': 2});
    expect(attributesOf(span)['error.type'], 'StateError');
    Map<String, Object?> event =
        (span['events'] as List<Object?>).single as Map<String, Object?>;
    expect(event['name'], 'exception');
  });

  test('not sampled: no span; the job still runs', () async {
    Tracing t = await Tracing.start(
      (String endpoint) =>
          OtelConfig(enabled: true, endpoint: endpoint, sampleRatio: 0),
    );
    JobInstrument jobs = JobInstrument(t.tracer)..start();
    QueryInstrument queries = QueryInstrument(t.tracer)..start();
    addTearDown(jobs.stop);
    addTearDown(queries.stop);
    await QueryJob().dispatchSync();
    await expectLater(FailingJob().dispatchSync(), throwsStateError);
    expect(await t.spans(), isEmpty);
  });
}

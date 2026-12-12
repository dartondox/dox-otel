import 'package:dox_cache/dox_cache.dart';
import 'package:dox_orm/dox_orm.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:dox_otel/src/instruments/cache_instrument.dart';
import 'package:dox_otel/src/instruments/query_instrument.dart';
import 'package:dox_otel/src/instruments/schedule_instrument.dart';
import 'package:dox_scheduler/dox_scheduler.dart';
import 'package:test/test.dart';

import 'support/tracing.dart';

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

  Future<void> report() async {
    await QueryBuilder.table('items').get();
  }

  Future<void> broken() async {
    throw StateError('task broke');
  }

  test('a task run is an INTERNAL root span; failed is ERROR', () async {
    List<String> old = <String>[];
    Future<TaskOutcome> oldAround(ScheduledTask task, TaskRun run) {
      old.add(task.name);
      return run();
    }

    Scheduler.around = oldAround;
    Tracing t = await Tracing.start();
    ScheduleInstrument tasks = ScheduleInstrument(t.tracer)..start();
    QueryInstrument queries = QueryInstrument(t.tracer)..start();
    addTearDown(tasks.stop);
    addTearDown(queries.stop);
    Schedule s = Schedule();
    ScheduledTask ok = s.call('nightly-report', report).everyMinute();
    ScheduledTask bad = s.call('broken-task', broken).everyMinute();
    Scheduler scheduler = Scheduler(
      tasks: s.tasks,
      store: CacheStore(MemoryDriver()),
    );
    DateTime now = DateTime.now().toUtc();
    expect(await scheduler.runTask(ok, now, force: true), TaskOutcome.ran);
    expect(await scheduler.runTask(bad, now, force: true), TaskOutcome.failed);
    List<Map<String, Object?>> spans = await t.spans();
    expect(old, <String>['nightly-report', 'broken-task']);
    Map<String, Object?> run = spans.singleWhere(
      (Map<String, Object?> x) => x['name'] == 'nightly-report',
    );
    expect(run['kind'], 1);
    expect(run.containsKey('parentSpanId'), isFalse);
    expect(attributesOf(run)['dox.schedule.outcome'], 'ran');
    expect(run.containsKey('status'), isFalse);
    Map<String, Object?> query = spans.singleWhere(
      (Map<String, Object?> x) => x['kind'] == 3,
    );
    expect(query['traceId'], run['traceId']);
    expect(query['parentSpanId'], run['spanId']);
    Map<String, Object?> failed = spans.singleWhere(
      (Map<String, Object?> x) => x['name'] == 'broken-task',
    );
    expect(failed['status'], <String, Object?>{'code': 2});
    expect(attributesOf(failed)['dox.schedule.outcome'], 'failed');
    expect(attributesOf(failed)['error.type'], 'StateError');
    Map<String, Object?> event =
        (failed['events'] as List<Object?>).single as Map<String, Object?>;
    expect(attributesOf(event)['exception.type'], 'StateError');
  });

  test('not sampled: no span', () async {
    Tracing t = await Tracing.start(
      (String endpoint) =>
          OtelConfig(enabled: true, endpoint: endpoint, sampleRatio: 0),
    );
    ScheduleInstrument tasks = ScheduleInstrument(t.tracer)..start();
    addTearDown(tasks.stop);
    Schedule s = Schedule();
    ScheduledTask ok = s.call('nightly-report', report).everyMinute();
    Scheduler scheduler = Scheduler(
      tasks: s.tasks,
      store: CacheStore(MemoryDriver()),
    );
    expect(
      await scheduler.runTask(ok, DateTime.now().toUtc(), force: true),
      TaskOutcome.ran,
    );
    expect(await t.spans(), isEmpty);
  });

  test('a run that a filter skips sends nothing, also not the cache call '
      'of the filter', () async {
    Tracing t = await Tracing.start();
    ScheduleInstrument tasks = ScheduleInstrument(t.tracer)..start();
    CacheInstrument cache = CacheInstrument(t.tracer)..start();
    addTearDown(tasks.stop);
    addTearDown(cache.stop);
    CacheStore store = CacheStore(MemoryDriver());
    Schedule s = Schedule();
    ScheduledTask task = s
        .call('report', report)
        .everyMinute()
        .when(() async => await store.get('feature:report') != null);
    Scheduler scheduler = Scheduler(
      tasks: s.tasks,
      store: CacheStore(MemoryDriver()),
    );
    expect(
      await scheduler.runTask(task, DateTime.now().toUtc()),
      TaskOutcome.skipped,
    );
    expect(await t.spans(), isEmpty);
  });
}

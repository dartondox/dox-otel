import 'package:dox_orm/dox_orm.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:dox_otel/src/instruments/query_instrument.dart';
import 'package:dox_otel/src/instruments/sql_text.dart';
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
      'CREATE TABLE items (id INTEGER, name TEXT)',
    );
  });

  test('a CLIENT span per query, below the root, with no values', () async {
    Tracing t = await Tracing.start();
    QueryInstrument instrument = QueryInstrument(t.tracer)..start();
    addTearDown(instrument.stop);
    await t.inTrace(() async {
      await QueryBuilder.table('items').where('name', 'secret-value').get();
      await QueryBuilder.table('items')
          .insert(<String, Object>{'id': 4, 'name': 'other-secret'});
    });
    // outside a trace and in an unsampled trace: no span
    await QueryBuilder.table('items').get();
    await t.inUnsampled(() => QueryBuilder.table('items').get());
    List<Map<String, Object?>> spans = await t.spans();
    expect(spans, hasLength(2));
    Map<String, Object?> select = spans[0];
    expect(select['kind'], 3);
    expect(select['name'], 'SELECT items');
    expect(select['traceId'], t.root.traceId);
    expect(select['parentSpanId'], t.root.spanId);
    Map<String, Object?> a = attributesOf(select);
    expect(a['db.system.name'], 'sqlite');
    expect(a['db.operation.name'], 'SELECT');
    expect(a['db.collection.name'], 'items');
    expect(a['db.namespace'], ':memory:');
    expect(a['db.query.text'], contains('items'));
    expect(spans[1]['name'], 'INSERT items');
    expect('$spans', isNot(contains('secret-value')));
    expect('$spans', isNot(contains('other-secret')));
    int start = int.parse(select['startTimeUnixNano'] as String);
    int end = int.parse(select['endTimeUnixNano'] as String);
    expect(end, greaterThanOrEqualTo(start));
  });

  test('captureQueryText off sends no SQL text', () async {
    Tracing t = await Tracing.start(
      (String endpoint) => OtelConfig(
        enabled: true,
        endpoint: endpoint,
        captureQueryText: false,
      ),
    );
    QueryInstrument instrument = QueryInstrument(t.tracer)..start();
    addTearDown(instrument.stop);
    await t.inTrace(() => QueryBuilder.table('items').get());
    Map<String, Object?> span = (await t.spans()).single;
    expect(attributesOf(span).containsKey('db.query.text'), isFalse);
    expect(span['name'], 'SELECT items');
  });

  test('raw SQL with a literal sends no text and no table', () async {
    Tracing t = await Tracing.start();
    QueryInstrument instrument = QueryInstrument(t.tracer)..start();
    addTearDown(instrument.stop);
    await t.inTrace(
      () => SqlQueryBuilder().queryOn(
        SqlQueryBuilder().getDBDriver(),
        "SELECT * FROM items WHERE 'hunter2' = 'hunter2'",
      ),
    );
    Map<String, Object?> span = (await t.spans()).single;
    Map<String, Object?> a = attributesOf(span);
    expect(span['name'], 'SELECT');
    expect(a['db.operation.name'], 'SELECT');
    expect(a.containsKey('db.query.text'), isFalse);
    expect(a.containsKey('db.collection.name'), isFalse);
    expect(a['dox.db.query.text_withheld'], true);
    expect('$span', isNot(contains('hunter2')));
  });

  test('operation and table', () {
    SqlText s = SqlText.parse('select * from "users" where id = ?');
    expect(s.operation, 'SELECT');
    expect(s.table, 'users');
    expect(SqlText.parse('UPDATE `posts` SET a = ?').table, 'posts');
    expect(SqlText.parse('INSERT INTO items (a) VALUES (?)').table, 'items');
    expect(
      SqlText.parse('SELECT * FROM a JOIN b ON a.id = b.id').table,
      isNull,
    );
    expect(
      SqlText.parse('SELECT * FROM a WHERE id IN (SELECT id FROM b)').table,
      isNull,
    );
    expect(SqlText.parse('BEGIN').operation, 'BEGIN');
    expect(SqlText.parse('').operation, isNull);
  });

  test('repeated and many different SQL texts keep the right names', () async {
    Tracing t = await Tracing.start();
    QueryInstrument instrument = QueryInstrument(t.tracer)..start();
    addTearDown(instrument.stop);
    await t.inTrace(() async {
      for (int i = 0; i < 3; i++) {
        await QueryBuilder.table('items').get();
      }
      // more texts than the cache keeps: it is cleared and filled again
      for (int i = 0; i < 600; i++) {
        await SqlQueryBuilder().queryOn(
          SqlQueryBuilder().getDBDriver(),
          'SELECT $i AS n FROM items',
        );
      }
      await QueryBuilder.table('items').get();
    });
    List<Map<String, Object?>> spans = await t.spans();
    List<Object?> names = spans
        .map((Map<String, Object?> s) => s['name'])
        .toList();
    expect(names.where((Object? n) => n == 'SELECT items'), hasLength(604));
    expect('$spans', isNot(contains('SELECT 599')));
  });

  test('only safe texts of at most 2 KB are kept in the shape cache', () async {
    Tracing t = await Tracing.start();
    QueryInstrument instrument = QueryInstrument(t.tracer)..start();
    addTearDown(instrument.stop);
    String long =
        'SELECT id FROM items WHERE ${List<String>.generate(300, (int i) => 'id = $i').join(' OR ')}';
    expect(long.length, greaterThan(2048));
    await t.inTrace(() async {
      DBDriver db = SqlQueryBuilder().getDBDriver();
      await SqlQueryBuilder().queryOn(
        db,
        "SELECT * FROM items WHERE 'x' = 'x'",
      );
      await SqlQueryBuilder().queryOn(db, long);
    });
    expect(instrument.keptShapes(SqlDialect.sqlite), 0);
    await t.inTrace(() => QueryBuilder.table('items').get());
    expect(instrument.keptShapes(SqlDialect.sqlite), 1);
    List<Map<String, Object?>> spans = await t.spans();
    expect(attributesOf(spans[1])['db.query.text'], contains('id = ?'));
  });
}

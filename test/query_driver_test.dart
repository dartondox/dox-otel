import 'package:dox_orm/dox_orm.dart';
import 'package:dox_otel/src/instruments/query_instrument.dart';
import 'package:dox_otel/src/instruments/sql_text.dart';
import 'package:test/test.dart';

import 'support/tracing.dart';

// its own file: the ORM is set up per test isolate
void main() {
  test('the dialect comes from the driver that ran the query', () async {
    // like SqlQueryBuilder.initialize(driver: ...): no database config
    DBDriver sqlite = ConnectionConfig(
      driver: Driver.sqlite,
      database: ':memory:',
      debug: false,
    ).createDriver();
    SqlQueryBuilder().dbDriver = sqlite;
    await sqlite.execute('CREATE TABLE items (id INTEGER)');
    Tracing t = await Tracing.start();
    QueryInstrument instrument = QueryInstrument(t.tracer)..start();
    addTearDown(instrument.stop);
    await t.inTrace(() => QueryBuilder.table('items').get());
    // then a Postgres config, while the default driver stays SQLite
    SqlQueryBuilder().databaseConfig = DatabaseConfig(
      connection: 'pg',
      connections: <String, ConnectionConfig>{
        'pg': ConnectionConfig(
          driver: Driver.postgres,
          database: 'x',
          debug: false,
        ),
      },
    );
    await t.inTrace(() => QueryBuilder.table('items').get());
    List<Map<String, Object?>> spans = await t.spans();
    expect(spans, hasLength(2));
    for (Map<String, Object?> s in spans) {
      Map<String, Object?> a = attributesOf(s);
      expect(a['db.system.name'], 'sqlite');
      expect(a['db.query.text'], 'SELECT * FROM "items"');
      expect(s['name'], 'SELECT items');
    }
    expect(instrument.keptShapes(SqlDialect.sqlite), 1);
  });
}

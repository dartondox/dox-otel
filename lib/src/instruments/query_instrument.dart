import 'package:dox_orm/dox_orm.dart';

import '../otel_tracer.dart';
import '../span.dart';
import '../trace_scope.dart';
import 'instrument.dart';
import 'sql_text.dart';

/// A CLIENT span for each SQL query of dox_orm, after the OpenTelemetry
/// database conventions. Uses `SqlQueryBuilder().listen`, which gives
/// the time of the query; a failed query is not told, so it has no span.
///
/// The values of a query are never sent. The SQL text
/// (`db.query.text`) has placeholders; literals in raw SQL become `?`.
/// With `captureQueryText` off no SQL text is sent.
class QueryInstrument extends Instrument {
  QueryInstrument(this._tracer);

  final OtelTracer _tracer;

  @override
  void start() {
    SqlQueryBuilder().removeListener(_onQuery);
    SqlQueryBuilder().listen(_onQuery);
  }

  @override
  void stop() => SqlQueryBuilder().removeListener(_onQuery);

  static SqlDialect _dialectOf(ConnectionConfig? connection) =>
      switch (connection?.driver) {
        Driver.postgres => SqlDialect.postgres,
        Driver.mysql => SqlDialect.mysql,
        Driver.sqlite => SqlDialect.sqlite,
        null => SqlDialect.other,
      };

  void _onQuery(QueryEvent e) {
    Span? parent = TraceScope.current?.span;
    if (parent == null) return;
    OtelTracer tracer = _tracer;
    ConnectionConfig? connection =
        SqlQueryBuilder().databaseConfig?.connections[e.connection];
    String system = switch (connection?.driver) {
      Driver.postgres => 'postgresql',
      Driver.mysql => 'mysql',
      Driver.sqlite => 'sqlite',
      null => 'other_sql',
    };
    // a sanitizer error must not lose the span: then no text, no table
    String? sql;
    SqlText parts = const SqlText(null, null);
    try {
      String clean = SqlText.sanitize(e.sql, dialect: _dialectOf(connection));
      parts = SqlText.parse(clean);
      sql = clean;
    } catch (_) {
      sql = null;
    }
    String? operation = parts.operation;
    String? table = parts.table;
    List<Attribute> a = <Attribute>[Attribute.string('db.system.name', system)];
    String? database = connection?.database;
    if (database != null && database.isNotEmpty) {
      a.add(Attribute.string('db.namespace', database));
    }
    if (operation != null) {
      a.add(Attribute.string('db.operation.name', operation));
    }
    if (table != null) a.add(Attribute.string('db.collection.name', table));
    if (tracer.config.captureQueryText && sql != null) {
      a.add(
        Attribute.string(
          'db.query.text',
          OtelTracer.cut(sql, tracer.config.maxQueryTextLength),
        ),
      );
    }
    String name = operation == null
        ? system
        : table == null
        ? operation
        : '$operation $table';
    tracer.send(tracer.child(parent, name, SpanKind.client, e.time, a));
  }
}

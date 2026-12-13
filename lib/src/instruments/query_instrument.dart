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
/// The values of a query are never sent. The SQL text (`db.query.text`)
/// and the table are sent only for a text that [SqlText.clean] accepts
/// (names, placeholders, numbers as `?`, plain punctuation): the SQL of
/// the query builder. A raw text with a quote, a comment or anything
/// else sends only its verb and `dox.db.query.text_withheld`. With
/// `captureQueryText` off no SQL text is sent.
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
    _QueryShape shape = _shapeOf(e.sql, _dialectOf(connection), system);
    String? sql = shape.text;
    String? operation = shape.operation;
    String? table = shape.table;
    List<Attribute> a = <Attribute>[Attribute.string('db.system.name', system)];
    String? database = connection?.database;
    if (database != null && database.isNotEmpty) {
      a.add(Attribute.string('db.namespace', database));
    }
    if (operation != null) {
      a.add(Attribute.string('db.operation.name', operation));
    }
    if (table != null) a.add(Attribute.string('db.collection.name', table));
    if (sql == null) {
      // the text had something that is not on the allow-list
      a.add(_withheld);
    } else if (tracer.config.captureQueryText) {
      a.add(
        Attribute.string(
          'db.query.text',
          OtelTracer.cut(sql, tracer.config.maxQueryTextLength),
        ),
      );
    }
    tracer.send(tracer.child(parent, shape.name, SpanKind.client, e.time, a));
  }

  static const Attribute _withheld = Attribute.bool(
    'dox.db.query.text_withheld',
    true,
  );

  /// The shapes of the safe SQL texts seen last, one map per dialect: the
  /// query builder sends the same few texts again and again, and reading
  /// one costs a scan and three regular expressions. Only a safe text of
  /// at most [_maxCachedLength] characters is kept, so a text with values
  /// is never kept alive as a key.
  final List<Map<String, _QueryShape>> _shapes = <Map<String, _QueryShape>>[
    for (SqlDialect _ in SqlDialect.values) <String, _QueryShape>{},
  ];

  /// the most texts kept per dialect
  static const int _maxShapes = 512;

  /// how many texts are kept for [dialect], for tests
  int keptShapes(SqlDialect dialect) => _shapes[dialect.index].length;

  /// the longest text that is kept (eg. not a huge `whereIn`)
  static const int _maxCachedLength = 2048;

  _QueryShape _shapeOf(String raw, SqlDialect dialect, String system) {
    Map<String, _QueryShape> known = _shapes[dialect.index];
    _QueryShape? shape = known[raw];
    if (shape != null) return shape;
    shape = _QueryShape.read(raw, dialect, system);
    if (shape.text != null && raw.length <= _maxCachedLength) {
      if (known.length >= _maxShapes) known.clear();
      known[raw] = shape;
    }
    return shape;
  }
}

/// what a query span takes from one SQL text
class _QueryShape {
  _QueryShape(this.text, this.operation, this.table, this.name);

  /// An unsafe text gives no text and no table, only a statement verb.
  /// An error here must not lose the span: then the same.
  factory _QueryShape.read(String raw, SqlDialect dialect, String system) {
    try {
      String? clean = SqlText.clean(raw, dialect: dialect);
      if (clean == null) {
        String? verb = SqlText.verbOf(raw);
        return _QueryShape(null, verb, null, verb ?? system);
      }
      SqlText parts = SqlText.parse(clean);
      String? operation = parts.operation;
      String? table = parts.table;
      String name = operation == null
          ? system
          : table == null
          ? operation
          : '$operation $table';
      return _QueryShape(clean, operation, table, name);
    } catch (_) {
      return _QueryShape(null, null, null, system);
    }
  }

  final String? text;
  final String? operation;
  final String? table;
  final String name;
}

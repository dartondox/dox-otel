import 'package:dox_otel/src/instruments/sql_text.dart';
import 'package:test/test.dart';

import 'support/sql_fuzz.dart';

const SqlDialect pg = SqlDialect.postgres;
const SqlDialect my = SqlDialect.mysql;
const SqlDialect lite = SqlDialect.sqlite;
const SqlDialect other = SqlDialect.other;

String clean(String sql, [SqlDialect dialect = pg]) =>
    SqlText.sanitize(sql, dialect: dialect);

void main() {
  group('the SQL of the query builder stays the same string', () {
    Map<SqlDialect, List<String>> builder = <SqlDialect, List<String>>{
      pg: <String>[
        r'SELECT * FROM "users" WHERE "email" = @email_p0 AND "id" = ANY(@id_p1) ORDER BY "id" desc LIMIT @dox_limit',
        r'SELECT count(*) as total FROM "users" WHERE "id" > @id_p0',
        r'SELECT "id","users"."email" as "mail" FROM "users" WHERE "name" like @name_p0 LIMIT @dox_limit',
        r'UPDATE "users" SET "name" = @name_p1 WHERE "id" = @id_p0',
        r'DELETE FROM "users" WHERE "id" = @id_p0',
      ],
      my: <String>[
        'SELECT * FROM `users` WHERE `email` = @email_p0 AND `id` IN (@id_p1,@id_p2) ORDER BY `id` desc LIMIT @dox_limit',
        'SELECT count(*) as total FROM `users` WHERE `id` > @id_p0',
        'SELECT `id`,`users`.`email` as `mail` FROM `users` WHERE `name` like @name_p0 LIMIT @dox_limit',
        'UPDATE `users` SET `name` = @name_p1 WHERE `id` = @id_p0',
        'DELETE FROM `users` WHERE `id` = @id_p0',
      ],
      lite: <String>[
        'SELECT * FROM "users" WHERE "email" = @email_p0 AND "id" IN (@id_p1,@id_p2) ORDER BY "id" desc LIMIT @dox_limit',
        'SELECT count(*) as total FROM "users" WHERE "id" > @id_p0',
        'SELECT "id","users"."email" as "mail" FROM "users" WHERE "name" like @name_p0 LIMIT @dox_limit',
        'UPDATE "users" SET "name" = @name_p1 WHERE "id" = @id_p0',
        'DELETE FROM "users" WHERE "id" = @id_p0',
      ],
    };
    for (MapEntry<SqlDialect, List<String>> e in builder.entries) {
      test(e.key.name, () {
        for (String sql in e.value) {
          expect(identical(clean(sql, e.key), sql), isTrue, reason: sql);
        }
        expect(SqlText.parse(clean(e.value.first, e.key)).table, 'users');
      });
    }
  });

  test('a backslash in a text hides the rest, on every dialect', () {
    for (SqlDialect d in SqlDialect.values) {
      expect(
        clean(r"SELECT * FROM t WHERE path = 'C:\' AND token = 'abc123'", d),
        'SELECT * FROM t WHERE path = ?',
      );
      expect(
        clean(
          r"SELECT * FROM u WHERE a = 'it\'s hunter2secret' AND b = 'x'",
          d,
        ),
        'SELECT * FROM u WHERE a = ?',
      );
    }
  });

  test('a backslash in a quoted name hides the rest', () {
    expect(clean(r'''SELECT "a\", "b", 'secret', "c" FROM t'''), 'SELECT ?');
    expect(clean(r"SELECT `a\`, 'secret' FROM t", my), 'SELECT ?');
  });

  test("E'..', N'..', X'..', B'..' are one literal", () {
    expect(
      clean("SELECT N'secret', X'DEAD', b'101', e'x'"),
      'SELECT ?, ?, ?, ?',
    );
    expect(clean(r"SELECT E'it\'s secret'"), 'SELECT ?');
    expect(clean("SELECT name'x'"), 'SELECT name?');
  });

  test('a number that ends with a prefix letter does not throw', () {
    for (String sql in <String>["5x.e'E", "1.e'x'", "1e+e'x'", "0xe'e'"]) {
      for (SqlDialect d in SqlDialect.values) {
        expect(SqlTextLeak.of(clean(sql, d)), isFalse, reason: '$sql $d');
      }
    }
  });

  test(r'dollar quotes on Postgres; any other $ hides the rest', () {
    expect(clean(r'SELECT $$hunter2secret$$'), 'SELECT ?');
    expect(clean(r'SELECT $tag$a $ b$tag$, $1'), r'SELECT ?, $1');
    expect(clean(r'SELECT $tag$secret'), 'SELECT ?');
    expect(clean(r'SELECT $$secret$$', my), 'SELECT ?');
    expect(clean(r'SELECT $x, 1', lite), 'SELECT ?');
    expect(clean(r'SELECT $1, $2', lite), r'SELECT $1, $2');
  });

  test('"..." by dialect', () {
    String sql = 'SELECT * FROM u WHERE email = "ann@example.com"';
    expect(clean(sql, my), 'SELECT * FROM u WHERE email = ?');
    expect(clean(sql, lite), 'SELECT * FROM u WHERE email = ?');
    expect(clean(sql, other), 'SELECT * FROM u WHERE email = ?');
    expect(clean(sql), sql);
    // SQLite: a plain name stays a name
    expect(clean('SELECT "secret" FROM t', lite), 'SELECT "secret" FROM t');
    expect(clean('SELECT "se cret" FROM t', lite), 'SELECT ? FROM t');
  });

  test('SQLite brackets are names; other engines hide them', () {
    expect(clean("SELECT [a'b] FROM t", lite), "SELECT [a'b] FROM t");
    expect(clean("SELECT [a'b] FROM t", other), 'SELECT ? FROM t');
    // Postgres: a bracket is nothing special, the text in it is hidden
    expect(clean("SELECT a['secret'] FROM t"), 'SELECT a[?] FROM t');
  });

  test('backticks hide the rest on Postgres and other engines', () {
    expect(clean("SELECT `a', 'secret' FROM t"), 'SELECT ?');
    expect(clean("SELECT `a', 'secret' FROM t", other), 'SELECT ?');
  });

  test('comments go; a quote in a comment means nothing', () {
    expect(
      clean("-- don't\nSELECT * FROM u WHERE pw = 'hunter2secret'"),
      '\nSELECT * FROM u WHERE pw = ?',
    );
    expect(clean("/* it's */ SELECT 'hunter2secret'"), ' SELECT ?');
    expect(clean("SELECT 1 # it's\n, 'secret'", my), 'SELECT ? \n, ?');
    expect(clean("/* a /* 'b' */ 'c' */ SELECT 'd'"), ' SELECT ?');
    expect(clean("SELECT 1 /* open 'secret'"), 'SELECT ? ');
  });

  test('hex, exponent and decimal numbers are hidden', () {
    expect(
      clean('SELECT * FROM u WHERE card = 0xDEADBEEF'),
      'SELECT * FROM u WHERE card = ?',
    );
    expect(
      clean('SELECT * FROM u WHERE x = 1e10 AND y = 2.5E-3 AND z = .5'),
      'SELECT * FROM u WHERE x = ? AND y = ? AND z = ?',
    );
    expect(
      clean('SELECT col1 FROM t2 WHERE a = :a1 AND b = @b2'),
      'SELECT col1 FROM t2 WHERE a = :a1 AND b = @b2',
    );
  });

  test('anything that does not end hides the rest', () {
    expect(clean("SELECT 'hunter2secret AND x = 1"), 'SELECT ?');
    expect(clean('SELECT "open name'), 'SELECT ?');
    expect(clean('SELECT `open', my), 'SELECT ?');
    expect(clean('SELECT [open', lite), 'SELECT ?');
  });

  test('non-ASCII text and names', () {
    expect(
      clean("UPDATE u SET pw='ünïcödé-secret' WHERE id=5"),
      'UPDATE u SET pw=? WHERE id=?',
    );
    expect(
      clean('SELECT * FROM tablé2 WHERE ünï3 = 4'),
      'SELECT * FROM tablé2 WHERE ünï3 = ?',
    );
  });

  test('a long text is read in one pass', () {
    String sql =
        "SELECT * FROM u WHERE ${List<String>.generate(2000, (int i) => "c$i = 'v$i'").join(' AND ')}";
    expect(sql.length, greaterThan(8 * 1024));
    String out = clean(sql);
    expect(out, isNot(contains("'")));
    expect(out, contains('c1999 = ?'));
  });

  test('parse reads the sanitized text: no literal becomes a name', () {
    String sql = clean("SELECT 'x FROM secret_table' FROM users");
    expect(SqlText.parse(sql).table, 'users');
  });

  group('fuzz: no literal or comment survives, nothing throws', () {
    for (SqlDialect d in SqlDialect.values) {
      test(d.name, () {
        int checked = 0;
        for (int seed in <int>[1, 2, 3]) {
          SqlFuzz fuzz = SqlFuzz(seed * 31 + d.index, d);
          for (int k = 0; k < 4000; k++) {
            String sql = fuzz.query();
            String out = clean(sql, d);
            SqlText parts = SqlText.parse(out);
            String name = '${parts.operation ?? ''} ${parts.table ?? ''}';
            if (SqlFuzz.leaks(out) || SqlFuzz.leaks(name)) {
              fail('leak ($d, seed $seed, case $k):\n$sql\n-> $out');
            }
            checked++;
          }
        }
        expect(checked, 12000);
      });
    }
  });
}

/// a mark of the fuzz in a text
class SqlTextLeak {
  static bool of(String text) => text.contains("'");
}

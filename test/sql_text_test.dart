import 'package:dox_otel/src/instruments/sql_text.dart';
import 'package:test/test.dart';

String clean(String sql, {bool mysql = false}) =>
    SqlText.sanitize(sql, mysql: mysql);

void main() {
  test('a backslash escape keeps the string closed', () {
    String out = clean(
      r"SELECT * FROM u WHERE a = 'it\'s hunter2secret' AND b = 'x'",
    );
    expect(out, 'SELECT * FROM u WHERE a = ? AND b = ?');
  });

  test("E'..', N'..', X'..', B'..' are one literal", () {
    expect(
      clean(r"SELECT * FROM u WHERE a = E'it\'s hunter2secret'"),
      'SELECT * FROM u WHERE a = ?',
    );
    expect(
      clean("SELECT N'secret', X'DEAD', b'101', e'x'"),
      'SELECT ?, ?, ?, ?',
    );
    // a name that ends with e stays a name
    expect(clean("SELECT name'x'"), 'SELECT name?');
  });

  test('dollar quotes are hidden; \$1 stays', () {
    expect(clean(r'SELECT $$hunter2secret$$'), 'SELECT ?');
    expect(clean(r'SELECT $tag$hunter2 $ secret$tag$, $1'), r'SELECT ?, $1');
    expect(clean(r'SELECT $tag$hunter2secret'), 'SELECT ?');
  });

  test('"..." is a string on MySQL, a name elsewhere', () {
    String sql = 'SELECT * FROM u WHERE email = "ann@example.com"';
    expect(clean(sql, mysql: true), 'SELECT * FROM u WHERE email = ?');
    expect(clean(sql), sql);
    expect(
      clean('SELECT * FROM "users" WHERE "id" = \$1'),
      'SELECT * FROM "users" WHERE "id" = \$1',
    );
  });

  test('comments go; a quote in a comment means nothing', () {
    expect(
      clean("-- don't\nSELECT * FROM u WHERE pw = 'hunter2secret'"),
      '\nSELECT * FROM u WHERE pw = ?',
    );
    expect(clean("/* it's */ SELECT 'hunter2secret'"), ' SELECT ?');
    expect(clean("SELECT 1 # it's\n, 'secret'", mysql: true), 'SELECT ? \n, ?');
    // nested-looking comments: all of it goes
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
      clean('SELECT * FROM u WHERE pin=1234'),
      'SELECT * FROM u WHERE pin=?',
    );
    expect(
      clean('SELECT col1 FROM t2 WHERE a = :a1 AND b = @b2'),
      'SELECT col1 FROM t2 WHERE a = :a1 AND b = @b2',
    );
  });

  test('an unterminated string hides all the rest', () {
    expect(clean("SELECT 'hunter2secret AND x = 1"), 'SELECT ?');
    expect(clean(r"SELECT 'ends with \"), 'SELECT ?');
    expect(clean('SELECT "open name'), 'SELECT ?');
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

  test('a text with only placeholders is the same string', () {
    String sql = r'SELECT * FROM "users" WHERE "email" = $1 AND "id" = $2';
    expect(identical(clean(sql), sql), isTrue);
  });

  test('parse reads the sanitized text: no literal becomes a name', () {
    String sql = clean("SELECT 'x FROM secret_table' FROM users");
    expect(SqlText.parse(sql).table, 'users');
  });
}

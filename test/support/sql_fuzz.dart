import 'dart:math';

import 'package:dox_otel/src/instruments/sql_text.dart';

/// What a query span would send for [sql]: the clean text (or null when
/// it is withheld), the span name and the table.
class SqlOut {
  SqlOut(String sql, SqlDialect dialect) {
    String? clean = SqlText.clean(sql, dialect: dialect);
    text = clean;
    if (clean == null) {
      name = SqlText.verbOf(sql) ?? 'db';
      table = null;
    } else {
      SqlText parts = SqlText.parse(clean);
      name = '${parts.operation} ${parts.table}';
      table = parts.table;
    }
  }

  late final String? text;
  late final String name;
  late final String? table;

  /// true when [mark] is in anything that would be sent
  bool shows(String mark) =>
      (text?.contains(mark) ?? false) ||
      name.contains(mark) ||
      (table?.contains(mark) ?? false);
}

/// A token-grammar fuzz of SQL texts with a model of each dialect: every
/// literal and every comment holds the mark `SECRET` (a number holds
/// `7319`). Names and the rest never do. It makes the forms that fooled
/// the earlier cleaners: `--` with no space, nested comments on every
/// dialect, `#`, `@` and `:` before a literal, backslashes, every string
/// prefix and dollar quotes.
class SqlFuzz {
  SqlFuzz(int seed, this.dialect) : _r = Random(seed);

  final Random _r;
  final SqlDialect dialect;

  static const String _nasty = "'\"`\\\$-/*#[]{}\n\r\té\u{1F600}?:@();,x0 ";

  T _pick<T>(List<T> list) => list[_r.nextInt(list.length)];

  String _junk(int max) {
    StringBuffer b = StringBuffer();
    int count = _r.nextInt(max);
    for (int i = 0; i < count; i++) {
      b.write(_nasty[_r.nextInt(_nasty.length)]);
    }
    return b.toString();
  }

  bool get _my => dialect == SqlDialect.mysql;

  String literal() {
    String body = '${_junk(6)}SECRET${_junk(6)}';
    String plain = body.replaceAll("'", "''");
    String escaped = body.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
    return _pick(<String Function()>[
      () => "'${_my ? escaped : plain}'",
      () =>
          "${_pick(<String>['E', 'e', 'N', 'n', 'X', 'x', 'B', 'b', 'U&', '_utf8'])}'$escaped'",
      () =>
          '\$${_pick(<String>['', 'a', 'tag_1', 'é'])}\$${body.replaceAll(r'$', '')}\$${_pick(<String>['', 'a'])}\$',
      // "..." is a text on MySQL; on SQLite one that is not a plain name
      // (a word-like one is the known limit); a name on Postgres
      () => dialect == SqlDialect.postgres
          ? "'x'"
          : '"${body.replaceAll('"', '""')} @"',
      () => '@\$\$${body.replaceAll(r'$', '')}\$\$',
      () => _pick(<String>[
        '73190',
        '0x7319AB',
        '7319.5',
        '.7319',
        '7319e-3',
        '7319e+e',
      ]),
      () => '${_pick(<String>['@', ':', 'a--', '5--', '@7', ''])}\'$plain\'',
    ])();
  }

  String name() {
    if (_my) return '`${_pick(<String>['users', 'a_1', 'n\$x'])}`';
    return _pick(<String>['"users"', '"a_1"', 'users', 't.col']);
  }

  String comment() {
    String body = '${_junk(4)}SECRET${_junk(4)}';
    return _pick(<String>[
      '-- ${body.replaceAll('\n', '')}\n',
      '--${body.replaceAll('\n', '')}\n',
      '/* ${body.replaceAll('*/', '')} */',
      '/* a /* ${body.replaceAll('*/', '').replaceAll('/*', '')} */ b */',
      '# ${body.replaceAll('\n', '')}\n',
    ]);
  }

  String query() {
    StringBuffer b = StringBuffer(
      _pick(<String>['SELECT ', 'UPDATE t SET a = ', 'DELETE FROM t WHERE ']),
    );
    int count = 1 + _r.nextInt(6);
    for (int i = 0; i < count; i++) {
      switch (_r.nextInt(5)) {
        case 0:
        case 4:
          b.write(literal());
        case 1:
          b.write(name());
        case 2:
          b.write(comment());
        default:
          b.write(
            _pick(<String>[
              ' , ',
              ' = ',
              ' AND ',
              '(',
              ')',
              ' ? ',
              r' $1 ',
              ' @p0 ',
              '::int ',
            ]),
          );
      }
      b.write(_pick(<String>[' ', '\n']));
    }
    return b.toString();
  }
}

/// Random byte soup around the mark `mark!7` inside every quote and
/// comment form. The mark has `!`, so it is never a plain name: in any
/// dialect it may never show.
class SqlSoup {
  SqlSoup(int seed) : _r = Random(seed);

  final Random _r;

  static const String mark = 'mark!7';

  static const String _chars =
      "abcSELECT \t\n'\"`\\\$-/*#[]{}()@:;,.=<>?0123456789é\u{1F600}eEnNxXbB_";

  static const List<(String, String)> _forms = <(String, String)>[
    ("'", "'"),
    ('"', '"'),
    ('`', '`'),
    ('[', ']'),
    ('{', '}'),
    (r'$$', r'$$'),
    (r'$t$', r'$t$'),
    ('/*', '*/'),
    ('/* /*', '*/ */'),
    ('--', '\n'),
    ('-- ', '\n'),
    ('#', '\n'),
    ("E'", "'"),
    ("N'", "'"),
    ("X'", "'"),
    (r"'\", "'"),
    ('@', ''),
    (':', ''),
  ];

  String _soup(int max) {
    StringBuffer b = StringBuffer();
    int count = _r.nextInt(max);
    for (int i = 0; i < count; i++) {
      b.write(_chars[_r.nextInt(_chars.length)]);
    }
    return b.toString();
  }

  String text() {
    (String, String) form = _forms[_r.nextInt(_forms.length)];
    return '${_soup(12)}${form.$1}${_soup(4)}$mark${_soup(4)}${form.$2}${_soup(12)}';
  }
}

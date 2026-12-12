import 'dart:math';

import 'package:dox_otel/src/instruments/sql_text.dart';

/// A token-grammar fuzz of SQL texts, with a model of what each dialect
/// really reads as a literal. Each literal and each comment holds the
/// mark `SECRET` (or the digits `7319` for a number); names and the rest
/// never do. A sanitizer must leave no mark.
class SqlFuzz {
  SqlFuzz(int seed, this.dialect) : _r = Random(seed);

  final Random _r;
  final SqlDialect dialect;

  /// characters that make trouble, with no `SECRET` and no `7319`
  static const String _nasty = "'\"`\\\$-/*#[]\n\r\té\u{1F600}?:@();,x0 ";

  T _pick<T>(List<T> list) => list[_r.nextInt(list.length)];

  String _junk(int max) {
    StringBuffer b = StringBuffer();
    int count = _r.nextInt(max);
    for (int i = 0; i < count; i++) {
      b.write(_nasty[_r.nextInt(_nasty.length)]);
    }
    return b.toString();
  }

  bool get _pg => dialect == SqlDialect.postgres;
  bool get _my => dialect == SqlDialect.mysql;
  bool get _lite => dialect == SqlDialect.sqlite;

  /// a literal that the dialect reads as a text or a number
  String literal() {
    String body = '${_junk(6)}SECRET${_junk(6)}';
    int form = _r.nextInt(7);
    switch (form) {
      case 0:
        // '..': '' is a quote; MySQL escapes with a backslash, the others
        // read a backslash as a plain character
        String s = body.replaceAll("'", "''");
        if (_my) s = s.replaceAll(r'\', r'\\');
        return "'$s'";
      case 1:
        if (_pg) {
          return "E'${body.replaceAll(r'\', r'\\').replaceAll("'", r"\'")}'";
        }
        return "N'${body.replaceAll("'", "''").replaceAll(r'\', _my ? r'\\' : r'\')}'";
      case 2:
        if (_pg) {
          String tag = _pick(<String>['', 'a', 'tag_1', 'é']);
          return '\$$tag\$${body.replaceAll(r'$', '')}\$$tag\$';
        }
        return "X'7319AB'";
      case 3:
        if (_my) {
          return '"${body.replaceAll(r'\', r'\\').replaceAll('"', '""')}"';
        }
        if (_lite) {
          // SQLite reads "..." as a text when no such column exists
          return '"${body.replaceAll('"', '""')} @x"';
        }
        return "B'0111'";
      case 4:
        return _pick(<String>[
          '73190',
          '0x7319AB',
          '7319.5',
          '.7319',
          '7319e-3',
        ]);
      default:
        return "'${body.replaceAll("'", "''").replaceAll(r'\', _my ? r'\\' : r'\')}'";
    }
  }

  /// a quoted name: never a mark
  String name() {
    if (_my) return '`${_junk(5).replaceAll('`', '``')}`';
    if (_lite) {
      return _pick(<String>[
        '"${_pick(<String>['users', 'a_1', 'n\$x', 'é'])}"',
        '[${_junk(5).replaceAll(']', '').replaceAll(r'\', '')}]',
        '`${_junk(5).replaceAll('`', '``')}`',
      ]);
    }
    return '"${_junk(5).replaceAll('"', '""')}"';
  }

  /// a comment that holds the mark
  String comment() {
    String body = '${_junk(4)}SECRET${_junk(4)}';
    List<String> forms = <String>[
      '-- ${body.replaceAll('\n', '').replaceAll('\r', '')}\n',
      '/* ${body.replaceAll('*/', '').replaceAll('/*', '')} */',
    ];
    if (_my) forms.add('# ${body.replaceAll('\n', '')}\n');
    if (_pg) {
      forms.add(
        '/* a /* ${body.replaceAll('*/', '').replaceAll('/*', '')} */ b */',
      );
    }
    return _pick(forms);
  }

  String query() {
    StringBuffer b = StringBuffer('SELECT ');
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
            _pick(<String>[' , ', ' = ', ' AND ', '(', ')', ' FROM t ', ' ? ']),
          );
          if (_pg) b.write(_pick(<String>['::int ', r' $1 ', '']));
      }
      // sometimes no space: a number right before a quote, eg. `1.e'x'`
      b.write(_pick(<String>[' ', '\n', '']));
    }
    return b.toString();
  }

  /// true when [text] holds a mark
  static bool leaks(String text) =>
      text.contains('SECRET') || text.contains('7319');
}

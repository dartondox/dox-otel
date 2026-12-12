/// The operation and the table of an SQL text, read without a parser,
/// for the span name (`{db.operation.name} {db.collection.name}`).
class SqlText {
  const SqlText(this.operation, this.table);

  /// the first word in upper case, eg. `SELECT`; null for no word
  final String? operation;

  /// The one table of a simple query; null when there is none, or more
  /// than one (a join, a sub-query).
  final String? table;

  static final RegExp _word = RegExp(r'^\s*([A-Za-z]+)');
  static final RegExp _target = RegExp(
    r'''\b(?:from|into|update|table)\s+([`"\[]?[\w.$]+[`"\]]?)''',
    caseSensitive: false,
  );
  static final RegExp _many = RegExp(
    r'\bjoin\b|\(\s*select\b|\bunion\b|,\s*[`"\[]?\w+[`"\]]?\s+where\b',
    caseSensitive: false,
  );

  static SqlText parse(String sql) {
    Match? word = _word.firstMatch(sql);
    String? operation = word?.group(1)?.toUpperCase();
    if (operation == null) return const SqlText(null, null);
    Iterable<Match> targets = _target.allMatches(sql);
    if (targets.length != 1 || _many.hasMatch(sql)) {
      return SqlText(operation, null);
    }
    String table = targets.first.group(1)!;
    return SqlText(operation, table.replaceAll(RegExp(r'[`"\[\]]'), ''));
  }

  /// [sql] with every literal as `?` and every comment taken out, in one
  /// pass. It errs on the safe side: it hides more, never less.
  ///
  /// - `'...'` (also with a prefix: `E'..'`, `N'..'`, `X'..'`, `B'..'`):
  ///   a backslash escapes the next character, `''` is a quote.
  /// - `"..."`: a text when [mysql] is true; else a name, kept as it is.
  /// - `$$...$$` and `$tag$...$tag$` (Postgres): a text. `$1` stays.
  /// - numbers, also hex (`0xFF`), with a point or an exponent.
  /// - `-- ...`, `/* ... */` (nested ones too) and, with [mysql],
  ///   `# ...`: taken out; a quote inside them means nothing.
  /// - a text, a quoted name or a comment that does not end hides all
  ///   the rest.
  ///
  /// Placeholders (`?`, `$1`, `@name`, `:name`) and names stay. For a
  /// text with no literal and no comment (the SQL of the query builder)
  /// it reads each character once and makes no new string.
  static String sanitize(String sql, {bool mysql = false}) =>
      _Sanitizer(sql, mysql).run();
}

class _Sanitizer {
  _Sanitizer(this.sql, this.mysql) : n = sql.length;

  final String sql;
  final bool mysql;
  final int n;

  StringBuffer? _out;

  /// the end of the text that is copied to [_out] already
  int _copied = 0;

  static const int _quote = 0x27; // '
  static const int _dquote = 0x22; // "
  static const int _backtick = 0x60;
  static const int _backslash = 0x5C;
  static const int _dollar = 0x24;
  static const int _minus = 0x2D;
  static const int _plus = 0x2B;
  static const int _slash = 0x2F;
  static const int _star = 0x2A;
  static const int _hash = 0x23;
  static const int _dot = 0x2E;

  String run() {
    int i = 0;
    while (i < n) {
      int c = sql.codeUnitAt(i);
      if (c == _quote) {
        int start = _prefixed(i) ? i - 1 : i;
        i = _replace(start, _quoted(i, _quote));
      } else if (c == _dquote) {
        int end = _quoted(i, _dquote);
        i = mysql || end > n ? _replace(i, end) : end;
      } else if (c == _backtick) {
        int end = _quotedName(i, _backtick);
        i = end > n ? _replace(i, end) : end;
      } else if (c == _minus && _at(i + 1) == _minus) {
        i = _cut(i, _lineEnd(i));
      } else if (c == _hash && mysql) {
        i = _cut(i, _lineEnd(i));
      } else if (c == _slash && _at(i + 1) == _star) {
        i = _cut(i, _blockEnd(i));
      } else if (c == _dollar && !_word(_at(i - 1))) {
        int end = _dollarQuoted(i);
        i = end < 0 ? i + 1 : _replace(i, end);
      } else if (_digit(c) && !_word(_at(i - 1)) ||
          c == _dot && _digit(_at(i + 1)) && !_word(_at(i - 1))) {
        i = _replace(i, _numberEnd(i));
      } else {
        i++;
      }
    }
    StringBuffer? out = _out;
    if (out == null) return sql;
    if (_copied < n) out.write(sql.substring(_copied));
    return out.toString();
  }

  /// the code unit at [i], or -1 outside the text
  int _at(int i) => i >= 0 && i < n ? sql.codeUnitAt(i) : -1;

  /// true for `E'`, `N'`, `X'`, `B'` (any case) not inside a name
  bool _prefixed(int i) {
    int p = _at(i - 1) | 0x20;
    if (p != 0x65 && p != 0x6E && p != 0x78 && p != 0x62) return false;
    return !_word(_at(i - 2));
  }

  /// `?` for [start] to [end] (past the end of the text: all the rest)
  int _replace(int start, int end) {
    StringBuffer out = _out ??= StringBuffer();
    out.write(sql.substring(_copied, start));
    out.write('?');
    _copied = end > n ? n : end;
    return _copied;
  }

  /// nothing for [start] to [end]: a comment
  int _cut(int start, int end) {
    StringBuffer out = _out ??= StringBuffer();
    out.write(sql.substring(_copied, start));
    _copied = end > n ? n : end;
    return _copied;
  }

  /// the end (after the closing quote) of a text that opens with
  /// [quote] at [i]; a backslash escapes, a doubled quote is a quote.
  /// n + 1 when it does not end.
  int _quoted(int i, int quote) {
    int j = i + 1;
    while (j < n) {
      int c = sql.codeUnitAt(j);
      if (c == _backslash) {
        j += 2;
        continue;
      }
      if (c == quote) {
        if (_at(j + 1) == quote) {
          j += 2;
          continue;
        }
        return j + 1;
      }
      j++;
    }
    return n + 1;
  }

  /// like [_quoted] with no backslash escape: a quoted name
  int _quotedName(int i, int quote) {
    int j = i + 1;
    while (j < n) {
      if (sql.codeUnitAt(j) == quote) {
        if (_at(j + 1) == quote) {
          j += 2;
          continue;
        }
        return j + 1;
      }
      j++;
    }
    return n + 1;
  }

  /// the end of a `--` (or `#`) comment: its new line stays
  int _lineEnd(int i) {
    int j = sql.indexOf('\n', i);
    return j < 0 ? n : j;
  }

  /// the end of a `/* */` comment, nested ones too; n + 1 when it does
  /// not end
  int _blockEnd(int i) {
    int depth = 0;
    int j = i;
    while (j < n - 1) {
      int c = sql.codeUnitAt(j);
      int d = sql.codeUnitAt(j + 1);
      if (c == _slash && d == _star) {
        depth++;
        j += 2;
      } else if (c == _star && d == _slash) {
        depth--;
        j += 2;
        if (depth == 0) return j;
      } else {
        j++;
      }
    }
    return n + 1;
  }

  /// The end of `$tag$...$tag$` that starts at [i]; -1 when [i] does not
  /// open one (eg. `$1`); n + 1 when it does not end.
  int _dollarQuoted(int i) {
    int j = i + 1;
    if (j < n && _digit(sql.codeUnitAt(j))) return -1;
    while (j < n && _tagChar(sql.codeUnitAt(j))) {
      j++;
    }
    if (j >= n || sql.codeUnitAt(j) != _dollar) return -1;
    String tag = sql.substring(i, j + 1);
    int close = sql.indexOf(tag, j + 1);
    return close < 0 ? n + 1 : close + tag.length;
  }

  /// the end of a number at [i]: digits, letters (hex, an exponent), a
  /// point, and a sign right after an exponent
  int _numberEnd(int i) {
    int j = i;
    while (j < n) {
      int c = sql.codeUnitAt(j);
      if (_word(c) || c == _dot) {
        j++;
      } else if ((c == _plus || c == _minus) &&
          (_at(j - 1) | 0x20) == 0x65 &&
          !_hex(i, j)) {
        j++;
      } else {
        break;
      }
    }
    return j;
  }

  /// true when the number from [i] to [j] is hex (`0x...`)
  bool _hex(int i, int j) =>
      j - i > 2 && _at(i) == 0x30 && (_at(i + 1) | 0x20) == 0x78;

  static bool _digit(int c) => c >= 0x30 && c <= 0x39;

  static bool _tagChar(int c) =>
      _digit(c) ||
      (c >= 0x41 && c <= 0x5A) ||
      (c >= 0x61 && c <= 0x7A) ||
      c == 0x5F ||
      c > 0x7F;

  /// a letter, a digit, `_`, `$`, `@` or `:`: a number after it is a
  /// part of a name or a placeholder
  static bool _word(int c) =>
      _tagChar(c) || c == _dollar || c == 0x40 || c == 0x3A;
}

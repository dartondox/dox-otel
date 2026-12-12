/// The SQL dialect of a connection: it says what a quote means.
enum SqlDialect { postgres, mysql, sqlite, other }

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
  /// pass. It errs on the safe side: a part whose end depends on a rule
  /// of the dialect that may be set otherwise hides all the rest of the
  /// text (one `?`).
  ///
  /// - `'...'` (also `E'..'`, `N'..'`, `X'..'`, `B'..'`): a text; `''` is
  ///   a quote. A backslash in it hides the rest, on every dialect: it is
  ///   an escape on MySQL (by default) and in `E'..'`, and a plain
  ///   character elsewhere.
  /// - `"..."`: a name on Postgres (`""` is a quote); a text on MySQL and
  ///   [SqlDialect.other]; on SQLite a name when it holds only letters,
  ///   digits, `_` and `$` (what the query builder writes), else a text.
  ///   A backslash in it hides the rest.
  /// - `` `...` ``: a name on MySQL and SQLite; it hides the rest on
  ///   Postgres and [SqlDialect.other]. `[...]`: a name on SQLite, `?`
  ///   on [SqlDialect.other].
  /// - `$1`: a placeholder. `$$...$$` and `$tag$...$tag$`: a text on
  ///   Postgres. Any other `$` that does not follow a name hides the rest.
  /// - numbers, also hex, with a point or an exponent: `?`.
  /// - `-- ...`, `/* ... */` (nested ones too) and, on MySQL and
  ///   [SqlDialect.other], `# ...`: taken out.
  /// - a text, a name, a dollar quote or a comment that does not end
  ///   hides the rest.
  ///
  /// Placeholders (`?`, `$1`, `@name`, `:name`) and names stay. For the
  /// SQL of the query builder (names, placeholders, no literal) it reads
  /// each character once and gives the same string back.
  static String sanitize(String sql, {SqlDialect dialect = SqlDialect.other}) =>
      _Sanitizer(sql, dialect).run();
}

class _Sanitizer {
  _Sanitizer(this.sql, this.dialect) : n = sql.length;

  final String sql;
  final SqlDialect dialect;
  final int n;

  StringBuffer? _out;

  /// the end of the text that is copied to [_out] already
  int _copied = 0;

  /// set when the rest of the text is hidden
  bool _done = false;

  static const int _quote = 0x27; // '
  static const int _dquote = 0x22; // "
  static const int _backtick = 0x60;
  static const int _open = 0x5B; // [
  static const int _close = 0x5D; // ]
  static const int _backslash = 0x5C;
  static const int _dollar = 0x24;
  static const int _minus = 0x2D;
  static const int _plus = 0x2B;
  static const int _slash = 0x2F;
  static const int _star = 0x2A;
  static const int _hash = 0x23;
  static const int _dot = 0x2E;

  /// not found, or the end depends on a rule we can not be sure of
  static const int _unsure = -1;

  String run() {
    int i = 0;
    while (i < n && !_done) {
      int c = sql.codeUnitAt(i);
      if (c == _quote) {
        int start = _prefixed(i) ? i - 1 : i;
        i = _replaceOrRest(start, _quotedEnd(i, _quote));
      } else if (c == _dquote) {
        i = _doubleQuoted(i);
      } else if (c == _backtick) {
        bool name = dialect == SqlDialect.mysql || dialect == SqlDialect.sqlite;
        i = name ? _keepOrRest(i, _quotedEnd(i, _backtick)) : _rest(i);
      } else if (c == _open && dialect == SqlDialect.sqlite) {
        i = _keepOrRest(i, _bracketEnd(i));
      } else if (c == _open && dialect == SqlDialect.other) {
        // a name on some engines, nothing special on others: hidden
        i = _replaceOrRest(i, _bracketEnd(i));
      } else if (c == _minus && _at(i + 1) == _minus) {
        i = _cut(i, _lineEnd(i));
      } else if (c == _hash &&
          (dialect == SqlDialect.mysql || dialect == SqlDialect.other)) {
        i = _cut(i, _lineEnd(i));
      } else if (c == _slash && _at(i + 1) == _star) {
        int end = _blockEnd(i);
        i = end == _unsure ? _cut(i, n) : _cut(i, end);
      } else if (c == _dollar && !_word(_before(i))) {
        i = _dollar0(i);
      } else if (_digit(c) && !_word(_before(i)) ||
          c == _dot && _digit(_at(i + 1)) && !_word(_before(i))) {
        i = _replace(i, _numberEnd(i));
      } else {
        i++;
      }
    }
    StringBuffer? out = _out;
    if (out == null) return sql;
    if (!_done && _copied < n) out.write(sql.substring(_copied));
    return out.toString();
  }

  /// the code unit at [i], or -1 outside the text
  int _at(int i) => i >= 0 && i < n ? sql.codeUnitAt(i) : -1;

  /// The code unit before [i] when it is still text; -1 when it was
  /// replaced or taken out (eg. the end of `$tag$`), or at the start.
  int _before(int i) => i - 1 < _copied ? -1 : sql.codeUnitAt(i - 1);

  /// true for `E'`, `N'`, `X'`, `B'` (any case): a letter that is not
  /// copied or hidden yet and not the end of a name
  bool _prefixed(int i) {
    int p = _before(i) | 0x20;
    if (p != 0x65 && p != 0x6E && p != 0x78 && p != 0x62) return false;
    return !_word(_before(i - 1));
  }

  /// `"..."` by dialect
  int _doubleQuoted(int i) {
    int end = _quotedEnd(i, _dquote);
    if (end == _unsure) return _rest(i);
    switch (dialect) {
      case SqlDialect.postgres:
        return end;
      case SqlDialect.sqlite:
        return _plainName(i + 1, end - 1) ? end : _replace(i, end);
      case SqlDialect.mysql:
      case SqlDialect.other:
        return _replace(i, end);
    }
  }

  /// a `$` that does not follow a name
  int _dollar0(int i) {
    if (_digit(_at(i + 1))) return i + 1; // $1
    if (dialect != SqlDialect.postgres) return _rest(i);
    int end = _dollarQuotedEnd(i);
    return end == _unsure ? _rest(i) : _replace(i, end);
  }

  /// `?` for [start] to [end]
  int _replace(int start, int end) {
    StringBuffer out = _out ??= StringBuffer();
    out.write(sql.substring(_copied, start));
    out.write('?');
    _copied = end;
    return end;
  }

  int _replaceOrRest(int start, int end) =>
      end == _unsure ? _rest(start) : _replace(start, end);

  int _keepOrRest(int start, int end) => end == _unsure ? _rest(start) : end;

  /// one `?` for all the text from [start]
  int _rest(int start) {
    StringBuffer out = _out ??= StringBuffer();
    out.write(sql.substring(_copied, start));
    out.write('?');
    _copied = n;
    _done = true;
    return n;
  }

  /// nothing for [start] to [end]: a comment
  int _cut(int start, int end) {
    StringBuffer out = _out ??= StringBuffer();
    out.write(sql.substring(_copied, start));
    _copied = end;
    return end;
  }

  /// The end (after the closing quote) of a text or name that opens with
  /// [quote] at [i]; a doubled quote is a quote. [_unsure] when it does
  /// not end or has a backslash.
  int _quotedEnd(int i, int quote) {
    int j = i + 1;
    while (j < n) {
      int c = sql.codeUnitAt(j);
      if (c == _backslash) return _unsure;
      if (c == quote) {
        if (_at(j + 1) == quote) {
          j += 2;
          continue;
        }
        return j + 1;
      }
      j++;
    }
    return _unsure;
  }

  /// the end of a `[name]`; [_unsure] when it does not end or has a
  /// backslash
  int _bracketEnd(int i) {
    for (int j = i + 1; j < n; j++) {
      int c = sql.codeUnitAt(j);
      if (c == _close) return j + 1;
      if (c == _backslash) return _unsure;
    }
    return _unsure;
  }

  /// true when [start] to [end] is a plain name: a letter or `_`, then
  /// letters, digits, `_` and `$`
  bool _plainName(int start, int end) {
    if (end <= start) return false;
    int first = sql.codeUnitAt(start);
    if (_digit(first) || first == _dollar || !_tagChar(first)) return false;
    for (int j = start + 1; j < end; j++) {
      int c = sql.codeUnitAt(j);
      if (!_tagChar(c) && c != _dollar) return false;
    }
    return true;
  }

  /// the end of a `--` (or `#`) comment: its new line stays
  int _lineEnd(int i) {
    int j = sql.indexOf('\n', i);
    return j < 0 ? n : j;
  }

  /// the end of a `/* */` comment, nested ones too; [_unsure] when it
  /// does not end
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
    return _unsure;
  }

  /// the end of `$tag$...$tag$` at [i]; [_unsure] when [i] does not open
  /// one or it does not end
  int _dollarQuotedEnd(int i) {
    int j = i + 1;
    while (j < n && _tagChar(sql.codeUnitAt(j))) {
      j++;
    }
    if (j >= n || sql.codeUnitAt(j) != _dollar) return _unsure;
    String tag = sql.substring(i, j + 1);
    int close = sql.indexOf(tag, j + 1);
    return close < 0 ? _unsure : close + tag.length;
  }

  /// the end of a number at [i]: digits, letters (hex, an exponent), a
  /// point, and a sign right after an exponent
  int _numberEnd(int i) {
    int j = i;
    while (j < n) {
      int c = sql.codeUnitAt(j);
      // not `$`: a dollar quote may follow a number
      if (_tagChar(c) || c == _dot) {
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

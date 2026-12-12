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

  /// [sql] with each literal (a text in `'...'`, a number) as `?`.
  /// Placeholders (`?`, `$1`, `@name`, `:name`) and identifiers stay.
  static String sanitize(String sql) {
    StringBuffer? out;
    int i = 0;
    int copied = 0;
    int n = sql.length;
    while (i < n) {
      int c = sql.codeUnitAt(i);
      if (c == 0x27) {
        // 'text', with '' inside
        int end = i + 1;
        while (end < n) {
          if (sql.codeUnitAt(end) == 0x27) {
            if (end + 1 < n && sql.codeUnitAt(end + 1) == 0x27) {
              end += 2;
              continue;
            }
            break;
          }
          end++;
        }
        out ??= StringBuffer();
        out.write(sql.substring(copied, i));
        out.write('?');
        i = end + 1;
        copied = i;
        continue;
      }
      if (_isDigit(c) && (i == 0 || !_isWord(sql.codeUnitAt(i - 1)))) {
        int end = i + 1;
        while (end < n &&
            (_isDigit(sql.codeUnitAt(end)) || sql.codeUnitAt(end) == 0x2E)) {
          end++;
        }
        if (end < n && _isWord(sql.codeUnitAt(end))) {
          // part of a name, eg. `1abc`
          i = end;
          continue;
        }
        out ??= StringBuffer();
        out.write(sql.substring(copied, i));
        out.write('?');
        i = end;
        copied = i;
        continue;
      }
      i++;
    }
    if (out == null) return sql;
    out.write(sql.substring(copied < n ? copied : n));
    return out.toString();
  }

  static bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

  /// a letter, a digit, `_`, `$`, `@` or `:`: a number after it is a
  /// part of a name or a placeholder
  static bool _isWord(int c) =>
      _isDigit(c) ||
      (c >= 0x41 && c <= 0x5A) ||
      (c >= 0x61 && c <= 0x7A) ||
      c == 0x5F ||
      c == 0x24 ||
      c == 0x40 ||
      c == 0x3A;
}

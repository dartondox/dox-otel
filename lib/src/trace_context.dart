/// The trace that the running code is in: its trace ID, the ID of the
/// current span and the sample decision.
///
/// [parse] reads a W3C `traceparent` header; then [spanId] is the span
/// of the caller, the parent of the next span. [traceparent] writes the
/// header for an outgoing call.
class TraceContext {
  const TraceContext(this.traceId, this.spanId, {required this.sampled});

  /// 32 lower case hex characters, not all zeros
  final String traceId;

  /// 16 lower case hex characters, not all zeros
  final String spanId;

  final bool sampled;

  /// the length of a version 00 header, and the shortest header of a
  /// later version
  static const int headerLength = 55;

  /// The context of a `traceparent` header (W3C Trace Context, level 1),
  /// or null when [header] is null or not valid: then the trace starts
  /// again. It never throws.
  ///
  /// Hex must be lower case. Version `ff` is not valid. A version after
  /// `00` is read like `00` and may have more fields after the flags,
  /// behind a `-`; version `00` has no more. Of the flags, only the
  /// sampled bit is used.
  static TraceContext? parse(String? header) {
    if (header == null) return null;
    // a field value has no white space at its ends (RFC 9110)
    String h = header.trim();
    int length = h.length;
    if (length < headerLength) return null;
    if (!_hex(h, 0, 2) || (h.codeUnitAt(0) == _f && h.codeUnitAt(1) == _f)) {
      return null;
    }
    bool version00 = h.codeUnitAt(0) == _zero && h.codeUnitAt(1) == _zero;
    if (version00 ? length != headerLength : _dashAt(h, 55) == false) {
      return null;
    }
    if (_dashAt(h, 2) != true || _dashAt(h, 35) != true) return null;
    if (_dashAt(h, 52) != true) return null;
    if (!_hex(h, 3, 35) || _zeros(h, 3, 35)) return null;
    if (!_hex(h, 36, 52) || _zeros(h, 36, 52)) return null;
    if (!_hex(h, 53, 55)) return null;
    bool sampled = _value(h.codeUnitAt(54)) & 1 == 1;
    return TraceContext(
      h.substring(3, 35),
      h.substring(36, 52),
      sampled: sampled,
    );
  }

  /// the `traceparent` header of this context, version 00
  String get traceparent => '00-$traceId-$spanId-${sampled ? '01' : '00'}';

  @override
  bool operator ==(Object other) =>
      other is TraceContext &&
      other.traceId == traceId &&
      other.spanId == spanId &&
      other.sampled == sampled;

  @override
  int get hashCode => Object.hash(traceId, spanId, sampled);

  @override
  String toString() => traceparent;

  static const int _zero = 48;
  static const int _nine = 57;
  static const int _a = 97;
  static const int _f = 102;
  static const int _dash = 45;

  /// true for a dash at [i], false for another character, null past the
  /// end
  static bool? _dashAt(String h, int i) =>
      i < h.length ? h.codeUnitAt(i) == _dash : null;

  /// true when [h] from [start] to [end] is lower case hex
  static bool _hex(String h, int start, int end) {
    for (int i = start; i < end; i++) {
      int c = h.codeUnitAt(i);
      if ((c < _zero || c > _nine) && (c < _a || c > _f)) return false;
    }
    return true;
  }

  static bool _zeros(String h, int start, int end) {
    for (int i = start; i < end; i++) {
      if (h.codeUnitAt(i) != _zero) return false;
    }
    return true;
  }

  /// the value of one lower case hex character
  static int _value(int c) => c <= _nine ? c - _zero : c - _a + 10;
}

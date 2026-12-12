import 'dart:collection';

import 'span.dart';

/// The finished spans of one isolate that wait for the export.
///
/// It holds at most [maxSpans] spans and about [maxBytes] bytes. When a
/// new span makes it go over, the oldest spans go and [dropped] counts
/// them. The bytes are an estimate made once per span when it is added:
/// the lengths of its texts plus a fixed part for each field. Text is
/// counted in UTF-16 units, so text that is not ASCII counts low.
class SpanBuffer {
  SpanBuffer({this.maxSpans = 2048, this.maxBytes = 4 * 1024 * 1024}) {
    if (maxSpans < 1 || maxBytes < 1) {
      throw ArgumentError('maxSpans and maxBytes must be 1 or more');
    }
  }

  final int maxSpans;

  final int maxBytes;

  final ListQueue<Span> _spans = ListQueue<Span>();

  /// the estimate of each span of [_spans], in the same order
  final ListQueue<int> _sizes = ListQueue<int>();

  int _bytes = 0;

  /// the spans that were dropped because the buffer was full
  int dropped = 0;

  int get length => _spans.length;

  bool get isEmpty => _spans.isEmpty;

  /// the estimated bytes of the spans in the buffer
  int get bytes => _bytes;

  void add(Span span) {
    int size = estimate(span);
    if (size > maxBytes) {
      dropped++;
      return;
    }
    _spans.addLast(span);
    _sizes.addLast(size);
    _bytes += size;
    _trim();
  }

  /// takes the oldest spans, at most [max]
  List<Span> take(int max) {
    int count = max < _spans.length ? max : _spans.length;
    List<Span> out = <Span>[];
    for (int i = 0; i < count; i++) {
      out.add(_spans.removeFirst());
      _bytes -= _sizes.removeFirst();
    }
    return out;
  }

  /// Puts [spans] of [take] back in front, for a new try. They are the
  /// oldest, so they go first when the buffer is over its limits.
  void putBack(List<Span> spans) {
    for (int i = spans.length - 1; i >= 0; i--) {
      int size = estimate(spans[i]);
      _spans.addFirst(spans[i]);
      _sizes.addFirst(size);
      _bytes += size;
    }
    _trim();
  }

  void _trim() {
    while (_spans.length > maxSpans || _bytes > maxBytes) {
      _spans.removeFirst();
      _bytes -= _sizes.removeFirst();
      dropped++;
    }
  }

  /// about how many bytes [span] needs in memory and in the JSON body
  static int estimate(Span span) {
    int size = 220 + span.name.length;
    size += _attributes(span.attributes);
    List<SpanEvent>? events = span.events;
    if (events != null) {
      for (SpanEvent e in events) {
        size += 80 + e.name.length + _attributes(e.attributes);
      }
    }
    String? message = span.statusMessage;
    if (message != null) size += message.length;
    return size;
  }

  static int _attributes(List<Attribute> attributes) {
    int size = 0;
    for (Attribute a in attributes) {
      size += 48 + a.key.length;
      if (a is StringAttribute) size += a.value.length;
    }
    return size;
  }
}

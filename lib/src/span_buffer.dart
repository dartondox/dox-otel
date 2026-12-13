import 'dart:collection';
import 'dart:typed_data';

import 'otlp_body.dart';
import 'span.dart';

/// The encoded spans of one isolate that wait for the export.
///
/// A span is encoded when it ends (`OtlpBody.writeRecord`), and only its
/// bytes wait here, in a few reused 64 KB chunks: no span object lives
/// on until the export, so the spans die young and the buffer makes no
/// garbage of its own.
///
/// It holds at most [maxSpans] spans and [maxBytes] bytes (the real
/// encoded bytes). When it is full, the NEW span is dropped and [dropped]
/// counts it, as the OpenTelemetry batch span processor does: call
/// [dropWhenFull] before the encode, so a dropped span costs no encode. A
/// batch that failed and waits for a new try ([putBack]) is kept; it can
/// put the buffer over its limits by one batch until it goes.
class SpanBuffer implements SpanRecords {
  SpanBuffer({this.maxSpans = 2048, this.maxBytes = 4 * 1024 * 1024}) {
    if (maxSpans < 1 || maxBytes < 1) {
      throw ArgumentError('maxSpans and maxBytes must be 1 or more');
    }
    _chunkOf = List<_Chunk?>.filled(maxSpans, null);
    _offsetOf = Int32List(maxSpans);
    _lengthOf = Int32List(maxSpans);
  }

  final int maxSpans;

  final int maxBytes;

  static const int _chunkSize = 64 * 1024;

  /// the chunks in use, oldest first; the last one takes new records
  final ListQueue<_Chunk> _chunks = ListQueue<_Chunk>();

  /// chunks that are free to use again (at most 2 are kept)
  final List<_Chunk> _free = <_Chunk>[];

  /// the records, a ring: chunk, offset and length of each
  late final List<_Chunk?> _chunkOf;
  late final Int32List _offsetOf;
  late final Int32List _lengthOf;
  int _head = 0;
  int _count = 0;
  int _bytes = 0;

  /// a request that failed and waits for a new try, and its spans
  Uint8List? _held;
  int _heldCount = 0;

  /// the spans that were dropped because the buffer was full
  int dropped = 0;

  /// a span did not fit by its bytes since the last [takeRequest]
  bool _noRoom = false;

  /// True when the buffer is full: by spans, by bytes, or since a span
  /// did not fit by its bytes. The export sends then, as for a full
  /// batch.
  bool get isFull => length >= maxSpans || bytes >= maxBytes || _noRoom;

  /// the spans of the last [takeRequest]
  int lastCount = 0;

  /// the spans that wait, also those of a request that waits for a new
  /// try
  int get length => _count + _heldCount;

  bool get isEmpty => length == 0;

  /// the bytes of the spans that wait
  int get bytes => _bytes + (_held?.length ?? 0);

  /// True when the buffer is full: then the new span is dropped and
  /// counted. Call it before the encode. The bytes check is "already at
  /// the limit"; a span that fits by this check but not by its encoded
  /// size is dropped by [add].
  bool dropWhenFull() {
    if (length < maxSpans && bytes < maxBytes) return false;
    dropped++;
    return true;
  }

  /// Copies the encoded span [record] (its first [length] bytes, all by
  /// default) in. False when it does not fit: then it is dropped and
  /// counted.
  bool add(Uint8List record, [int? length]) {
    int size = length ?? record.length;
    if (this.length >= maxSpans || bytes + size > maxBytes) {
      dropped++;
      // a span bigger than the whole buffer says nothing about the room
      if (size <= maxBytes) _noRoom = true;
      return false;
    }
    _Chunk chunk = _chunkFor(size);
    int at = chunk.used;
    chunk.bytes.setRange(at, at + size, record);
    chunk.used += size;
    chunk.live++;
    int slot = (_head + _count) % maxSpans;
    _chunkOf[slot] = chunk;
    _offsetOf[slot] = at;
    _lengthOf[slot] = size;
    _count++;
    _bytes += size;
    return true;
  }

  _Chunk _chunkFor(int size) {
    if (_chunks.isNotEmpty) {
      _Chunk last = _chunks.last;
      if (last.bytes.length - last.used >= size) return last;
    }
    _Chunk chunk;
    if (size <= _chunkSize && _free.isNotEmpty) {
      chunk = _free.removeLast();
    } else {
      chunk = _Chunk(Uint8List(size > _chunkSize ? size : _chunkSize));
    }
    chunk.used = 0;
    chunk.live = 0;
    _chunks.addLast(chunk);
    return chunk;
  }

  void _removeOldest() {
    int slot = _head;
    _bytes -= _lengthOf[slot];
    _head = (_head + 1) % maxSpans;
    _count--;
    _chunkOf[slot]!.live--;
    _chunkOf[slot] = null;
    // a chunk with no live record, that takes no new ones, is free
    while (_chunks.isNotEmpty &&
        _chunks.first.live == 0 &&
        (_chunks.length > 1 || _count == 0)) {
      _Chunk done = _chunks.removeFirst();
      if (done.bytes.length == _chunkSize && _free.length < 2) {
        _free.add(done);
      }
    }
  }

  /// The body of one export request with the oldest spans, at most
  /// [max] (a request that waits for a new try first, as it is); null
  /// when there is none. [lastCount] says how many spans it has. The
  /// spans leave the buffer.
  Uint8List? takeRequest(int max, OtlpBody body) {
    _noRoom = false;
    Uint8List? held = _held;
    if (held != null) {
      lastCount = _heldCount;
      _held = null;
      _heldCount = 0;
      return held;
    }
    int count = max < _count ? max : _count;
    if (count == 0) return null;
    Uint8List request = body.join(this, count);
    for (int i = 0; i < count; i++) {
      _removeOldest();
    }
    lastCount = count;
    return request;
  }

  /// Puts the [request] of [count] spans back, as the oldest, for a new
  /// try. It is kept also when the buffer is full; new spans are dropped
  /// until it goes.
  void putBack(Uint8List request, int count) {
    _held = request;
    _heldCount = count;
  }

  /// drops all that waits; gives how many spans that was
  int discard() {
    _noRoom = false;
    int left = length;
    _held = null;
    _heldCount = 0;
    while (_count > 0) {
      _removeOldest();
    }
    return left;
  }

  @override
  int recordLength(int index) => _lengthOf[(_head + index) % maxSpans];

  @override
  int copyRecord(int index, Uint8List out, int at) {
    int slot = (_head + index) % maxSpans;
    int size = _lengthOf[slot];
    out.setRange(at, at + size, _chunkOf[slot]!.bytes, _offsetOf[slot]);
    return at + size;
  }

  /// About how many bytes [span] needs in memory, for the spans of a
  /// task run that wait as objects until the run ends.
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

class _Chunk {
  _Chunk(this.bytes);

  final Uint8List bytes;
  int used = 0;
  int live = 0;
}

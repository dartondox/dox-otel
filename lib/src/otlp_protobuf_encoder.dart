import 'dart:convert';
import 'dart:typed_data';

import 'otlp_body.dart';
import 'span.dart';
import 'version.dart';

/// Writes spans as the binary protobuf body of an OTLP/HTTP export
/// request (`ExportTraceServiceRequest`, `application/x-protobuf`), with
/// no protobuf library.
///
/// The field numbers are those of opentelemetry-proto v1.12.0
/// (`collector/trace/v1/trace_service.proto`, `trace/v1/trace.proto`,
/// `common/v1/common.proto`, `resource/v1/resource.proto`). Fields are
/// written in the order of their numbers, as `protoc` does, and a field
/// with its default value is left out (proto3); a member of a oneof (an
/// attribute value) is always written.
///
/// Nested lengths: the length of a message is known only after it is
/// written. Each message gets a room for its length before it (1 byte for
/// a small one, more for a span or the batch); when the length needs
/// more bytes than the room, the written bytes move once. So no field
/// makes an object, each span is written once, and the lengths are the
/// shortest varints. One encoder keeps its buffer: use one per isolate.
class OtlpProtobufEncoder implements OtlpBody {
  OtlpProtobufEncoder({
    required String serviceName,
    List<Attribute> resource = const <Attribute>[],
  }) : _resource = <Attribute>[
         Attribute.string('service.name', serviceName),
         const Attribute.string('telemetry.sdk.name', scopeName),
         const Attribute.string('telemetry.sdk.language', 'dart'),
         const Attribute.string('telemetry.sdk.version', otelVersion),
         ...resource,
       ];

  static const String scopeName = 'dox_otel';

  final List<Attribute> _resource;

  @override
  String get contentType => 'application/x-protobuf';

  Uint8List _b = Uint8List(64 * 1024);
  late ByteData _data = ByteData.sublistView(_b);
  int _n = 0;

  /// a buffer over this size is not kept after a call
  static const int _keepSize = 1 << 22;

  @override
  Uint8List encode(List<Span> spans) {
    _n = 0;
    try {
      // ExportTraceServiceRequest.resource_spans = 1
      int rs = _open(1, 4);
      // ResourceSpans.resource = 1 { Resource.attributes = 1 }
      int res = _open(1, 2);
      for (Attribute a in _resource) {
        _keyValue(1, a);
      }
      _close(res, 2);
      // ResourceSpans.scope_spans = 2
      int ss = _open(2, 4);
      // ScopeSpans.scope = 1 { name = 1, version = 2 }
      int scope = _open(1, 1);
      _string(1, scopeName);
      _string(2, otelVersion);
      _close(scope, 1);
      for (Span span in spans) {
        _span(span);
      }
      _close(ss, 4);
      _close(rs, 4);
      return Uint8List.fromList(Uint8List.sublistView(_b, 0, _n));
    } finally {
      if (_b.length > _keepSize) {
        _b = Uint8List(64 * 1024);
        _data = ByteData.sublistView(_b);
      }
    }
  }

  /// `ResourceSpans.resource = 1` and `ScopeSpans.scope = 1`, made once
  late final Uint8List _resourceField = _fixed(_writeResource);
  late final Uint8List _scopeField = _fixed(_writeScope);

  Uint8List _fixed(void Function() write) {
    _n = 0;
    write();
    return Uint8List.fromList(Uint8List.sublistView(_b, 0, _n));
  }

  void _writeResource() {
    int res = _open(1, 2);
    for (Attribute a in _resource) {
      _keyValue(1, a);
    }
    _close(res, 2);
  }

  void _writeScope() {
    int scope = _open(1, 1);
    _string(1, scopeName);
    _string(2, otelVersion);
    _close(scope, 1);
  }

  /// `ScopeSpans.spans = 2` of [span] alone, in the buffer of this
  /// encoder ([record]), with no new object. A buffer that grew for a
  /// huge span is let go here, once the caller copied that record out.
  @override
  int writeRecord(Span span) {
    _n = 0;
    if (_b.length > _keepSize) {
      _b = Uint8List(64 * 1024);
      _data = ByteData.sublistView(_b);
    }
    _span(span);
    return _n;
  }

  @override
  Uint8List get record => _b;

  /// the request around the first [count] records: the lengths of the
  /// outer messages come from the record lengths, then each record is
  /// copied once
  @override
  Uint8List join(SpanRecords records, int count) {
    Uint8List resource = _resourceField;
    Uint8List scope = _scopeField;
    int spans = 0;
    for (int i = 0; i < count; i++) {
      spans += records.recordLength(i);
    }
    int scopeSpans = scope.length + spans;
    int resourceSpans =
        resource.length + 1 + _varintSize(scopeSpans) + scopeSpans;
    int total = 1 + _varintSize(resourceSpans) + resourceSpans;
    Uint8List out = Uint8List(total);
    int at = 0;
    out[at++] = 0x0A; // ExportTraceServiceRequest.resource_spans = 1
    at = _putVarint(out, at, resourceSpans);
    out.setRange(at, at + resource.length, resource);
    at += resource.length;
    out[at++] = 0x12; // ResourceSpans.scope_spans = 2
    at = _putVarint(out, at, scopeSpans);
    out.setRange(at, at + scope.length, scope);
    at += scope.length;
    for (int i = 0; i < count; i++) {
      at = records.copyRecord(i, out, at);
    }
    return out;
  }

  static int _putVarint(Uint8List out, int at, int value) {
    while (value >= 0x80) {
      out[at++] = (value & 0x7F) | 0x80;
      value >>= 7;
    }
    out[at++] = value;
    return at;
  }

  /// ScopeSpans.spans = 2
  void _span(Span s) {
    int at = _open(2, 2);
    _hexBytes(1, s.traceId); // trace_id
    _hexBytes(2, s.spanId); // span_id
    String? parent = s.parentSpanId;
    if (parent != null) _hexBytes(4, parent); // parent_span_id
    _string(5, s.name); // name
    _enum(6, s.kind.code); // kind
    _fixed64(7, s.startMicros * 1000); // start_time_unix_nano
    _fixed64(8, s.endMicros * 1000); // end_time_unix_nano
    for (Attribute a in s.attributes) {
      _keyValue(9, a); // attributes
    }
    List<SpanEvent>? events = s.events;
    if (events != null) {
      for (SpanEvent e in events) {
        int ev = _open(11, 1); // events
        _fixed64(1, e.timeMicros * 1000); // time_unix_nano
        _string(2, e.name); // name
        for (Attribute a in e.attributes) {
          _keyValue(3, a); // attributes
        }
        _close(ev, 1);
      }
    }
    if (s.status != SpanStatus.unset) {
      int st = _open(15, 1); // status
      String? message = s.statusMessage;
      if (message != null && s.status == SpanStatus.error) {
        _string(2, message); // message
      }
      _enum(3, s.status.code); // code
      _close(st, 1);
    }
    _close(at, 2);
  }

  /// a KeyValue in [field]: key = 1, value = 2 (AnyValue, one member of
  /// the oneof, always written)
  void _keyValue(int field, Attribute a) {
    int kv = _open(field, 1);
    _key(a.key);
    int any = _open(2, 1);
    switch (a) {
      case StringAttribute(:String value):
        _stringAlways(1, value); // string_value
      case BoolAttribute(:bool value):
        _tag(2, 0); // bool_value
        _varint(value ? 1 : 0);
      case IntAttribute(:int value):
        _tag(3, 0); // int_value: int64, two's complement varint
        _varint(value);
      case DoubleAttribute(:double value):
        _tag(4, 1); // double_value: 8 bytes, little endian
        _room(8);
        if (value.isNaN) {
          // the bits of NaN depend on the CPU (x64 sets the sign bit):
          // always the quiet NaN 0x7FF8000000000000, as protoc writes it
          _data.setUint64(_n, 0x7FF8000000000000, Endian.little);
        } else {
          _data.setFloat64(_n, value, Endian.little);
        }
        _n += 8;
    }
    _close(any, 1);
    _close(kv, 1);
  }

  /// the bytes of `key = 1` of each attribute key seen last: an app
  /// writes the same few keys again and again
  final Map<String, Uint8List> _keys = <String, Uint8List>{};

  static const int _maxKeys = 512;

  /// `KeyValue.key = 1`, from [_keys] when it was written before
  void _key(String key) {
    if (key.isEmpty) return;
    Uint8List? bytes = _keys[key];
    if (bytes == null) {
      int start = _n;
      _string(1, key);
      bytes = Uint8List.fromList(Uint8List.sublistView(_b, start, _n));
      if (_keys.length >= _maxKeys) _keys.clear();
      _keys[key] = bytes;
      return;
    }
    _room(bytes.length);
    _b.setRange(_n, _n + bytes.length, bytes);
    _n += bytes.length;
  }

  // ---- wire ----

  void _room(int count) {
    if (_n + count <= _b.length) return;
    int size = _b.length * 2;
    while (size < _n + count) {
      size *= 2;
    }
    Uint8List bigger = Uint8List(size)..setRange(0, _n, _b);
    _b = bigger;
    _data = ByteData.sublistView(bigger);
  }

  /// every tag here is below 128: one byte
  void _tag(int field, int wire) {
    _room(1);
    _b[_n++] = field << 3 | wire;
  }

  /// an unsigned varint of the 64 bits of [value] (a negative int64 takes
  /// 10 bytes)
  void _varint(int value) {
    _room(10);
    while (value & ~0x7F != 0) {
      _b[_n++] = (value & 0x7F) | 0x80;
      value >>>= 7;
    }
    _b[_n++] = value;
  }

  void _enum(int field, int value) {
    if (value == 0) return;
    _tag(field, 0);
    _varint(value);
  }

  void _fixed64(int field, int value) {
    if (value == 0) return;
    _tag(field, 1);
    _room(8);
    _data.setUint64(_n, value, Endian.little);
    _n += 8;
  }

  /// a hex ID as raw bytes (16 or 8)
  void _hexBytes(int field, String hex) {
    int count = hex.length >> 1;
    _tag(field, 2);
    _varint(count);
    _room(count);
    for (int i = 0; i < count; i++) {
      _b[_n++] =
          _nibble(hex.codeUnitAt(i * 2)) << 4 |
          _nibble(hex.codeUnitAt(i * 2 + 1));
    }
  }

  static int _nibble(int c) => c <= 0x39 ? c - 0x30 : (c | 0x20) - 0x61 + 10;

  /// a string field, left out when it is empty (proto3)
  void _string(int field, String value) {
    if (value.isEmpty) return;
    _stringAlways(field, value);
  }

  /// a string field, also when empty (a oneof member)
  void _stringAlways(int field, String value) {
    // room for the length: up to 3 bytes of UTF-8 per UTF-16 unit
    int reserve = _varintSize(value.length * 3);
    int at = _open(field, reserve);
    _utf8(value);
    _close(at, reserve);
  }

  /// [value] as UTF-8; a lone surrogate is U+FFFD, as `utf8.encode` does
  void _utf8(String value) {
    int length = value.length;
    _room(length * 3);
    Uint8List b = _b;
    int n = _n;
    for (int i = 0; i < length; i++) {
      int c = value.codeUnitAt(i);
      if (c < 0x80) {
        b[n++] = c;
      } else if (c < 0x800) {
        b[n++] = 0xC0 | c >> 6;
        b[n++] = 0x80 | c & 0x3F;
      } else if (c >= 0xD800 && c <= 0xDBFF && i + 1 < length) {
        int d = value.codeUnitAt(i + 1);
        if (d >= 0xDC00 && d <= 0xDFFF) {
          int cp = 0x10000 + ((c - 0xD800) << 10) + (d - 0xDC00);
          b[n++] = 0xF0 | cp >> 18;
          b[n++] = 0x80 | (cp >> 12) & 0x3F;
          b[n++] = 0x80 | (cp >> 6) & 0x3F;
          b[n++] = 0x80 | cp & 0x3F;
          i++;
        } else {
          n = _replacement(b, n);
        }
      } else if (c >= 0xD800 && c <= 0xDFFF) {
        n = _replacement(b, n);
      } else {
        b[n++] = 0xE0 | c >> 12;
        b[n++] = 0x80 | (c >> 6) & 0x3F;
        b[n++] = 0x80 | c & 0x3F;
      }
    }
    _n = n;
  }

  static int _replacement(Uint8List b, int n) {
    b[n] = 0xEF;
    b[n + 1] = 0xBF;
    b[n + 2] = 0xBD;
    return n + 3;
  }

  static int _varintSize(int value) {
    int size = 1;
    while (value >= 0x80) {
      value >>= 7;
      size++;
    }
    return size;
  }

  /// starts a length-delimited [field] with [reserve] bytes of room for
  /// its length; gives where the content starts
  int _open(int field, int reserve) {
    _tag(field, 2);
    _room(reserve);
    _n += reserve;
    return _n;
  }

  /// writes the length of the content from [start], moving the content
  /// when the length needs more or fewer bytes than [reserve]
  void _close(int start, int reserve) {
    int length = _n - start;
    int size = _varintSize(length);
    if (size != reserve) {
      _room(size - reserve);
      _b.setRange(start + size - reserve, _n + size - reserve, _b, start);
      _n += size - reserve;
    }
    int at = start - reserve;
    int value = length;
    while (value >= 0x80) {
      _b[at++] = (value & 0x7F) | 0x80;
      value >>= 7;
    }
    _b[at] = value;
  }

  // ---- answers ----

  /// `ExportTraceServiceResponse.partial_success = 1 { rejected_spans =
  /// 1 }`
  @override
  int rejectedSpans(Uint8List body) {
    _ProtoReader? partial = _ProtoReader(body).message(1);
    return partial?.varint(1) ?? 0;
  }

  /// `google.rpc.Status.message = 2`
  @override
  String? errorMessage(Uint8List body) => _ProtoReader(body).string(2);
}

/// A small protobuf reader for the answers: it finds the first field of a
/// number, skips the others, and gives null for anything that is not
/// valid. It never throws and reads at most the given bytes.
class _ProtoReader {
  _ProtoReader(this._b);

  final Uint8List _b;

  /// the bytes of the first length-delimited [field] as a reader
  _ProtoReader? message(int field) {
    (int, int)? range = _find(field, 2);
    if (range == null) return null;
    return _ProtoReader(Uint8List.sublistView(_b, range.$1, range.$2));
  }

  int? varint(int field) {
    (int, int)? range = _find(field, 0);
    return range?.$2;
  }

  String? string(int field) {
    (int, int)? range = _find(field, 2);
    if (range == null) return null;
    try {
      return utf8.decode(
        Uint8List.sublistView(_b, range.$1, range.$2),
        allowMalformed: true,
      );
    } catch (_) {
      return null;
    }
  }

  /// For wire type 2: (start, end) of the content; for wire type 0:
  /// (end, value). Null when [field] is not there or the bytes are bad.
  (int, int)? _find(int field, int wire) {
    int i = 0;
    int n = _b.length;
    while (i < n) {
      (int, int)? tag = _readVarint(i);
      if (tag == null) return null;
      i = tag.$1;
      int number = tag.$2 >> 3;
      int type = tag.$2 & 7;
      switch (type) {
        case 0:
          (int, int)? v = _readVarint(i);
          if (v == null) return null;
          if (number == field && wire == 0) return v;
          i = v.$1;
        case 1:
          i += 8;
        case 2:
          (int, int)? len = _readVarint(i);
          if (len == null || len.$2 < 0 || len.$1 + len.$2 > n) return null;
          if (number == field && wire == 2) return (len.$1, len.$1 + len.$2);
          i = len.$1 + len.$2;
        case 5:
          i += 4;
        default:
          return null;
      }
      if (i > n) return null;
    }
    return null;
  }

  /// (next index, value) of the varint at [at], or null
  (int, int)? _readVarint(int at) {
    int value = 0;
    int shift = 0;
    int i = at;
    while (i < _b.length && shift < 64) {
      int byte = _b[i++];
      value |= (byte & 0x7F) << shift;
      if (byte & 0x80 == 0) return (i, value);
      shift += 7;
    }
    return null;
  }
}

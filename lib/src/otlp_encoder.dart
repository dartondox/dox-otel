import 'dart:convert';
import 'dart:typed_data';

import 'package:dox_core/dox_core.dart';
import 'package:dox_core/utils/json_bytes_encoder.dart';

import 'otlp_body.dart';
import 'span.dart';
import 'version.dart';

/// Writes spans as the JSON body of an OTLP/HTTP export request
/// (`ExportTraceServiceRequest`), straight to UTF-8 bytes: no `Map` and
/// no `String` of the body in between.
///
/// The JSON rules of OTLP: IDs as hex text, enums as numbers, 64-bit
/// numbers (times, `intValue`) as decimal text. A NaN or an infinite
/// double is the text `NaN`, `Infinity` or `-Infinity`, as in the
/// protobuf JSON mapping, so the body is always valid JSON. Empty
/// fields are left out.
///
/// One encoder keeps its buffer between calls: use one per isolate.
class OtlpEncoder implements OtlpBody {
  /// [resource] goes after `service.name` and the `telemetry.sdk.*`
  /// values.
  OtlpEncoder({
    required String serviceName,
    List<Attribute> resource = const <Attribute>[],
  }) : _head = _headOf(<Attribute>[
         Attribute.string('service.name', serviceName),
         const Attribute.string('telemetry.sdk.name', scopeName),
         const Attribute.string('telemetry.sdk.language', 'dart'),
         const Attribute.string('telemetry.sdk.version', otelVersion),
         ...resource,
       ]);

  /// the name of the instrumentation scope and of the SDK
  static const String scopeName = 'dox_otel';

  final JsonBytesEncoder _bytes = JsonBytesEncoder(_notJson);

  /// the fixed JSON before the first span, made once
  final JsonRun _head;

  @override
  String get contentType => 'application/json';

  /// [spans] as the JSON body of one export request
  @override
  Uint8List encode(List<Span> spans) => _bytes.convert(_Body(this, spans));

  static final Uint8List _none = Uint8List(0);

  Uint8List _record = _none;

  /// one span as JSON (a list of its own)
  @override
  int writeRecord(Span span) {
    _record = _bytes.convert(_SpanOnly(span));
    return _record.length;
  }

  @override
  Uint8List get record => _record;

  @override
  void releaseRecord() {
    _record = _none;
  }

  static final Uint8List _tailBytes = Uint8List.fromList(']}]}]}'.codeUnits);

  /// the head, the first [count] records with commas, the tail
  @override
  Uint8List join(SpanRecords records, int count) {
    Uint8List head = _head.bytes;
    int total = head.length + (count > 0 ? count - 1 : 0) + _tailBytes.length;
    for (int i = 0; i < count; i++) {
      total += records.recordLength(i);
    }
    Uint8List out = Uint8List(total);
    out.setRange(0, head.length, head);
    int at = head.length;
    for (int i = 0; i < count; i++) {
      if (i > 0) out[at++] = 0x2C;
      at = records.copyRecord(i, out, at);
    }
    out.setRange(at, at + _tailBytes.length, _tailBytes);
    return out;
  }

  /// `partialSuccess.rejectedSpans` of a JSON answer, or 0
  @override
  int rejectedSpans(Uint8List body) {
    Map<Object?, Object?>? map = _map(body);
    Object? partial = map?['partialSuccess'];
    if (partial is! Map) return 0;
    Object? rejected = partial['rejectedSpans'];
    if (rejected is int) return rejected;
    if (rejected is String) return int.tryParse(rejected) ?? 0;
    return 0;
  }

  /// the `message` of a JSON `Status` answer, or null
  @override
  String? errorMessage(Uint8List body) {
    Object? message = _map(body)?['message'];
    return message is String ? message : null;
  }

  static Map<Object?, Object?>? _map(Uint8List body) {
    try {
      Object? value = JSON.parse(body);
      return value is Map ? value : null;
    } catch (_) {
      return null;
    }
  }

  static Object? _notJson(dynamic value) =>
      throw JsonUnsupportedObjectError(value);

  static JsonRun _headOf(List<Attribute> resource) {
    _Head head = _Head(resource);
    Uint8List bytes = JsonBytesEncoder(_notJson).convert(head);
    return JsonRun(utf8.decode(bytes));
  }

  static final JsonRun _open = JsonRun('[');
  static final JsonRun _close = JsonRun(']');
  static final JsonRun _tail = JsonRun(']}]}]}');
  static final JsonRun _quote = JsonRun('"');
  static final JsonRun _nanosEnd = JsonRun('000"');

  void _writeBody(JsonWriter w, List<Span> spans) {
    w.run(_head);
    for (int i = 0; i < spans.length; i++) {
      if (i > 0) w.run(JsonRun.comma);
      _writeSpan(w, spans[i]);
    }
    w.run(_tail);
  }

  static void _writeSpan(JsonWriter w, Span s) {
    w.startObject();
    w.key('traceId');
    w.string(s.traceId);
    w.key('spanId');
    w.string(s.spanId);
    String? parent = s.parentSpanId;
    if (parent != null) {
      w.key('parentSpanId');
      w.string(parent);
    }
    w.key('name');
    w.string(s.name);
    w.key('kind');
    w.integer(s.kind.code);
    w.key('startTimeUnixNano');
    _writeNanos(w, s.startMicros);
    w.key('endTimeUnixNano');
    _writeNanos(w, s.endMicros);
    if (s.attributes.isNotEmpty) {
      w.key('attributes');
      _writeAttributes(w, s.attributes);
    }
    List<SpanEvent>? events = s.events;
    if (events != null && events.isNotEmpty) {
      w.key('events');
      w.run(_open);
      for (int i = 0; i < events.length; i++) {
        if (i > 0) w.run(JsonRun.comma);
        SpanEvent e = events[i];
        w.startObject();
        w.key('timeUnixNano');
        _writeNanos(w, e.timeMicros);
        w.key('name');
        w.string(e.name);
        if (e.attributes.isNotEmpty) {
          w.key('attributes');
          _writeAttributes(w, e.attributes);
        }
        w.endObject();
      }
      w.run(_close);
    }
    if (s.status != SpanStatus.unset) {
      w.key('status');
      w.startObject();
      w.key('code');
      w.integer(s.status.code);
      String? message = s.statusMessage;
      if (message != null && s.status == SpanStatus.error) {
        w.key('message');
        w.string(message);
      }
      w.endObject();
    }
    w.endObject();
  }

  /// microseconds as nanoseconds in decimal text, with no `String` made
  static void _writeNanos(JsonWriter w, int micros) {
    if (micros == 0) {
      w.string('0');
      return;
    }
    w.run(_quote);
    w.integer(micros);
    w.run(_nanosEnd);
  }

  static void _writeAttributes(JsonWriter w, List<Attribute> attributes) {
    w.run(_open);
    for (int i = 0; i < attributes.length; i++) {
      if (i > 0) w.run(JsonRun.comma);
      Attribute a = attributes[i];
      w.startObject();
      w.key('key');
      w.string(a.key);
      w.key('value');
      w.startObject();
      switch (a) {
        case StringAttribute(:String value):
          w.key('stringValue');
          w.string(value);
        case IntAttribute(:int value):
          w.key('intValue');
          // decimal text with no String made
          w.run(_quote);
          w.integer(value);
          w.run(_quote);
        case BoolAttribute(:bool value):
          w.key('boolValue');
          w.boolean(value);
        case DoubleAttribute(:double value):
          w.key('doubleValue');
          if (value.isFinite) {
            w.value(value);
          } else {
            w.string(
              value.isNaN
                  ? 'NaN'
                  : value > 0
                  ? 'Infinity'
                  : '-Infinity',
            );
          }
      }
      w.endObject();
      w.endObject();
    }
    w.run(_close);
  }
}

class _SpanOnly implements JsonWritable {
  _SpanOnly(this.span);

  final Span span;

  @override
  void writeJson(JsonWriter writer) => OtlpEncoder._writeSpan(writer, span);
}

class _Body implements JsonWritable {
  _Body(this.encoder, this.spans);

  final OtlpEncoder encoder;
  final List<Span> spans;

  @override
  void writeJson(JsonWriter writer) => encoder._writeBody(writer, spans);
}

/// `{"resourceSpans":[{"resource":{...},"scopeSpans":[{"scope":{...},"spans":[`
class _Head implements JsonWritable {
  _Head(this.resource);

  final List<Attribute> resource;

  @override
  void writeJson(JsonWriter w) {
    w.startObject();
    w.key('resourceSpans');
    w.run(OtlpEncoder._open);
    w.startObject();
    w.key('resource');
    w.startObject();
    w.key('attributes');
    OtlpEncoder._writeAttributes(w, resource);
    w.endObject();
    w.key('scopeSpans');
    w.run(OtlpEncoder._open);
    w.startObject();
    w.key('scope');
    w.startObject();
    w.key('name');
    w.string(OtlpEncoder.scopeName);
    w.key('version');
    w.string(otelVersion);
    w.endObject();
    w.key('spans');
    w.run(OtlpEncoder._open);
  }
}

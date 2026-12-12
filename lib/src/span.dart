/// The kind of a span. [code] is the number that OTLP uses.
enum SpanKind {
  internal(1),
  server(2),
  client(3),
  producer(4),
  consumer(5);

  const SpanKind(this.code);

  final int code;
}

/// The status of a span. [code] is the number that OTLP uses.
enum SpanStatus {
  unset(0),
  ok(1),
  error(2);

  const SpanStatus(this.code);

  final int code;
}

/// One attribute of a span or an event: a key and a typed value.
/// ```
/// Attribute.string('http.request.method', 'GET')
/// Attribute.int('http.response.status_code', 200)
/// ```
sealed class Attribute {
  const Attribute(this.key);

  const factory Attribute.string(String key, String value) = StringAttribute;
  const factory Attribute.int(String key, int value) = IntAttribute;
  const factory Attribute.bool(String key, bool value) = BoolAttribute;
  const factory Attribute.double(String key, double value) = DoubleAttribute;

  final String key;
}

final class StringAttribute extends Attribute {
  const StringAttribute(super.key, this.value);

  final String value;
}

final class IntAttribute extends Attribute {
  const IntAttribute(super.key, this.value);

  final int value;
}

final class BoolAttribute extends Attribute {
  const BoolAttribute(super.key, this.value);

  final bool value;
}

final class DoubleAttribute extends Attribute {
  const DoubleAttribute(super.key, this.value);

  final double value;
}

/// A thing that happened at one time in a span, eg. an `exception`.
class SpanEvent {
  const SpanEvent(
    this.name,
    this.timeMicros, [
    this.attributes = const <Attribute>[],
  ]);

  final String name;

  /// microseconds since the Unix epoch
  final int timeMicros;

  final List<Attribute> attributes;
}

/// One span of a trace.
///
/// Make a span only for a sampled trace: a span that is never sent must
/// cost nothing. The times are microseconds since the Unix epoch, the
/// resolution of the Dart clock; OTLP nanoseconds are these times with
/// `000` added.
class Span {
  Span({
    required this.traceId,
    required this.spanId,
    this.parentSpanId,
    required this.name,
    required this.kind,
    required this.startMicros,
    this.endMicros = 0,
    List<Attribute>? attributes,
  }) : attributes = attributes ?? <Attribute>[];

  /// 32 lower case hex characters
  final String traceId;

  /// 16 lower case hex characters
  final String spanId;

  /// 16 lower case hex characters, or null for a root span
  final String? parentSpanId;

  /// Can change while the span runs, eg. to the route pattern of a
  /// request when the router found it.
  String name;

  final SpanKind kind;

  final int startMicros;

  /// 0 while the span runs
  int endMicros;

  /// growable, so a running span can get more
  final List<Attribute> attributes;

  /// null until the first event: most spans have none
  List<SpanEvent>? events;

  SpanStatus status = SpanStatus.unset;

  /// only sent with [SpanStatus.error]
  String? statusMessage;

  void addEvent(SpanEvent event) => (events ??= <SpanEvent>[]).add(event);
}

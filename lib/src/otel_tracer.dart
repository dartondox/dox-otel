import 'held_scope.dart';
import 'id_generator.dart';
import 'key_mask.dart';
import 'otel_config.dart';
import 'otlp_exporter.dart';
import 'sampler.dart';
import 'span.dart';
import 'trace_scope.dart';
import 'url_mask.dart';

/// The tracing parts of one isolate: the IDs, the sampler, the exporter
/// and the shared rules. `OtelProvider` makes one in each isolate and
/// gives it to the middleware and the listeners.
class OtelTracer {
  OtelTracer({
    required this.config,
    required this.ids,
    required this.sampler,
    required this.exporter,
  }) : urlMask = UrlMask(config.hiddenQueryKeys),
       keyMask = KeyMask(config.hiddenKeyPrefixes),
       _ignored = <String>[for (String p in config.ignorePaths) _prefix(p)];

  final OtelConfig config;
  final IdGenerator ids;
  final Sampler sampler;
  final OtlpExporter exporter;
  final UrlMask urlMask;
  final KeyMask keyMask;

  /// the ignored paths: a leading `/`, no trailing `/`, no `//`
  final List<String> _ignored;

  static final RegExp _slashes = RegExp('/{2,}');

  /// now, in microseconds since the Unix epoch
  int now() => DateTime.now().microsecondsSinceEpoch;

  /// true when [path] is an ignored path or under one
  bool ignores(String path) {
    if (_ignored.isEmpty) return false;
    // like the router: `//` is one `/`
    String p = path.contains('//') ? path.replaceAll(_slashes, '/') : path;
    for (String prefix in _ignored) {
      if (p == prefix || p.startsWith('$prefix/')) return true;
    }
    return false;
  }

  static String _prefix(String path) {
    String p = (path.startsWith('/') ? path : '/$path').replaceAll(
      _slashes,
      '/',
    );
    return p.length > 1 && p.endsWith('/') ? p.substring(0, p.length - 1) : p;
  }

  /// Adds an `exception` event to the live span of the current trace and
  /// sets its status to ERROR, after the OpenTelemetry exception
  /// conventions: `exception.type` and `error.type` always, the cut stack
  /// trace, and `exception.message` only with `captureExceptionMessage`
  /// (the text of an error can hold values). The error text is never the
  /// status message. Outside a sampled trace, or after the span ended, it
  /// does nothing. For `ExceptionHandler.listen`; it never throws.
  void recordException(Object error, StackTrace stackTrace) {
    Span? span = TraceScope.current?.span;
    if (span == null || span.endMicros != 0) return;
    addException(span, error, stackTrace);
  }

  /// [recordException] on [span]. It never throws.
  void addException(Span span, Object error, StackTrace stackTrace) {
    try {
      String type = error.runtimeType.toString();
      List<Attribute> a = <Attribute>[Attribute.string('exception.type', type)];
      if (config.captureExceptionMessage) {
        a.add(
          Attribute.string(
            'exception.message',
            cut(error.toString(), config.maxExceptionMessageLength),
          ),
        );
      }
      a.add(
        Attribute.string(
          'exception.stacktrace',
          cut(stackTrace.toString(), config.maxStackTraceLength),
        ),
      );
      span.addEvent(SpanEvent('exception', now(), a));
      span.status = SpanStatus.error;
      if (!hasAttribute(span, 'error.type')) {
        span.attributes.add(Attribute.string('error.type', type));
      }
    } catch (_) {
      // a toString() that throws: no event
    }
  }

  /// A new root span (a new trace) for a job or a task, or null when the
  /// sampler says no. It starts now.
  Span? startRoot(String name, SpanKind kind) {
    if (!sampler.sample(null)) return null;
    return Span(
      traceId: ids.traceId(),
      spanId: ids.spanId(),
      name: name,
      kind: kind,
      startMicros: now(),
    );
  }

  /// A finished child span of [parent] that ended now and took
  /// [elapsed]: the hooks tell after the work. Give it to [send].
  /// [spanId] is an ID that was made before, eg. for a header.
  Span child(
    Span parent,
    String name,
    SpanKind kind,
    Duration elapsed,
    List<Attribute> attributes, {
    String? spanId,
  }) {
    int end = now();
    return Span(
      traceId: parent.traceId,
      spanId: spanId ?? ids.spanId(),
      parentSpanId: parent.spanId,
      name: name,
      kind: kind,
      startMicros: end - elapsed.inMicroseconds,
      endMicros: end,
      attributes: attributes,
    );
  }

  /// Puts the finished child [span] in the buffer of the export; inside
  /// a scheduled task run it waits for the end of the run.
  void send(Span span) {
    TraceScope? scope = TraceScope.current;
    if (scope is HeldTraceScope) {
      scope.hold(span);
      return;
    }
    exporter.add(span);
  }

  /// [text] cut to at most [max] UTF-16 units, not inside a surrogate
  /// pair
  static String cut(String text, int max) {
    if (text.length <= max) return text;
    int end = max;
    if (end > 0) {
      int last = text.codeUnitAt(end - 1);
      if (last >= 0xD800 && last <= 0xDBFF) end--;
    }
    return text.substring(0, end);
  }

  /// Ends [span] now and puts it in the buffer of the export.
  void end(Span span) {
    span.endMicros = now();
    exporter.add(span);
  }

  static bool hasAttribute(Span span, String key) {
    for (Attribute a in span.attributes) {
      if (a.key == key) return true;
    }
    return false;
  }
}

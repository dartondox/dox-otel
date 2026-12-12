import 'id_generator.dart';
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
    required this.ids,
    required this.sampler,
    required this.exporter,
    required this.urlMask,
    List<String> ignorePaths = const <String>[],
  }) : _ignored = <String>[for (String p in ignorePaths) _prefix(p)];

  final IdGenerator ids;
  final Sampler sampler;
  final OtlpExporter exporter;
  final UrlMask urlMask;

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
  /// conventions. Outside a sampled trace, or after the span ended, it
  /// does nothing. For `ExceptionHandler.listen`; it never throws.
  void recordException(Object error, StackTrace stackTrace) {
    Span? span = TraceScope.current?.span;
    if (span == null || span.endMicros != 0) return;
    try {
      String type = error.runtimeType.toString();
      String message = error.toString();
      span.addEvent(
        SpanEvent('exception', now(), <Attribute>[
          Attribute.string('exception.type', type),
          Attribute.string('exception.message', message),
          Attribute.string('exception.stacktrace', stackTrace.toString()),
        ]),
      );
      span.status = SpanStatus.error;
      span.statusMessage = message;
      if (!hasAttribute(span, 'error.type')) {
        span.attributes.add(Attribute.string('error.type', type));
      }
    } catch (_) {
      // a toString() that throws: no event
    }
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

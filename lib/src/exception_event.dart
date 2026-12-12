import 'otel_tracer.dart';
import 'span.dart';

/// Adds an `exception` event to [span] and sets its status to ERROR,
/// after the OpenTelemetry exception conventions: `exception.type` and
/// `error.type` always, the cut stack trace, and `exception.message`
/// only with `captureExceptionMessage`. Not exported. It never throws.
void addExceptionEvent(
  OtelTracer tracer,
  Span span,
  Object error,
  StackTrace stackTrace,
) {
  try {
    String type = error.runtimeType.toString();
    List<Attribute> a = <Attribute>[Attribute.string('exception.type', type)];
    if (tracer.config.captureExceptionMessage) {
      a.add(
        Attribute.string(
          'exception.message',
          OtelTracer.cut(
            error.toString(),
            tracer.config.maxExceptionMessageLength,
          ),
        ),
      );
    }
    a.add(
      Attribute.string(
        'exception.stacktrace',
        OtelTracer.cut(
          stackTrace.toString(),
          tracer.config.maxStackTraceLength,
        ),
      ),
    );
    span.addEvent(SpanEvent('exception', tracer.now(), a));
    span.status = SpanStatus.error;
    if (!OtelTracer.hasAttribute(span, 'error.type')) {
      span.attributes.add(Attribute.string('error.type', type));
    }
  } catch (_) {
    // a toString() that throws: no event
  }
}

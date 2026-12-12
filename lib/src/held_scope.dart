import 'span.dart';
import 'span_buffer.dart';
import 'trace_scope.dart';

/// The scope of a scheduled task run: its child spans wait here until
/// the run ends, so a run that a filter or a lock skipped sends none of
/// them. At most [maxSpans] spans and about [maxBytes] bytes wait; more
/// are dropped. Only task runs use it: requests and jobs pay nothing.
class HeldTraceScope extends TraceScope {
  HeldTraceScope(super.span, {required this.maxSpans, required this.maxBytes})
    : super.sampled();

  final int maxSpans;
  final int maxBytes;

  final List<Span> held = <Span>[];
  int _bytes = 0;

  void hold(Span span) {
    int size = SpanBuffer.estimate(span);
    if (held.length >= maxSpans || _bytes + size > maxBytes) return;
    held.add(span);
    _bytes += size;
  }
}

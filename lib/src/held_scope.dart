import 'span.dart';
import 'span_buffer.dart';
import 'trace_scope.dart';

/// The scope of a scheduled task run: its child spans wait here until
/// the run ends, so a run that a filter or a lock skipped sends none of
/// them. At most [maxSpans] spans and about [maxBytes] bytes wait; more
/// are dropped and counted in [dropped]. Only task runs use it: requests
/// and jobs pay nothing.
///
/// Work of the run can end after it (a timeout, unawaited work). After
/// [release] its spans go to the export at once, or are dropped when
/// the run was skipped.
class HeldTraceScope extends TraceScope {
  HeldTraceScope(super.span, {required this.maxSpans, required this.maxBytes})
    : super.sampled();

  final int maxSpans;
  final int maxBytes;

  /// the spans dropped over the limits while the run went on
  int dropped = 0;

  List<Span> _held = <Span>[];
  int _bytes = 0;

  /// null while the run goes on; then true when its spans are sent,
  /// false when they are dropped
  bool? _kept;

  /// True when [span] is taken: held while the run goes on, or dropped
  /// after a skipped run. False after a run whose spans are sent: then
  /// the caller sends it.
  bool hold(Span span) {
    bool? kept = _kept;
    if (kept != null) return !kept;
    int size = SpanBuffer.estimate(span);
    if (_held.length >= maxSpans || _bytes + size > maxBytes) {
      dropped++;
      return true;
    }
    _held.add(span);
    _bytes += size;
    return true;
  }

  /// The run ended: gives the held spans to send ([keep]) or drops them,
  /// and decides what later spans do.
  List<Span> release({required bool keep}) {
    _kept = keep;
    List<Span> held = _held;
    _held = <Span>[];
    _bytes = 0;
    return keep ? held : const <Span>[];
  }
}

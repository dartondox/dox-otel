import 'id_generator.dart';
import 'trace_context.dart';

/// Decides if a trace is sampled: its spans are made and sent.
///
/// A [ratio] of 0 samples nothing, also under a sampled parent: it is
/// the switch for "on, but send nothing". With any other ratio, a trace
/// with a parent (a valid `traceparent` header) keeps the decision of
/// the parent, sampled or not, so a trace across services is complete
/// or absent, never cut in parts. A new trace is sampled with the
/// chance [ratio].
class Sampler {
  /// [ratio] from 0 (no trace) to 1 (every trace).
  Sampler(this.ratio, this._ids) {
    if (!(ratio >= 0 && ratio <= 1)) {
      throw ArgumentError.value(ratio, 'ratio', 'must be from 0 to 1');
    }
  }

  final double ratio;

  final IdGenerator _ids;

  /// the decision for a trace with [parent], or for a new trace when
  /// [parent] is null
  bool sample(TraceContext? parent) {
    if (ratio == 0) return false;
    if (parent != null) return parent.sampled;
    if (ratio == 1) return true;
    return _ids.nextDouble() < ratio;
  }
}

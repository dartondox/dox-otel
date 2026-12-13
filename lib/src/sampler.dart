import 'trace_context.dart';

/// Decides if a trace is sampled: its spans are made and sent.
///
/// A new trace is decided from its trace ID, as the OpenTelemetry
/// probability sampling does (`TraceIdRatioBased` and the
/// `ProbabilitySampler`): the randomness R is the last 56 bits of the
/// trace ID, the rejection threshold is T = (1 - [ratio]) * 2^56, and the
/// trace is sampled when R >= T. So any service with the same ratio
/// makes the same choice for the same trace ID.
///
/// A [ratio] of 0 samples nothing, also under a sampled parent: it is
/// the switch for "on, but send nothing". With any other ratio and
/// [parentBased] (the default), a trace with a parent (a valid
/// `traceparent` header) keeps the decision of the parent, sampled or
/// not, so a trace across services is complete or absent. Without
/// [parentBased] the trace ID of the parent decides, as for a new trace.
class Sampler {
  /// [ratio] from 0 (no trace) to 1 (every trace).
  Sampler(this.ratio, {this.parentBased = true})
    : threshold = _thresholdOf(ratio);

  final double ratio;

  final bool parentBased;

  /// T: a trace whose randomness is at least T is sampled
  final int threshold;

  static const int _range = 1 << 56;

  static int _thresholdOf(double ratio) {
    if (!(ratio >= 0 && ratio <= 1)) {
      throw ArgumentError.value(ratio, 'ratio', 'must be from 0 to 1');
    }
    int t = ((1 - ratio) * _range).round();
    return t > _range ? _range : t;
  }

  /// the decision for a new trace whose trace ID has the 56-bit
  /// [randomness] (`IdGenerator.traceRandomness`)
  bool sampleNew(int randomness) {
    if (ratio == 0) return false;
    if (ratio == 1) return true;
    return randomness >= threshold;
  }

  /// the decision for a trace with [parent]
  bool sampleParent(TraceContext parent) {
    if (ratio == 0) return false;
    if (parentBased) return parent.sampled;
    return sampleNew(randomnessOf(parent.traceId));
  }

  /// the last 56 bits (14 hex characters) of the hex [traceId]
  static int randomnessOf(String traceId) =>
      int.parse(traceId.substring(traceId.length - 14), radix: 16);
}

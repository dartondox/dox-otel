import 'dart:async';

import 'id_generator.dart';
import 'span.dart';
import 'trace_context.dart';

/// The trace of the running request (later also job or task), kept in a
/// `Zone`. [current] finds it from any code that runs inside, also after
/// an `await`, with no lookup table.
///
/// A sampled trace has its live root [span]: a listener adds child
/// spans under it and an `exception` event to it. A trace that is not
/// sampled has no span, only the [context] to pass on with flag `00`.
/// A sampled trace that started with a full buffer has no span either,
/// and passes on flag `01` ([TraceScope.unrecorded]).
class TraceScope {
  /// the scope of the sampled, running [span]
  TraceScope.sampled(Span this.span, {this.traceState})
    : _context = TraceContext(span.traceId, span.spanId, sampled: true),
      _parent = null,
      _ids = null,
      _high = 0,
      _low = 0,
      _sampled = true;

  /// The scope of a trace that is not sampled. A [parent] that is not
  /// sampled goes on unchanged. A sampled [parent] (with a ratio of 0)
  /// goes on with a new span ID, since W3C Trace Context changes the
  /// flag only with a new parent ID. With no parent, a new trace: the one
  /// whose trace ID was decided ([traceHigh], [traceLow] of
  /// `IdGenerator.nextTrace`). The text of the IDs is made only when
  /// [context] is read.
  TraceScope.unsampled(
    TraceContext? parent,
    IdGenerator this._ids, {
    this.traceState,
    int traceHigh = 0,
    int traceLow = 0,
  }) : span = null,
       _parent = parent,
       _high = traceHigh,
       _low = traceLow,
       _sampled = false;

  /// The scope of a sampled trace whose span is not recorded, because
  /// the buffer of the export was full when it started: no span, no child
  /// spans, but the [context] goes on with flag `01`, as it was decided:
  /// the trace of the sampled [parent], or the new trace ([traceHigh],
  /// [traceLow]), with a new span ID. As for [TraceScope.unsampled], the
  /// text of the IDs is made only when [context] is read.
  TraceScope.unrecorded(
    TraceContext? parent,
    IdGenerator this._ids, {
    this.traceState,
    int traceHigh = 0,
    int traceLow = 0,
  }) : span = null,
       _parent = parent,
       _high = traceHigh,
       _low = traceLow,
       _sampled = true;

  static final Object _key = Object();

  /// the scope of the code that runs now, or null outside a trace
  static TraceScope? get current => Zone.current[_key] as TraceScope?;

  /// the live root span; null when the trace is not sampled
  final Span? span;

  /// the `tracestate` header of the caller, to pass on with the trace
  final String? traceState;

  TraceContext? _context;
  final TraceContext? _parent;
  final IdGenerator? _ids;
  final int _high;
  final int _low;

  /// the flag of a [context] made from [_parent] or the new trace
  final bool _sampled;

  /// the trace ID, the current span ID and the sample flag
  TraceContext get context => _context ??= _made();

  TraceContext _made() {
    TraceContext? parent = _parent;
    if (parent != null && !_sampled && !parent.sampled) return parent;
    IdGenerator ids = _ids!;
    String traceId;
    if (parent != null) {
      traceId = parent.traceId;
    } else if ((_high | _low) != 0) {
      traceId = ids.traceIdOf(_high, _low);
    } else {
      traceId = ids.traceId();
    }
    return TraceContext(traceId, ids.spanId(), sampled: _sampled);
  }

  /// runs [body] in a zone that holds this scope
  R run<R>(R Function() body) =>
      runZoned(body, zoneValues: <Object, Object>{_key: this});
}

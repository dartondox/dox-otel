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
class TraceScope {
  /// the scope of the sampled, running [span]
  TraceScope.sampled(Span this.span, {this.traceState})
    : _context = TraceContext(span.traceId, span.spanId, sampled: true),
      _parent = null,
      _ids = null;

  /// The scope of a trace that is not sampled. A [parent] that is not
  /// sampled goes on unchanged. A sampled [parent] (with a ratio of 0)
  /// goes on with a new span ID, since W3C Trace Context changes the
  /// flag only with a new parent ID. With no parent, a new trace. The
  /// new IDs are made only when [context] is read.
  TraceScope.unsampled(
    TraceContext? parent,
    IdGenerator this._ids, {
    this.traceState,
  }) : span = null,
       _parent = parent;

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

  /// the trace ID, the current span ID and the sample flag
  TraceContext get context => _context ??= _unsampled();

  TraceContext _unsampled() {
    TraceContext? parent = _parent;
    if (parent != null && !parent.sampled) return parent;
    IdGenerator ids = _ids!;
    return TraceContext(
      parent?.traceId ?? ids.traceId(),
      ids.spanId(),
      sampled: false,
    );
  }

  /// runs [body] in a zone that holds this scope
  R run<R>(R Function() body) =>
      runZoned(body, zoneValues: <Object, Object>{_key: this});
}

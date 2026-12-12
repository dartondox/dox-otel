import 'package:dox_cache/dox_cache.dart';

import '../otel_tracer.dart';
import '../span.dart';
import '../trace_scope.dart';
import 'instrument.dart';

/// An INTERNAL span for each call of dox_cache: `cache hit`,
/// `cache missed`, `cache set`, `cache forget`, `cache flush`. There is
/// no OpenTelemetry convention for a cache, so the key is
/// `dox.cache.key`, with the secret part of session, rate limit and
/// login throttle keys hidden. The value is never sent. The hook gives
/// no time, so the span has none. Uses `CacheStore.listen`.
class CacheInstrument extends Instrument {
  CacheInstrument(this._tracer);

  final OtelTracer _tracer;

  @override
  void start() {
    CacheStore.removeListener(_onCache);
    CacheStore.listen(_onCache);
  }

  @override
  void stop() => CacheStore.removeListener(_onCache);

  void _onCache(CacheEvent e) {
    Span? parent = TraceScope.current?.span;
    if (parent == null) return;
    OtelTracer tracer = _tracer;
    tracer.send(
      tracer.child(
        parent,
        'cache ${e.action.name}',
        SpanKind.internal,
        Duration.zero,
        <Attribute>[
          Attribute.string('dox.cache.key', tracer.keyMask.mask(e.key)),
        ],
      ),
    );
  }
}

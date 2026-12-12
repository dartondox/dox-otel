import 'package:ioredis/ioredis.dart';

import '../otel_tracer.dart';
import '../span.dart';
import '../trace_scope.dart';
import 'instrument.dart';

/// A CLIENT span for each Redis command of ioredis, after the
/// OpenTelemetry Redis conventions: named after the command, with
/// `db.system.name` `redis` and `db.operation.name`. Only the command
/// name is sent: no key, no value. Uses
/// `RedisConnection.commandListener`, which gives the time.
///
/// The listener has one slot. The wrapper goes in once per isolate and
/// always calls the listener that was there before; it stays after
/// [stop] and then only calls that one. A new wrapper goes in only when
/// the slot was emptied.
class RedisInstrument extends Instrument {
  RedisInstrument(this._tracer);

  final OtelTracer _tracer;

  /// the started instrument of this isolate
  static RedisInstrument? _active;

  static bool _put = false;

  @override
  void start() {
    _active = this;
    if (_put && RedisConnection.commandListener != null) return;
    _put = true;
    RedisCommandListener? previous = RedisConnection.commandListener;
    RedisConnection.commandListener = (List<Object> command, Duration time) {
      previous?.call(command, time);
      _active?._onCommand(command, time);
    };
  }

  @override
  void stop() {
    if (identical(_active, this)) _active = null;
  }

  void _onCommand(List<Object> command, Duration elapsed) {
    Span? parent = TraceScope.current?.span;
    if (parent == null || command.isEmpty) return;
    OtelTracer tracer = _tracer;
    // as the app gave it, no change of case
    String name = '${command.first}';
    tracer.send(
      tracer.child(parent, name, SpanKind.client, elapsed, <Attribute>[
        const Attribute.string('db.system.name', 'redis'),
        Attribute.string('db.operation.name', name),
      ]),
    );
  }
}

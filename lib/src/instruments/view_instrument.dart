import 'package:dox_inertia/dox_inertia.dart'
    show Inertia, InertiaRenderListener;
import 'package:dox_view/dox_view.dart' show ViewEngine, ViewRenderListener;

import '../otel_tracer.dart';
import '../span.dart';
import '../trace_scope.dart';
import 'instrument.dart';

/// An INTERNAL span for each page render of dox_view (named after the
/// template) and of dox_inertia (named after the component). No
/// attributes: there is no OpenTelemetry convention for a render, and
/// the data is never sent. The hooks give no time, so the span has none.
/// Uses `ViewEngine.renderListener` and `Inertia.renderListener`; both
/// have one slot, kept as in `RedisInstrument`.
class ViewInstrument extends Instrument {
  ViewInstrument(this._tracer);

  final OtelTracer _tracer;

  static ViewInstrument? _active;

  static bool _viewPut = false;
  static bool _inertiaPut = false;

  @override
  void start() {
    _active = this;
    if (!_viewPut || ViewEngine.renderListener == null) {
      _viewPut = true;
      ViewRenderListener? previous = ViewEngine.renderListener;
      ViewEngine.renderListener = (String name, Map<String, Object?> data) {
        previous?.call(name, data);
        _active?._onRender(name);
      };
    }
    if (!_inertiaPut || Inertia.renderListener == null) {
      _inertiaPut = true;
      InertiaRenderListener? previous = Inertia.renderListener;
      Inertia.renderListener = (String component, List<String> props) {
        previous?.call(component, props);
        _active?._onRender(component);
      };
    }
  }

  @override
  void stop() {
    if (identical(_active, this)) _active = null;
  }

  void _onRender(String name) {
    Span? parent = TraceScope.current?.span;
    if (parent == null) return;
    OtelTracer tracer = _tracer;
    tracer.send(
      tracer.child(
        parent,
        name,
        SpanKind.internal,
        Duration.zero,
        const <Attribute>[],
      ),
    );
  }
}

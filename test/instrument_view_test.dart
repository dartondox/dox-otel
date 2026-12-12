import 'package:dox_inertia/dox_inertia.dart';
import 'package:dox_otel/src/instruments/view_instrument.dart';
import 'package:dox_view/dox_view.dart';
import 'package:test/test.dart';

import 'support/tracing.dart';

void main() {
  test('an INTERNAL span per view and Inertia render, no data', () async {
    List<String> old = <String>[];
    void oldView(String name, Map<String, Object?> data) => old.add(name);
    void oldInertia(String c, List<String> props) => old.add(c);
    ViewEngine.renderListener = oldView;
    Inertia.renderListener = oldInertia;
    Tracing t = await Tracing.start();
    ViewInstrument instrument = ViewInstrument(t.tracer)..start();
    addTearDown(instrument.stop);
    t.inTrace(() {
      ViewEngine.renderListener!('users/show', <String, Object?>{
        'secret': 'secret-value',
      });
      Inertia.renderListener!('Users/Index', <String>['users']);
    });
    ViewEngine.renderListener!('outside', <String, Object?>{});
    t.inUnsampled(() => Inertia.renderListener!('Unsampled', <String>[]));
    List<Map<String, Object?>> spans = await t.spans();
    expect(old, <String>['users/show', 'Users/Index', 'outside', 'Unsampled']);
    expect(spans.map((Map<String, Object?> s) => s['name']), <String>[
      'users/show',
      'Users/Index',
    ]);
    expect(spans.first['kind'], 1);
    expect(spans.first['parentSpanId'], t.root.spanId);
    expect(spans.first.containsKey('attributes'), isFalse);
    expect('$spans', isNot(contains('secret-value')));
  });
}

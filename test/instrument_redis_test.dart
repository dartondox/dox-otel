import 'package:dox_otel/src/instruments/redis_instrument.dart';
import 'package:ioredis/ioredis.dart';
import 'package:test/test.dart';

import 'support/tracing.dart';

void main() {
  test('a CLIENT span per command, name only; the old listener runs', () async {
    List<String> before = <String>[];
    void old(List<Object> command, Duration time) =>
        before.add('${command.first}');
    RedisConnection.commandListener = old;
    Tracing t = await Tracing.start();
    RedisInstrument instrument = RedisInstrument(t.tracer)..start();
    // a second start does not wrap again
    instrument.start();
    RedisCommandListener listener = RedisConnection.commandListener!;
    t.inTrace(
      () => listener(<Object>[
        'set',
        'session:abc',
        'secret-value',
      ], const Duration(milliseconds: 3)),
    );
    listener(<Object>['GET', 'k'], Duration.zero);
    t.inUnsampled(() => listener(<Object>['GET', 'k'], Duration.zero));
    instrument.stop();
    t.inTrace(() => listener(<Object>['DEL', 'k'], Duration.zero));
    List<Map<String, Object?>> spans = await t.spans();
    expect(before, <String>['set', 'GET', 'GET', 'DEL']);
    Map<String, Object?> s = spans.single;
    expect(s['name'], 'set');
    expect(s['kind'], 3);
    expect(s['parentSpanId'], t.root.spanId);
    expect(attributesOf(s), <String, Object?>{
      'db.system.name': 'redis',
      'db.operation.name': 'set',
    });
    int start = int.parse(s['startTimeUnixNano'] as String);
    int end = int.parse(s['endTimeUnixNano'] as String);
    expect(end - start, 3000000);
    expect('$spans', isNot(contains('secret-value')));
    expect('$spans', isNot(contains('session')));
  });
}

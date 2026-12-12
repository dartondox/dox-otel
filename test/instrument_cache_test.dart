import 'package:dox_cache/dox_cache.dart';
import 'package:dox_otel/src/instruments/cache_instrument.dart';
import 'package:test/test.dart';

import 'support/tracing.dart';

void main() {
  test(
    'an INTERNAL span per cache call, secret keys hidden, no value',
    () async {
      Tracing t = await Tracing.start();
      CacheInstrument instrument = CacheInstrument(t.tracer)..start();
      addTearDown(instrument.stop);
      CacheStore cache = CacheStore(MemoryDriver());
      await t.inTrace(() async {
        await cache.put('users:1', 'secret-value');
        await cache.get('users:1');
        await cache.get('nothing');
        await cache.put('session:abc123', 'x');
      });
      await cache.get('users:1');
      await t.inUnsampled(() => cache.get('users:1'));
      List<Map<String, Object?>> spans = await t.spans();
      expect(spans.map((Map<String, Object?> s) => s['name']), <String>[
        'cache set',
        'cache hit',
        'cache missed',
        'cache set',
      ]);
      expect(spans.first['kind'], 1);
      expect(spans.first['parentSpanId'], t.root.spanId);
      expect(attributesOf(spans.first)['dox.cache.key'], 'users:1');
      expect(attributesOf(spans.last)['dox.cache.key'], 'session:REDACTED');
      expect('$spans', isNot(contains('secret-value')));
      expect('$spans', isNot(contains('abc123')));
    },
  );
}

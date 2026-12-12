import 'dart:math';

import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

const TraceContext sampledParent = TraceContext(
  '4bf92f3577b34da6a3ce929d0e0e4736',
  '00f067aa0ba902b7',
  sampled: true,
);

const TraceContext unsampledParent = TraceContext(
  '4bf92f3577b34da6a3ce929d0e0e4736',
  '00f067aa0ba902b7',
  sampled: false,
);

int sampledOf(Sampler sampler, int runs) {
  int n = 0;
  for (int i = 0; i < runs; i++) {
    if (sampler.sample(null)) n++;
  }
  return n;
}

void main() {
  IdGenerator ids = IdGenerator(Random(42));

  test('ratio 0 samples nothing, also under a sampled parent', () {
    Sampler s = Sampler(0, ids);
    expect(sampledOf(s, 10000), 0);
    expect(s.sample(sampledParent), isFalse);
  });

  test('ratio 1 samples every new trace', () {
    expect(sampledOf(Sampler(1, ids), 10000), 10000);
  });

  test('a sampled parent keeps the trace', () {
    expect(Sampler(1, ids).sample(sampledParent), isTrue);
    expect(Sampler(0.001, ids).sample(sampledParent), isTrue);
  });

  test('a parent that is not sampled is followed: no trace', () {
    expect(Sampler(1, ids).sample(unsampledParent), isFalse);
    expect(Sampler(0.5, ids).sample(unsampledParent), isFalse);
  });

  test('ratio 0.25 samples about a quarter of new traces', () {
    int n = sampledOf(Sampler(0.25, ids), 100000);
    expect(n, inInclusiveRange(24000, 26000));
  });

  test('a ratio out of 0 to 1 is refused', () {
    expect(() => Sampler(-0.1, ids), throwsArgumentError);
    expect(() => Sampler(1.1, ids), throwsArgumentError);
    expect(() => Sampler(double.nan, ids), throwsArgumentError);
  });
}

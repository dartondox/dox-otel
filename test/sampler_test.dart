import 'dart:math';

import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

const String trace = '4bf92f3577b34da6a3ce929d0e0e4736';

TraceContext parent({required bool sampled, String traceId = trace}) =>
    TraceContext(traceId, '00f067aa0ba902b7', sampled: sampled);

void main() {
  test('the threshold is (1 - ratio) * 2^56 (OpenTelemetry probability '
      'sampling)', () {
    expect(Sampler(1).threshold, 0);
    expect(Sampler(0.5).threshold, 0x80000000000000);
    expect(Sampler(0.25).threshold, 0xc0000000000000);
    expect(Sampler(0).threshold, 1 << 56);
  });

  test('a known trace ID and ratio: R >= T keeps, R < T drops', () {
    Sampler half = Sampler(0.5);
    // R is the last 14 hex characters (56 bits) of the trace ID
    String keep = '0000000000000000ff80000000000000';
    String drop = 'ffffffffffffffff007fffffffffffff';
    expect(Sampler.randomnessOf(keep), 0x80000000000000);
    expect(Sampler.randomnessOf(drop), 0x7fffffffffffff);
    expect(half.sampleNew(Sampler.randomnessOf(keep)), isTrue);
    expect(half.sampleNew(Sampler.randomnessOf(drop)), isFalse);
    // the 1% example of the spec: T = 0xfd70a3d70a3d71 (about fd70a4...)
    Sampler one = Sampler(0.01);
    expect(one.threshold, closeTo(0xfd70a400000000, 1 << 32));
    expect(one.sampleNew(0xffffffffffffff), isTrue);
    expect(one.sampleNew(0x10000000000000), isFalse);
  });

  test('the same trace ID gives the same decision at the same ratio', () {
    IdGenerator ids = IdGenerator(Random(5));
    Sampler a = Sampler(0.3);
    Sampler b = Sampler(0.3);
    for (int i = 0; i < 1000; i++) {
      String id = ids.traceId();
      bool first = a.sampleNew(Sampler.randomnessOf(id));
      expect(b.sampleNew(Sampler.randomnessOf(id)), first);
      expect(a.sampleNew(Sampler.randomnessOf(id)), first);
    }
  });

  test('IdGenerator gives the randomness of the trace ID it made', () {
    IdGenerator ids = IdGenerator(Random(9));
    for (int i = 0; i < 100; i++) {
      ids.nextTrace();
      String id = ids.traceIdOf(ids.traceHigh, ids.traceLow);
      expect(ids.traceRandomness, Sampler.randomnessOf(id));
      expect(id, hasLength(32));
    }
  });

  test('ratio 1 samples all; the fraction is close to the ratio', () {
    IdGenerator ids = IdGenerator(Random(42));
    Sampler all = Sampler(1);
    Sampler quarter = Sampler(0.25);
    int kept = 0;
    for (int i = 0; i < 100000; i++) {
      ids.nextTrace();
      expect(all.sampleNew(ids.traceRandomness), isTrue);
      if (quarter.sampleNew(ids.traceRandomness)) kept++;
    }
    expect(kept, inInclusiveRange(24000, 26000));
  });

  test('ratio 0 samples nothing, also under a sampled parent', () {
    Sampler s = Sampler(0);
    expect(s.sampleNew(0xffffffffffffff), isFalse);
    expect(s.sampleParent(parent(sampled: true)), isFalse);
  });

  test('parent-based: the parent decides, sampled or not', () {
    expect(Sampler(1).sampleParent(parent(sampled: false)), isFalse);
    expect(Sampler(0.001).sampleParent(parent(sampled: true)), isTrue);
  });

  test('not parent-based: the trace ID of the parent decides', () {
    Sampler always = Sampler(1, parentBased: false);
    expect(always.sampleParent(parent(sampled: false)), isTrue);
    Sampler half = Sampler(0.5, parentBased: false);
    expect(
      half.sampleParent(
        parent(sampled: false, traceId: '0000000000000000ff80000000000000'),
      ),
      isTrue,
    );
    expect(
      half.sampleParent(
        parent(sampled: true, traceId: 'ffffffffffffffff007fffffffffffff'),
      ),
      isFalse,
    );
  });

  test('a ratio out of 0 to 1 is refused', () {
    expect(() => Sampler(-0.1), throwsArgumentError);
    expect(() => Sampler(1.1), throwsArgumentError);
    expect(() => Sampler(double.nan), throwsArgumentError);
  });
}

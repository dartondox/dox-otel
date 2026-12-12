import 'dart:isolate';
import 'dart:math';

import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

final RegExp hex = RegExp(r'^[0-9a-f]+$');

/// a Random that gives zeros first, then the numbers of a seeded one
class ZerosFirst implements Random {
  ZerosFirst(this.zeros);

  int zeros;
  final Random _rest = Random(1);

  @override
  int nextInt(int max) => zeros-- > 0 ? 0 : _rest.nextInt(max);

  @override
  double nextDouble() => _rest.nextDouble();

  @override
  bool nextBool() => _rest.nextBool();
}

List<String> idsOfNewGenerator() {
  IdGenerator ids = IdGenerator();
  return <String>[ids.traceId(), ids.spanId()];
}

void main() {
  test('IDs are lower case hex of the right length', () {
    IdGenerator ids = IdGenerator();
    for (int i = 0; i < 1000; i++) {
      String t = ids.traceId();
      String s = ids.spanId();
      expect(t.length, 32);
      expect(s.length, 16);
      expect(hex.hasMatch(t), isTrue, reason: t);
      expect(hex.hasMatch(s), isTrue, reason: s);
    }
  });

  test('IDs do not repeat', () {
    IdGenerator ids = IdGenerator();
    Set<String> seen = <String>{};
    for (int i = 0; i < 10000; i++) {
      expect(seen.add(ids.spanId()), isTrue);
      expect(seen.add(ids.traceId()), isTrue);
    }
  });

  test('all hex digits show up, in every position', () {
    IdGenerator ids = IdGenerator();
    List<Set<String>> perPosition = List<Set<String>>.generate(
      32,
      (int _) => <String>{},
    );
    for (int i = 0; i < 2000; i++) {
      String t = ids.traceId();
      for (int p = 0; p < 32; p++) {
        perPosition[p].add(t[p]);
      }
    }
    for (Set<String> digits in perPosition) {
      expect(digits.length, 16);
    }
  });

  test('an all zero ID is made again', () {
    // 4 zero words: the first trace ID would be all zeros
    String t = IdGenerator(ZerosFirst(4)).traceId();
    expect(t, isNot('0' * 32));
    expect(t.length, 32);
    String s = IdGenerator(ZerosFirst(2)).spanId();
    expect(s, isNot('0' * 16));
    expect(s.length, 16);
  });

  test('an ID with some zero words is kept', () {
    String t = IdGenerator(ZerosFirst(3)).traceId();
    expect(t.substring(0, 24), '0' * 24);
    expect(t.substring(24), isNot('0' * 8));
  });

  test('the same seed gives the same IDs (the source is injected)', () {
    expect(IdGenerator(Random(7)).traceId(), IdGenerator(Random(7)).traceId());
  });

  test('each isolate gets a differently seeded generator', () async {
    List<List<String>> runs = await Future.wait(<Future<List<String>>>[
      for (int i = 0; i < 4; i++) Isolate.run(idsOfNewGenerator),
    ]);
    runs.add(idsOfNewGenerator());
    expect(runs.map((List<String> r) => r[0]).toSet().length, runs.length);
    expect(runs.map((List<String> r) => r[1]).toSet().length, runs.length);
  });
}

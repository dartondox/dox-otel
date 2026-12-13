import 'dart:convert';
import 'dart:typed_data';

import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

/// joins text records with `|`, to read what a request holds
class TextBody implements OtlpBody {
  @override
  String get contentType => 'text/plain';

  @override
  Uint8List encode(List<Span> spans) => throw UnimplementedError();

  Uint8List _last = Uint8List(0);

  @override
  int writeRecord(Span span) {
    _last = Uint8List.fromList(utf8.encode(span.name));
    return _last.length;
  }

  @override
  Uint8List get record => _last;

  @override
  void releaseRecord() {}

  @override
  Uint8List join(SpanRecords records, int count) {
    BytesBuilder b = BytesBuilder();
    for (int i = 0; i < count; i++) {
      if (i > 0) b.addByte(0x7C);
      Uint8List one = Uint8List(records.recordLength(i));
      records.copyRecord(i, one, 0);
      b.add(one);
    }
    return b.toBytes();
  }

  @override
  int rejectedSpans(Uint8List body) => 0;

  @override
  String? errorMessage(Uint8List body) => null;
}

final TextBody text = TextBody();

Uint8List rec(String name) => Uint8List.fromList(utf8.encode(name));

String take(SpanBuffer b, int max) {
  Uint8List? request = b.takeRequest(max, text);
  return request == null ? '' : utf8.decode(request);
}

void main() {
  test('over maxSpans, the new spans are dropped and counted', () {
    SpanBuffer buffer = SpanBuffer(maxSpans: 3);
    for (int i = 0; i < 5; i++) {
      buffer.add(rec('s$i'));
    }
    expect(buffer.length, 3);
    expect(buffer.dropped, 2);
    expect(buffer.dropWhenFull(), isTrue);
    expect(buffer.dropped, 3);
    expect(take(buffer, 10), 's0|s1|s2');
    expect(buffer.lastCount, 3);
    expect(buffer.isEmpty, isTrue);
    expect(buffer.bytes, 0);
    expect(buffer.dropWhenFull(), isFalse);
    expect(buffer.dropped, 3);
  });

  test('over maxBytes (the real bytes), the new span is dropped', () {
    SpanBuffer buffer = SpanBuffer(maxBytes: 10);
    buffer.add(rec('aaaa'));
    buffer.add(rec('bbbb'));
    expect(buffer.dropped, 0);
    // under the limit by the check before the encode, over by its size
    expect(buffer.dropWhenFull(), isFalse);
    expect(buffer.add(rec('cccc')), isFalse);
    expect(buffer.dropped, 1);
    expect(buffer.bytes, 8);
    buffer.add(rec('dd'));
    // at the limit: dropped before the encode
    expect(buffer.dropWhenFull(), isTrue);
    expect(buffer.dropped, 2);
    expect(take(buffer, 10), 'aaaa|bbbb|dd');
  });

  test('a record bigger than maxBytes is dropped alone', () {
    SpanBuffer buffer = SpanBuffer(maxBytes: 100);
    buffer.add(rec('small'));
    expect(buffer.add(rec('x' * 200)), isFalse);
    expect(take(buffer, 10), 'small');
    expect(buffer.dropped, 1);
  });

  test('a request holds the oldest, at most max', () {
    SpanBuffer buffer = SpanBuffer();
    for (int i = 0; i < 5; i++) {
      buffer.add(rec('s$i'));
    }
    expect(take(buffer, 2), 's0|s1');
    expect(buffer.length, 3);
    expect(take(buffer, 10), 's2|s3|s4');
    expect(buffer.takeRequest(10, text), isNull);
  });

  test('a request put back goes first and is kept when full', () {
    SpanBuffer buffer = SpanBuffer(maxSpans: 4);
    buffer.add(rec('a'));
    buffer.add(rec('b'));
    Uint8List request = buffer.takeRequest(2, text)!;
    buffer.add(rec('c'));
    buffer.putBack(request, 2);
    expect(buffer.length, 3);
    expect(take(buffer, 10), 'a|b');
    expect(buffer.lastCount, 2);
    buffer.add(rec('d'));
    buffer.add(rec('e'));
    buffer.add(rec('f'));
    // the room filled while the request was out: it is kept, over by 2
    buffer.putBack(request, 2);
    expect(buffer.length, 6);
    expect(buffer.dropped, 0);
    expect(buffer.dropWhenFull(), isTrue);
    expect(buffer.add(rec('g')), isFalse);
    expect(buffer.dropped, 2);
    expect(take(buffer, 10), 'a|b');
    expect(take(buffer, 10), 'c|d|e|f');
  });

  test('many records over many chunks, reused', () {
    SpanBuffer buffer = SpanBuffer(maxSpans: 100000, maxBytes: 1 << 30);
    String big = 'y' * 1000;
    for (int round = 0; round < 3; round++) {
      for (int i = 0; i < 300; i++) {
        buffer.add(rec('$big$i'));
      }
      String all = take(buffer, 1000);
      List<String> parts = all.split('|');
      expect(parts, hasLength(300));
      expect(parts.last, '${big}299');
    }
    // a record bigger than a chunk
    buffer.add(rec('z' * 100000));
    expect(take(buffer, 1).length, 100000);
  });

  test('discard drops all and tells how many', () {
    SpanBuffer buffer = SpanBuffer();
    buffer.add(rec('a'));
    buffer.putBack(rec('b|c'), 2);
    expect(buffer.discard(), 3);
    expect(buffer.isEmpty, isTrue);
  });

  test('limits below 1 are refused', () {
    expect(() => SpanBuffer(maxSpans: 0), throwsArgumentError);
    expect(() => SpanBuffer(maxBytes: 0), throwsArgumentError);
  });
}

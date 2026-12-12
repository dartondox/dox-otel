import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

Span span(String name, {List<Attribute>? attributes}) => Span(
  traceId: '5b8efff798038103d269b633813fc60c',
  spanId: 'eee19b7ec3c1b174',
  name: name,
  kind: SpanKind.internal,
  startMicros: 1,
  endMicros: 2,
  attributes: attributes,
);

List<String> names(List<Span> spans) => <String>[for (Span s in spans) s.name];

void main() {
  test('over maxSpans, the oldest spans go and are counted', () {
    SpanBuffer buffer = SpanBuffer(maxSpans: 3);
    for (int i = 0; i < 5; i++) {
      buffer.add(span('s$i'));
    }
    expect(buffer.length, 3);
    expect(buffer.dropped, 2);
    expect(names(buffer.take(10)), <String>['s2', 's3', 's4']);
    expect(buffer.isEmpty, isTrue);
    expect(buffer.bytes, 0);
  });

  test('over maxBytes, the oldest spans go and are counted', () {
    int one = SpanBuffer.estimate(span('a'));
    SpanBuffer buffer = SpanBuffer(maxBytes: one * 2);
    buffer.add(span('a'));
    buffer.add(span('b'));
    expect(buffer.dropped, 0);
    buffer.add(span('c'));
    expect(buffer.dropped, 1);
    expect(buffer.bytes, one * 2);
    expect(names(buffer.take(10)), <String>['b', 'c']);
  });

  test('a span bigger than maxBytes is dropped alone', () {
    SpanBuffer buffer = SpanBuffer(maxBytes: 1000);
    buffer.add(span('small'));
    buffer.add(
      span(
        'big',
        attributes: <Attribute>[Attribute.string('db.query.text', 'x' * 2000)],
      ),
    );
    expect(names(buffer.take(10)), <String>['small']);
    expect(buffer.dropped, 1);
  });

  test('long texts, attributes and events count in the estimate', () {
    int plain = SpanBuffer.estimate(span('a'));
    Span rich = span(
      'a',
      attributes: <Attribute>[const Attribute.string('k', 'value')],
    )..addEvent(const SpanEvent('exception', 1));
    expect(SpanBuffer.estimate(rich), greaterThan(plain + 5 + 9));
  });

  test('take gives the oldest first, at most max', () {
    SpanBuffer buffer = SpanBuffer();
    for (int i = 0; i < 5; i++) {
      buffer.add(span('s$i'));
    }
    expect(names(buffer.take(2)), <String>['s0', 's1']);
    expect(buffer.length, 3);
  });

  test('putBack puts spans in front; over the limit they go first', () {
    SpanBuffer buffer = SpanBuffer(maxSpans: 3);
    buffer.add(span('a'));
    buffer.add(span('b'));
    List<Span> batch = buffer.take(2);
    buffer.add(span('c'));
    buffer.add(span('d'));
    buffer.putBack(batch);
    expect(buffer.dropped, 1);
    expect(names(buffer.take(10)), <String>['b', 'c', 'd']);
  });

  test('limits below 1 are refused', () {
    expect(() => SpanBuffer(maxSpans: 0), throwsArgumentError);
    expect(() => SpanBuffer(maxBytes: 0), throwsArgumentError);
  });
}

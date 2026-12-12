import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

String describe(Attribute a) => switch (a) {
  StringAttribute(:String value) => 'string $value',
  IntAttribute(:int value) => 'int $value',
  BoolAttribute(:bool value) => 'bool $value',
  DoubleAttribute(:double value) => 'double $value',
};

void main() {
  test('kinds and statuses have the OTLP numbers', () {
    expect(
      <int>[for (SpanKind k in SpanKind.values) k.code],
      <int>[1, 2, 3, 4, 5],
    );
    expect(SpanKind.server.code, 2);
    expect(SpanKind.consumer.code, 5);
    expect(
      <int>[for (SpanStatus s in SpanStatus.values) s.code],
      <int>[0, 1, 2],
    );
  });

  test('attributes keep their typed values', () {
    List<Attribute> list = const <Attribute>[
      Attribute.string('http.request.method', 'GET'),
      Attribute.int('http.response.status_code', 200),
      Attribute.bool('ok', true),
      Attribute.double('ratio', 0.5),
    ];
    expect(list.map(describe), <String>[
      'string GET',
      'int 200',
      'bool true',
      'double 0.5',
    ]);
    expect(list.first.key, 'http.request.method');
  });

  test('a span starts with no events, unset status and no end', () {
    Span span = Span(
      traceId: '4bf92f3577b34da6a3ce929d0e0e4736',
      spanId: '00f067aa0ba902b7',
      name: 'GET',
      kind: SpanKind.server,
      startMicros: 100,
    );
    expect(span.parentSpanId, isNull);
    expect(span.events, isNull);
    expect(span.status, SpanStatus.unset);
    expect(span.endMicros, 0);
    expect(span.attributes, isEmpty);
  });

  test('a running span gets a name, attributes, events, status, end', () {
    Span span = Span(
      traceId: '4bf92f3577b34da6a3ce929d0e0e4736',
      spanId: '00f067aa0ba902b7',
      parentSpanId: '00f067aa0ba902b8',
      name: 'GET',
      kind: SpanKind.server,
      startMicros: 100,
    );
    span.name = 'GET /users/{id}';
    span.attributes.add(const Attribute.int('http.response.status_code', 500));
    span.addEvent(const SpanEvent('exception', 150));
    span.addEvent(
      const SpanEvent('exception', 160, <Attribute>[
        Attribute.string('exception.message', 'boom'),
      ]),
    );
    span.status = SpanStatus.error;
    span.statusMessage = 'boom';
    span.endMicros = 200;
    expect(span.name, 'GET /users/{id}');
    expect(span.attributes, hasLength(1));
    expect(span.events?.map((SpanEvent e) => e.timeMicros), <int>[150, 160]);
    expect(span.events?.last.attributes.single.key, 'exception.message');
    expect(span.status.code, 2);
    expect(span.endMicros - span.startMicros, 100);
  });
}

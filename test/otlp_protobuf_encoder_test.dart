import 'dart:io';
import 'dart:typed_data';

import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

// The golden bytes test/fixtures/otlp_request.bin were made once with the
// official protoc (libprotoc 33.4) from the .proto files of
// opentelemetry-proto v1.12.0 and the text input
// test/fixtures/otlp_request.txtpb:
//
//   protoc --proto_path=<opentelemetry-proto v1.12.0> \
//     --encode=opentelemetry.proto.collector.trace.v1.ExportTraceServiceRequest \
//     opentelemetry/proto/collector/trace/v1/trace_service.proto \
//     < test/fixtures/otlp_request.txtpb > test/fixtures/otlp_request.bin
//
// protoc writes the fields in the order of their numbers, and so does the
// encoder: the bytes must be equal, byte for byte. A new otelVersion
// changes the fixture (the version is in the resource and the scope).

const String trace = '5b8efff798038103d269b633813fc60c';

List<Span> goldenSpans() {
  Span full =
      Span(
          traceId: trace,
          spanId: 'eee19b7ec3c1b174',
          parentSpanId: 'eee19b7ec3c1b173',
          name: 'GET /users/{id}',
          kind: SpanKind.server,
          startMicros: 1765500000000000,
          endMicros: 1765500000012000,
          attributes: <Attribute>[
            const Attribute.string('http.request.method', 'GET'),
            const Attribute.int('http.response.status_code', 500),
            const Attribute.int('negative', -2),
            const Attribute.int('zero', 0),
            const Attribute.bool('ok', false),
            const Attribute.double('ratio', 0.25),
            const Attribute.double('nan', double.nan),
            const Attribute.double('inf', double.negativeInfinity),
            const Attribute.string('text', 'é 😀 "q" ✓'),
            const Attribute.string('empty', ''),
            Attribute.string('long', 'x' * 200),
          ],
        )
        ..addEvent(
          const SpanEvent('exception', 1765500000011000, <Attribute>[
            Attribute.string('exception.type', 'StateError'),
          ]),
        )
        ..status = SpanStatus.error
        ..statusMessage = 'boom';
  Span root = Span(
    traceId: trace,
    spanId: 'eee19b7ec3c1b175',
    name: 'SELECT users',
    kind: SpanKind.client,
    startMicros: 1765500000001000,
    endMicros: 1765500000002500,
  )..status = SpanStatus.ok;
  return <Span>[full, root];
}

void main() {
  OtlpProtobufEncoder encoder = OtlpProtobufEncoder(serviceName: 'golden');

  test('the bytes equal the bytes of protoc', () {
    Uint8List golden = File('test/fixtures/otlp_request.bin').readAsBytesSync();
    Uint8List ours = encoder.encode(goldenSpans());
    expect(ours, golden);
    // again: the buffer is used again
    expect(encoder.encode(goldenSpans()), golden);
  });

  test('a batch of many spans keeps the shortest lengths', () {
    List<Span> many = <Span>[for (int i = 0; i < 300; i++) ...goldenSpans()];
    Uint8List body = encoder.encode(many);
    // the outer length of a 300 x 2 span batch needs 3 bytes: the tag of
    // resource_spans, then the varint
    expect(body[0], 0x0A);
    expect(body[1] & 0x80, 0x80);
    expect(body[2] & 0x80, 0x80);
    expect(body[3] & 0x80, 0);
    int length = (body[1] & 0x7F) | (body[2] & 0x7F) << 7 | body[3] << 14;
    expect(length, body.length - 4);
  });

  test('the Content-Type is application/x-protobuf', () {
    expect(encoder.contentType, 'application/x-protobuf');
  });

  group('the answer reader', () {
    test('partial success', () {
      // ExportTraceServiceResponse { partial_success { rejected_spans: 3
      // error_message: "bad" } }
      Uint8List body = Uint8List.fromList(<int>[
        0x0A, 0x07, 0x08, 0x03, 0x12, 0x03, 0x62, 0x61, 0x64, //
      ]);
      expect(encoder.rejectedSpans(body), 3);
    });

    test('an empty body and a body with no partial success give 0', () {
      expect(encoder.rejectedSpans(Uint8List(0)), 0);
      expect(encoder.rejectedSpans(Uint8List.fromList(<int>[0x0A, 0x00])), 0);
    });

    test('garbage never throws', () {
      for (List<int> bad in <List<int>>[
        <int>[0xFF],
        <int>[0x0A, 0x7F, 0x01],
        <int>[0x0B],
        <int>[0x0A, 0x03, 0x08],
        List<int>.filled(20, 0x80),
        <int>[0x12, 0x05, 0xFF, 0xFE],
      ]) {
        Uint8List body = Uint8List.fromList(bad);
        expect(encoder.rejectedSpans(body), 0);
        expect(() => encoder.errorMessage(body), returnsNormally);
      }
    });

    test('the message of an error Status', () {
      // google.rpc.Status { code: 3 message: "bad span é" }
      List<int> message = 'bad span é'.codeUnits.length == 10
          ? <int>[...'bad span '.codeUnits, 0xC3, 0xA9]
          : <int>[];
      Uint8List body = Uint8List.fromList(<int>[
        0x08, 0x03, 0x12, message.length, ...message, //
      ]);
      expect(encoder.errorMessage(body), 'bad span é');
      expect(encoder.errorMessage(Uint8List(0)), isNull);
    });
  });

  test('every NaN is the quiet NaN 0x7FF8000000000000 on every CPU', () {
    ByteData odd = ByteData(8)..setUint64(0, 0xFFF0000000000123);
    List<double> nans = <double>[
      double.nan,
      -double.nan,
      odd.getFloat64(0),
      0.0 / 0.0,
    ];
    for (double nan in nans) {
      expect(nan.isNaN, isTrue);
      Span s = Span(
        traceId: trace,
        spanId: 'eee19b7ec3c1b174',
        name: 'x',
        kind: SpanKind.internal,
        startMicros: 1,
        endMicros: 2,
        attributes: <Attribute>[Attribute.double('n', nan)],
      );
      Uint8List body = encoder.encode(<Span>[s]);
      // AnyValue.double_value = 4 (tag 0x21), then 8 little-endian bytes
      int at = body.lastIndexOf(0x21);
      expect(body.sublist(at + 1, at + 9), <int>[0, 0, 0, 0, 0, 0, 0xF8, 0x7F]);
    }
  });

  test('records joined from the buffer equal encode, for both encoders', () {
    for (OtlpBody body in <OtlpBody>[
      OtlpProtobufEncoder(serviceName: 'golden'),
      OtlpEncoder(serviceName: 'golden'),
    ]) {
      SpanBuffer buffer = SpanBuffer();
      List<Span> spans = <Span>[for (int i = 0; i < 50; i++) ...goldenSpans()];
      for (Span s in spans) {
        int length = body.writeRecord(s);
        buffer.add(body.record, length);
      }
      expect(buffer.takeRequest(1000, body), body.encode(spans));
    }
    expect(
      OtlpProtobufEncoder(serviceName: 'golden').join(SpanBuffer(), 0),
      OtlpProtobufEncoder(serviceName: 'golden').encode(<Span>[]),
    );
  });

  test('after a 5 MB span the record buffer is let go at once', () {
    OtlpProtobufEncoder body = OtlpProtobufEncoder(serviceName: 'golden');
    Span huge = goldenSpans().first
      ..attributes.add(Attribute.string('big', 'x' * (5 << 20)));
    SpanBuffer buffer = SpanBuffer(maxBytes: 16 << 20);
    int length = body.writeRecord(huge);
    expect(body.record.length, greaterThan(5 << 20));
    buffer.add(body.record, length);
    body.releaseRecord();
    expect(body.record.length, 64 * 1024);
    Span small = goldenSpans().first;
    length = body.writeRecord(small);
    buffer.add(body.record, length);
    body.releaseRecord();
    expect(buffer.takeRequest(10, body), body.encode(<Span>[huge, small]));
  });

  test('the exporter lets the record go right after the add', () {
    for (OtlpBody body in <OtlpBody>[
      OtlpProtobufEncoder(serviceName: 'golden'),
      OtlpEncoder(serviceName: 'golden'),
    ]) {
      DoxHttpClient client = DoxHttpClient();
      OtlpExporter exporter = OtlpExporter(
        url: Uri.parse('http://127.0.0.1:9/v1/traces'),
        client: client,
        encoder: body,
        buffer: SpanBuffer(maxBytes: 16 << 20),
        interval: const Duration(hours: 1),
      );
      exporter.add(
        goldenSpans().first
          ..attributes.add(Attribute.string('big', 'x' * (5 << 20))),
      );
      expect(exporter.pending, 1);
      expect(body.record.length, lessThanOrEqualTo(64 * 1024));
      exporter.buffer.discard();
      client.close();
    }
  });
}

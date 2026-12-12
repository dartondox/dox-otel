import 'dart:convert';
import 'dart:io';

import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

const String trace = '5b8efff798038103d269b633813fc60c';

Span fullSpan() {
  Span span = Span(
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
      const Attribute.bool('ok', false),
      const Attribute.double('ratio', 0.25),
      const Attribute.string('text', 'quote " back \\ line \n é 😀'),
    ],
  );
  span.addEvent(
    const SpanEvent('exception', 1765500000011000, <Attribute>[
      Attribute.string('exception.type', 'StateError'),
      Attribute.string('exception.message', 'boom'),
    ]),
  );
  span.status = SpanStatus.error;
  span.statusMessage = 'boom';
  return span;
}

Map<String, Object?> decode(List<int> bytes) =>
    json.decode(utf8.decode(bytes)) as Map<String, Object?>;

Map<String, Object?> kv(String key, Map<String, Object?> value) =>
    <String, Object?>{'key': key, 'value': value};

void main() {
  OtlpEncoder encoder = OtlpEncoder(serviceName: 'my-app');

  test('a full span and a root span, as the OTLP JSON shape', () {
    Span root = Span(
      traceId: trace,
      spanId: 'eee19b7ec3c1b175',
      name: 'SELECT users',
      kind: SpanKind.client,
      startMicros: 1765500000001000,
      endMicros: 1765500000002500,
    );
    Map<String, Object?> body = decode(
      encoder.encode(<Span>[fullSpan(), root]),
    );
    expect(body, <String, Object?>{
      'resourceSpans': <Object?>[
        <String, Object?>{
          'resource': <String, Object?>{
            'attributes': <Object?>[
              kv('service.name', <String, Object?>{'stringValue': 'my-app'}),
              kv('telemetry.sdk.name', <String, Object?>{
                'stringValue': 'dox_otel',
              }),
              kv('telemetry.sdk.language', <String, Object?>{
                'stringValue': 'dart',
              }),
              kv('telemetry.sdk.version', <String, Object?>{
                'stringValue': otelVersion,
              }),
            ],
          },
          'scopeSpans': <Object?>[
            <String, Object?>{
              'scope': <String, Object?>{
                'name': 'dox_otel',
                'version': otelVersion,
              },
              'spans': <Object?>[
                <String, Object?>{
                  'traceId': trace,
                  'spanId': 'eee19b7ec3c1b174',
                  'parentSpanId': 'eee19b7ec3c1b173',
                  'name': 'GET /users/{id}',
                  'kind': 2,
                  'startTimeUnixNano': '1765500000000000000',
                  'endTimeUnixNano': '1765500000012000000',
                  'attributes': <Object?>[
                    kv('http.request.method', <String, Object?>{
                      'stringValue': 'GET',
                    }),
                    kv('http.response.status_code', <String, Object?>{
                      'intValue': '500',
                    }),
                    kv('ok', <String, Object?>{'boolValue': false}),
                    kv('ratio', <String, Object?>{'doubleValue': 0.25}),
                    kv('text', <String, Object?>{
                      'stringValue': 'quote " back \\ line \n é 😀',
                    }),
                  ],
                  'events': <Object?>[
                    <String, Object?>{
                      'timeUnixNano': '1765500000011000000',
                      'name': 'exception',
                      'attributes': <Object?>[
                        kv('exception.type', <String, Object?>{
                          'stringValue': 'StateError',
                        }),
                        kv('exception.message', <String, Object?>{
                          'stringValue': 'boom',
                        }),
                      ],
                    },
                  ],
                  'status': <String, Object?>{'code': 2, 'message': 'boom'},
                },
                <String, Object?>{
                  'traceId': trace,
                  'spanId': 'eee19b7ec3c1b175',
                  'name': 'SELECT users',
                  'kind': 3,
                  'startTimeUnixNano': '1765500000001000000',
                  'endTimeUnixNano': '1765500000002500000',
                },
              ],
            },
          ],
        },
      ],
    });
  });

  test('NaN and infinite doubles are text, the body stays valid', () {
    Span span = Span(
      traceId: trace,
      spanId: 'eee19b7ec3c1b174',
      name: 'x',
      kind: SpanKind.internal,
      startMicros: 1,
      endMicros: 2,
      attributes: <Attribute>[
        const Attribute.double('nan', double.nan),
        const Attribute.double('inf', double.infinity),
        const Attribute.double('-inf', double.negativeInfinity),
        const Attribute.double('big', 1e300),
        const Attribute.double('negativeZero', -0.0),
      ],
    );
    Map<String, Object?> body = decode(encoder.encode(<Span>[span]));
    Map<String, Object?> s = spansOf(body).single as Map<String, Object?>;
    List<Object?> values = <Object?>[
      for (Object? a in s['attributes'] as List<Object?>)
        ((a as Map<String, Object?>)['value']
            as Map<String, Object?>)['doubleValue'],
    ];
    expect(values.sublist(0, 3), <Object?>['NaN', 'Infinity', '-Infinity']);
    expect(values[3], 1e300);
    expect(values[4], 0);
  });

  test('a large int is exact decimal text', () {
    Span span = Span(
      traceId: trace,
      spanId: 'eee19b7ec3c1b174',
      name: 'x',
      kind: SpanKind.internal,
      startMicros: 1,
      endMicros: 2,
      attributes: <Attribute>[
        const Attribute.int('max', 9223372036854775807),
        const Attribute.int('min', -9223372036854775807 - 1),
      ],
    );
    Map<String, Object?> s =
        spansOf(decode(encoder.encode(<Span>[span]))).single
            as Map<String, Object?>;
    expect(s['attributes'], <Object?>[
      kv('max', <String, Object?>{'intValue': '9223372036854775807'}),
      kv('min', <String, Object?>{'intValue': '-9223372036854775808'}),
    ]);
  });

  test('an unset status and no events are left out; ok has no message', () {
    Span span = Span(
      traceId: trace,
      spanId: 'eee19b7ec3c1b174',
      name: 'x',
      kind: SpanKind.consumer,
      startMicros: 1,
      endMicros: 2,
    )..statusMessage = 'not sent';
    Map<String, Object?> s =
        spansOf(decode(encoder.encode(<Span>[span]))).single
            as Map<String, Object?>;
    expect(s.containsKey('status'), isFalse);
    expect(s.containsKey('events'), isFalse);
    expect(s.containsKey('attributes'), isFalse);
    span.status = SpanStatus.ok;
    s =
        spansOf(decode(encoder.encode(<Span>[span]))).single
            as Map<String, Object?>;
    expect(s['status'], <String, Object?>{'code': 1});
  });

  test('a service name with JSON characters and more resource values', () {
    OtlpEncoder e = OtlpEncoder(
      serviceName: 'my "app"',
      resource: <Attribute>[const Attribute.string('service.version', '1.2.3')],
    );
    Map<String, Object?> body = decode(e.encode(<Span>[]));
    Map<String, Object?> rs =
        (body['resourceSpans'] as List<Object?>).single as Map<String, Object?>;
    List<Object?> attrs =
        (rs['resource'] as Map<String, Object?>)['attributes'] as List<Object?>;
    expect(
      attrs.first,
      kv('service.name', <String, Object?>{'stringValue': 'my "app"'}),
    );
    expect(
      attrs.last,
      kv('service.version', <String, Object?>{'stringValue': '1.2.3'}),
    );
    expect(spansOf(body), isEmpty);
  });

  test('the encoder can be used again, each body is whole', () {
    for (int i = 0; i < 3; i++) {
      expect(spansOf(decode(encoder.encode(<Span>[fullSpan()]))), hasLength(1));
    }
  });

  test('otelVersion is the version of pubspec.yaml', () {
    String pubspec = File('pubspec.yaml').readAsStringSync();
    Match? m = RegExp(
      r'^version:\s*(\S+)',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(m?.group(1), otelVersion);
  });
}

List<Object?> spansOf(Map<String, Object?> body) {
  Map<String, Object?> rs =
      (body['resourceSpans'] as List<Object?>).single as Map<String, Object?>;
  Map<String, Object?> ss =
      (rs['scopeSpans'] as List<Object?>).single as Map<String, Object?>;
  return ss['spans'] as List<Object?>;
}

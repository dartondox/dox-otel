import 'package:dox_core/dox_core.dart';
import 'package:dox_core/testing.dart';
import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

import 'support/app.dart';
import 'support/receiver.dart';

OtelConfig configOf(Map<String, String> env, StringBuffer warnings) =>
    OtelConfig.fromEnv(
      env: EnvReader(environment: env, dotEnv: <String, String>{}),
      warnings: warnings,
    );

Span span() => Span(
  traceId: '5b8efff798038103d269b633813fc60c',
  spanId: 'eee19b7ec3c1b174',
  name: 'work',
  kind: SpanKind.internal,
  startMicros: 1,
  endMicros: 2,
);

void main() {
  test('protocol keys: traces wins; grpc and others warn', () {
    StringBuffer w = StringBuffer();
    expect(configOf(<String, String>{}, w).protocol, OtlpProtocol.httpProtobuf);
    expect(
      configOf(<String, String>{
        'OTEL_EXPORTER_OTLP_PROTOCOL': 'http/json',
      }, w).protocol,
      OtlpProtocol.httpJson,
    );
    expect(
      configOf(<String, String>{
        'OTEL_EXPORTER_OTLP_PROTOCOL': 'http/json',
        'OTEL_EXPORTER_OTLP_TRACES_PROTOCOL': 'http/protobuf',
      }, w).protocol,
      OtlpProtocol.httpProtobuf,
    );
    expect(w.toString(), isEmpty);
    for (String bad in <String>['grpc', 'thrift']) {
      StringBuffer warn = StringBuffer();
      expect(
        configOf(<String, String>{
          'OTEL_EXPORTER_OTLP_PROTOCOL': bad,
        }, warn).protocol,
        OtlpProtocol.httpProtobuf,
      );
      expect('\n'.allMatches('$warn'), hasLength(1));
    }
    expect(OtelConfig().protocol, OtlpProtocol.httpProtobuf);
  });

  for (OtlpBody encoder in <OtlpBody>[
    OtlpProtobufEncoder(serviceName: 't'),
    OtlpEncoder(serviceName: 't'),
  ]) {
    test('the exporter sends ${encoder.contentType}', () async {
      Receiver receiver = await Receiver.start();
      OtlpExporter e = OtlpExporter(
        url: receiver.tracesUrl,
        client: DoxHttpClient(),
        encoder: encoder,
        buffer: SpanBuffer(),
        interval: const Duration(milliseconds: 10),
        errors: StringBuffer(),
      );
      e.add(span());
      await receiver.waitFor(1);
      Received r = receiver.requests.single;
      expect(r.headers['content-type'], encoder.contentType);
      expect(r.raw, encoder.encode(<Span>[span()]));
      await e.shutdown();
      e.client.close();
      await receiver.close();
    });
  }

  test('a protobuf partial success is read', () async {
    Receiver receiver = await Receiver.start();
    // partial_success { rejected_spans: 1 }
    receiver.answers.add(
      Answer(200, body: String.fromCharCodes(<int>[0x0A, 0x02, 0x08, 0x01])),
    );
    OtlpExporter e = OtlpExporter(
      url: receiver.tracesUrl,
      client: DoxHttpClient(),
      encoder: OtlpProtobufEncoder(serviceName: 't'),
      buffer: SpanBuffer(),
      interval: const Duration(milliseconds: 10),
      errors: StringBuffer(),
    );
    e.add(span());
    e.add(span());
    await receiver.waitFor(1);
    await until(() => e.dropped == 1);
    expect(e.exported, 1);
    await e.shutdown();
    e.client.close();
    await receiver.close();
  });

  test('the provider sends protobuf by default', () async {
    Receiver receiver = await Receiver.start();
    DoxTestClient client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        routers: <Router>[TestRouter()],
        providers: <DoxProvider>[
          OtelProvider(
            OtelConfig(
              enabled: true,
              endpoint: '${receiver.endpoint}',
              exportInterval: const Duration(milliseconds: 20),
            ),
          ),
        ],
      ),
    );
    await client.get('/users/1');
    await receiver.waitFor(1);
    expect(
      receiver.requests.single.headers['content-type'],
      'application/x-protobuf',
    );
    expect(receiver.requests.single.raw, isNotEmpty);
    await client.close();
    await receiver.close();
  });
}

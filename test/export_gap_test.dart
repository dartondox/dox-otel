import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

import 'support/receiver.dart';

void main() {
  test('minGap spaces the export requests; the spans still go', () async {
    Receiver receiver = await Receiver.start();
    IdGenerator ids = IdGenerator();
    OtlpExporter e = OtlpExporter(
      url: receiver.tracesUrl,
      client: DoxHttpClient(),
      encoder: OtlpEncoder(serviceName: 't'),
      buffer: SpanBuffer(),
      interval: const Duration(milliseconds: 10),
      batchSize: 1,
      minGap: const Duration(milliseconds: 200),
      errors: StringBuffer(),
    );
    for (int i = 0; i < 4; i++) {
      e.add(
        Span(
          traceId: ids.traceId(),
          spanId: ids.spanId(),
          name: 's$i',
          kind: SpanKind.internal,
          startMicros: 1,
          endMicros: 2,
        ),
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(receiver.requests.length, lessThanOrEqualTo(2));
    await receiver.waitFor(4);
    for (int i = 1; i < 4; i++) {
      Duration gap = receiver.requests[i].at.difference(
        receiver.requests[i - 1].at,
      );
      expect(gap, greaterThanOrEqualTo(const Duration(milliseconds: 180)));
    }
    await e.shutdown();
    e.client.close();
    await receiver.close();
  });

  test('a negative gap is refused', () {
    expect(
      () => OtelConfig(minExportGap: const Duration(milliseconds: -1)),
      throwsArgumentError,
    );
  });
}

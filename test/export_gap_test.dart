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
      // the sends start 200 ms apart; the arrival times move with the
      // time of each request on a loaded machine (with no gap they are
      // a few ms apart)
      expect(gap, greaterThanOrEqualTo(const Duration(milliseconds: 100)));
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

  test('a full batch inside the gap goes at the end of the gap, not after '
      'the interval', () async {
    Receiver receiver = await Receiver.start();
    IdGenerator ids = IdGenerator();
    OtlpExporter e = OtlpExporter(
      url: receiver.tracesUrl,
      client: DoxHttpClient(),
      encoder: OtlpEncoder(serviceName: 't'),
      buffer: SpanBuffer(),
      interval: const Duration(seconds: 3),
      batchSize: 2,
      minGap: const Duration(milliseconds: 300),
      errors: StringBuffer(),
    );
    Span s(int i) => Span(
      traceId: ids.traceId(),
      spanId: ids.spanId(),
      name: 's$i',
      kind: SpanKind.internal,
      startMicros: 1,
      endMicros: 2,
    );
    Stopwatch w = Stopwatch()..start();
    e.add(s(0));
    e.add(s(1));
    await receiver.waitFor(1);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    e.add(s(2));
    e.add(s(3));
    await receiver.waitFor(2);
    expect(w.elapsedMilliseconds, lessThan(1000));
    await e.shutdown();
    e.client.close();
    await receiver.close();
  });

  test('the default gap is 100 ms', () {
    expect(OtelConfig().minExportGap, const Duration(milliseconds: 100));
    expect(
      OtelConfig.fromEnv().minExportGap,
      const Duration(milliseconds: 100),
    );
  });
}

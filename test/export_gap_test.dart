import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

import 'support/receiver.dart';

void main() {
  test('minGap spaces the export requests; the spans still go', () async {
    // the time each send starts, from the header hook of dox_http_client,
    // which runs when the exporter calls the client: the arrival time at
    // the receiver also holds the time of the request, which a loaded
    // machine stretches
    Stopwatch clock = Stopwatch()..start();
    List<Duration> starts = <Duration>[];
    DoxHttpClient.requestHeaders =
        (String method, Uri url, Map<String, String>? headers) {
          starts.add(clock.elapsed);
          return null;
        };
    addTearDown(() => DoxHttpClient.requestHeaders = null);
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
    expect(starts, hasLength(4));
    for (int i = 1; i < 4; i++) {
      // at least the gap; a few ms less only for the encode of a batch,
      // which comes between the gap clock and the client call
      expect(
        starts[i] - starts[i - 1],
        greaterThanOrEqualTo(const Duration(milliseconds: 190)),
      );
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

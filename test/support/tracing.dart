import 'package:dox_http_client/dox_http_client.dart';
import 'package:dox_otel/dox_otel.dart';

import 'receiver.dart';

/// A tracer that sends to a local [Receiver], and a sampled root span to
/// run code under, for the tests of the instruments.
class Tracing {
  Tracing._(this.receiver, this.tracer, this.root);

  static Future<Tracing> start([
    OtelConfig Function(String endpoint)? make,
    SpanBuffer? buffer,
  ]) async {
    Receiver receiver = await Receiver.start();
    String endpoint = '${receiver.endpoint}';
    OtelConfig config = make == null
        ? OtelConfig(enabled: true, endpoint: endpoint)
        : make(endpoint);
    IdGenerator ids = IdGenerator();
    OtelTracer tracer = OtelTracer(
      config: config,
      ids: ids,
      sampler: Sampler(config.sampleRatio, parentBased: config.parentBased),
      exporter: OtlpExporter(
        url: config.tracesUrl,
        client: DoxHttpClient(),
        encoder: OtlpEncoder(serviceName: 'test'),
        buffer: buffer ?? SpanBuffer(),
        interval: const Duration(hours: 1),
      ),
    );
    Span root = Span(
      traceId: ids.traceId(),
      spanId: ids.spanId(),
      name: 'root',
      kind: SpanKind.server,
      startMicros: tracer.now(),
    );
    return Tracing._(receiver, tracer, root);
  }

  final Receiver receiver;
  final OtelTracer tracer;
  final Span root;

  /// runs [body] in the zone of a sampled trace with [root]
  R inTrace<R>(R Function() body) => TraceScope.sampled(root).run(body);

  /// runs [body] in the zone of a trace that is not sampled
  R inUnsampled<R>(R Function() body) =>
      TraceScope.unsampled(null, tracer.ids).run(body);

  /// sends what waits and gives every span the receiver got
  Future<List<Map<String, Object?>>> spans() async {
    await tracer.exporter.shutdown();
    tracer.exporter.client.close();
    await receiver.close();
    return receiver.spans;
  }
}

/// the attributes of an OTLP span or event as key to plain value
Map<String, Object?> attributesOf(Map<String, Object?> span) {
  return <String, Object?>{
    for (Object? a in span['attributes'] as List<Object?>? ?? <Object?>[])
      (a as Map<String, Object?>)['key'] as String:
          (a['value'] as Map<String, Object?>).values.single,
  };
}

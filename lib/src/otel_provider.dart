import 'dart:async';

import 'package:dox_core/dox_core.dart';
import 'package:dox_http_client/dox_http_client.dart';

import 'id_generator.dart';
import 'instruments/cache_instrument.dart';
import 'instruments/http_client_instrument.dart';
import 'instruments/instrument.dart';
import 'instruments/job_instrument.dart';
import 'instruments/mail_instrument.dart';
import 'instruments/query_instrument.dart';
import 'instruments/redis_instrument.dart';
import 'instruments/schedule_instrument.dart';
import 'instruments/view_instrument.dart';
import 'otel_config.dart';
import 'otel_middleware.dart';
import 'otel_tracer.dart';
import 'otlp_encoder.dart';
import 'otlp_exporter.dart';
import 'sampler.dart';
import 'span_buffer.dart';

/// Turns on dox_otel in every isolate. Extend it in `lib/` so the
/// generated container finds it:
/// ```
/// class AppOtelProvider extends OtelProvider {
///   AppOtelProvider() : super(OtelConfig.fromEnv());
/// }
/// ```
/// Each isolate gets its own IDs, buffer, exporter and HTTP client;
/// nothing goes between isolates. When `OtelConfig.enabled` is false it
/// adds nothing: no middleware, no listener, no zone, no timer.
class OtelProvider extends DoxProvider implements TracerSource {
  OtelProvider([OtelConfig? config]) : config = config ?? OtelConfig.fromEnv();

  final OtelConfig config;

  OtelTracer? _tracer;

  /// one middleware for the life of the provider: it reads [tracer]
  late final OtelMiddleware _middleware = OtelMiddleware(this);

  /// the started instruments of this isolate
  List<Instrument> _instruments = const <Instrument>[];

  /// the tracer of this isolate; null when dox_otel is off
  @override
  OtelTracer? get tracer => _tracer;

  @override
  void setup() {
    if (!config.enabled) return;
    // a second start in the same isolate (tests): the old one stops and
    // sends what it has, not awaited
    OtelTracer? old = _tracer;
    _stopListening();
    if (old != null) unawaited(_close(old));
    IdGenerator ids = IdGenerator();
    OtelTracer tracer = OtelTracer(
      config: config,
      ids: ids,
      sampler: Sampler(config.sampleRatio, ids),
      exporter: OtlpExporter(
        url: config.tracesUrl,
        headers: config.headers,
        client: DoxHttpClient(timeout: config.exportTimeout),
        encoder: OtlpEncoder(serviceName: config.serviceName),
        buffer: SpanBuffer(
          maxSpans: config.maxQueueSpans,
          maxBytes: config.maxQueueBytes,
        ),
        interval: config.exportInterval,
        batchSize: config.maxBatchSpans,
        timeout: config.exportTimeout,
      ),
    );
    _tracer = tracer;
    if (config.instruments.requests) {
      Dox().addGlobalMiddleware(_middleware);
    }
    ExceptionHandler.listen(tracer.recordException);
    _instruments = instrumentsOf(config.instruments, tracer);
    for (Instrument instrument in _instruments) {
      instrument.start();
    }
  }

  @override
  void boot() {
    for (Instrument instrument in _instruments) {
      instrument.boot();
    }
  }

  /// the instruments that are on in [on], for [tracer]
  static List<Instrument> instrumentsOf(OtelInstruments on, OtelTracer tracer) {
    return <Instrument>[
      if (on.queries) QueryInstrument(tracer),
      if (on.cache) CacheInstrument(tracer),
      if (on.redis) RedisInstrument(tracer),
      if (on.httpClient) HttpClientInstrument(tracer),
      if (on.views) ViewInstrument(tracer),
      if (on.mail) MailInstrument(tracer),
      if (on.jobs) JobInstrument(tracer),
      if (on.schedule) ScheduleInstrument(tracer),
    ];
  }

  /// Sends the spans that wait, at most 5 seconds. Dox runs it after the
  /// open requests are done; the exporter has its own HTTP client, so the
  /// shutdown of other providers can not stop it.
  @override
  Future<void> shutdown() async {
    OtelTracer? tracer = _tracer;
    if (tracer == null) return;
    _stopListening();
    await _close(tracer);
  }

  static Future<void> _close(OtelTracer tracer) async {
    try {
      await tracer.exporter.shutdown();
    } finally {
      tracer.exporter.client.close();
    }
  }

  void _stopListening() {
    OtelTracer? tracer = _tracer;
    if (tracer == null) return;
    ExceptionHandler.removeListener(tracer.recordException);
    for (Instrument instrument in _instruments) {
      instrument.stop();
    }
    _instruments = const <Instrument>[];
    _tracer = null;
  }
}

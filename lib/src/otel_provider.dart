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
import 'otel_request_hook.dart';
import 'otel_tracer.dart';
import 'otlp_encoder.dart';
import 'otlp_protobuf_encoder.dart';
import 'otlp_exporter.dart';
import 'sampler.dart';
import 'span.dart';
import 'span_buffer.dart';
import 'trace_scope.dart';

/// Turns on dox_otel in every isolate. Extend it in `lib/` so the
/// generated container finds it:
/// ```
/// class AppOtelProvider extends OtelProvider {
///   AppOtelProvider() : super(OtelConfig.fromEnv());
/// }
/// ```
/// Each isolate gets its own IDs, buffer, exporter and HTTP client;
/// nothing goes between isolates. When `OtelConfig.enabled` is false, or
/// `sampleRatio` is 0, it adds nothing: no hook, no listener, no zone, no
/// timer. Then an incoming `traceparent` is not passed on either.
class OtelProvider extends DoxProvider implements TracerSource {
  OtelProvider([OtelConfig? config]) : config = config ?? OtelConfig.fromEnv();

  final OtelConfig config;

  OtelTracer? _tracer;

  /// one request hook for the life of the provider: it reads [tracer]
  late final OtelRequestHook _hook = OtelRequestHook(this);

  /// the provider whose hook runs in this isolate
  static OtelProvider? _active;

  /// true when the wrapper of dox_otel is in `DoxRequest.around`
  static bool _put = false;

  /// `DoxRequest.around` has one slot: the wrapper goes in once per
  /// isolate and calls the wrapper that was there before when dox_otel
  /// does nothing for a request
  static void _putAround() {
    if (_put && DoxRequest.around != null) return;
    _put = true;
    RequestAround? previous = DoxRequest.around;
    DoxRequest.around = previous == null
        ? _around
        : (DoxRequest req, RequestHandling handle) =>
              _around(req, (DoxRequest r) => previous(r, handle));
  }

  static FutureOr<void> _around(DoxRequest req, RequestHandling handle) {
    OtelProvider? active = _active;
    return active == null ? handle(req) : active._hook.around(req, handle);
  }

  /// the started instruments of this isolate
  List<Instrument> _instruments = const <Instrument>[];

  /// the tracer of this isolate; null when dox_otel is off
  @override
  OtelTracer? get tracer => _tracer;

  @override
  void setup() {
    // ratio 0: nothing can be sampled, so nothing is set up, the same as
    // off: no hook, no listener (their hooks cost even when unsampled)
    if (!config.enabled || config.sampleRatio == 0) return;
    // a second start in the same isolate (tests): the old one stops and
    // sends what it has, not awaited
    OtelTracer? old = _tracer;
    _stopListening();
    if (old != null) unawaited(_close(old));
    IdGenerator ids = IdGenerator();
    OtelTracer tracer = OtelTracer(
      config: config,
      ids: ids,
      sampler: Sampler(config.sampleRatio, parentBased: config.parentBased),
      exporter: OtlpExporter(
        url: config.tracesUrl,
        headers: config.headers,
        client: DoxHttpClient(timeout: config.exportTimeout),
        encoder: config.protocol == OtlpProtocol.httpJson
            ? OtlpEncoder(serviceName: config.serviceName)
            : OtlpProtobufEncoder(serviceName: config.serviceName),
        buffer: SpanBuffer(
          maxSpans: config.maxQueueSpans,
          maxBytes: config.maxQueueBytes,
        ),
        interval: config.exportInterval,
        batchSize: config.maxBatchSpans,
        timeout: config.exportTimeout,
        minGap: config.minExportGap,
      ),
    );
    _tracer = tracer;
    if (config.instruments.requests) {
      _active = this;
      _putAround();
    }
    ExceptionHandler.listen(tracer.recordException);
    Logger.addContext(logFields);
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

  /// The fields that link a log line to the span of the running request:
  /// `trace_id` and `span_id` in W3C hex, and with
  /// `OtelConfig.datadogLogIds` also `dd.trace_id` and `dd.span_id`.
  /// Null outside a sampled trace, so those lines do not change.
  Map<String, Object?>? logFields() {
    Span? span = TraceScope.current?.span;
    if (span == null) return null;
    return <String, Object?>{
      'trace_id': span.traceId,
      'span_id': span.spanId,
      if (config.datadogLogIds)
        'dd': <String, String>{
          'trace_id': lowDecimal(span.traceId),
          'span_id': lowDecimal(span.spanId),
        },
    };
  }

  /// the low 64 bits of the hex ID [hex] as unsigned decimal text
  static String lowDecimal(String hex) {
    // an int, not BigInt: about 14x faster, and no substring
    int v = 0;
    for (int i = hex.length > 16 ? hex.length - 16 : 0; i < hex.length; i++) {
      int c = hex.codeUnitAt(i);
      v = (v << 4) | (c <= 57 ? c - 48 : (c | 32) - 87);
    }
    if (v >= 0) return v.toString();
    // the top bit is set: divide by 10 as unsigned
    int q = (v >>> 1) ~/ 5;
    return '$q${v - q * 10}';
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
    Logger.removeContext(logFields);
    if (identical(_active, this)) _active = null;
    for (Instrument instrument in _instruments) {
      instrument.stop();
    }
    _instruments = const <Instrument>[];
    _tracer = null;
  }
}

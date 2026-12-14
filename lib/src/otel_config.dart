import 'dart:io';

import 'package:dox_core/dox_core.dart';

import 'key_mask.dart';
import 'otel_header.dart';
import 'url_mask.dart';

/// Which sources make spans. All are on by default.
class OtelInstruments {
  const OtelInstruments({
    this.requests = true,
    this.queries = true,
    this.cache = true,
    this.redis = true,
    this.httpClient = true,
    this.jobs = true,
    this.schedule = true,
    this.views = true,
    this.mail = true,
  });

  /// a SERVER span for each request
  final bool requests;

  /// a CLIENT span for each SQL query of dox_orm
  final bool queries;

  /// a span for each call of dox_cache
  final bool cache;

  /// a CLIENT span for each Redis command of ioredis
  final bool redis;

  /// a CLIENT span for each request of dox_http_client, and the
  /// `traceparent` header on it
  final bool httpClient;

  /// a CONSUMER span for each job of dox_queue
  final bool jobs;

  /// a span for each run of a task of dox_scheduler
  final bool schedule;

  /// a span for each render of dox_view and dox_inertia
  final bool views;

  /// a span for each email of dox_mailer
  final bool mail;
}

/// The wire format of the OTLP/HTTP export.
enum OtlpProtocol {
  /// `http/protobuf`: binary protobuf, `application/x-protobuf` (the
  /// default, as the OpenTelemetry SDKs have it)
  httpProtobuf,

  /// `http/json`: JSON, `application/json`
  httpJson,
}

/// The settings of dox_otel.
/// ```
/// OtelConfig(
///   enabled: true,
///   endpoint: 'http://localhost:4318',
///   ignorePaths: <String>['/health'],
/// )
/// ```
/// [OtelConfig.fromEnv] reads them from `.env`.
class OtelConfig {
  OtelConfig({
    this.enabled = false,
    this.endpoint = 'http://localhost:4318',
    String? tracesEndpoint,
    this.headers = const <OtelHeader>[],
    this.protocol = OtlpProtocol.httpProtobuf,
    String? serviceName,
    this.sampleRatio = 1,
    this.parentBased = true,
    this.ignorePaths = const <String>[],
    this.instruments = const OtelInstruments(),
    this.captureQueryText = true,
    this.hiddenQueryKeys = UrlMask.defaultHiddenKeys,
    this.hiddenKeyPrefixes = KeyMask.defaultPrefixes,
    this.captureExceptionMessage = false,
    this.captureClientAddress = false,
    this.datadogLogIds = false,
    this.maxExceptionMessageLength = 4096,
    this.maxStackTraceLength = 16 * 1024,
    this.maxQueryTextLength = 8 * 1024,
    this.exportInterval = const Duration(seconds: 5),
    this.exportTimeout = const Duration(seconds: 10),
    this.minExportGap = const Duration(milliseconds: 100),
    this.maxBatchSpans = 512,
    this.maxQueueSpans = 2048,
    this.maxQueueBytes = 4 * 1024 * 1024,
  }) : serviceName = serviceName ?? _appName(),
       tracesUrl = _tracesUrl(endpoint, tracesEndpoint) {
    if (!(sampleRatio >= 0 && sampleRatio <= 1)) {
      throw ArgumentError.value(sampleRatio, 'sampleRatio', 'must be 0 to 1');
    }
    _atLeast(maxBatchSpans, 1, 'maxBatchSpans');
    _atLeast(maxQueueSpans, 1, 'maxQueueSpans');
    _atLeast(maxQueueBytes, 1, 'maxQueueBytes');
    _atLeast(maxExceptionMessageLength, 0, 'maxExceptionMessageLength');
    _atLeast(maxStackTraceLength, 0, 'maxStackTraceLength');
    _atLeast(maxQueryTextLength, 0, 'maxQueryTextLength');
    if (exportInterval <= Duration.zero) {
      throw ArgumentError.value(
        exportInterval,
        'exportInterval',
        'must be > 0',
      );
    }
    if (minExportGap.isNegative) {
      throw ArgumentError.value(minExportGap, 'minExportGap', 'negative');
    }
    // 0 is "no timeout" for the HTTP client
    if (exportTimeout <= Duration.zero) {
      throw ArgumentError.value(exportTimeout, 'exportTimeout', 'must be > 0');
    }
  }

  static void _atLeast(int value, int min, String name) {
    if (value < min) {
      throw ArgumentError.value(value, name, 'must be $min or more');
    }
  }

  /// The settings from these `.env` keys (a key that is not set, or is
  /// empty, gives the default):
  /// - `OTEL_ENABLED`: `true` turns dox_otel on.
  /// - `OTEL_EXPORTER_OTLP_ENDPOINT`: the base URL of the receiver.
  ///   `/v1/traces` is added to it.
  /// - `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT`: the full URL of the traces,
  ///   used as it is. It wins over the base URL.
  /// - `OTEL_EXPORTER_OTLP_HEADERS` and
  ///   `OTEL_EXPORTER_OTLP_TRACES_HEADERS`: `key1=value1,key2=value2`.
  ///   A key of the second wins.
  /// - `OTEL_SERVICE_NAME`: the `service.name`. Default: `APP_NAME`.
  /// - `OTEL_SAMPLE_RATIO`: from 0 to 1.
  /// - `OTEL_EXPORTER_OTLP_TRACES_PROTOCOL`, then
  ///   `OTEL_EXPORTER_OTLP_PROTOCOL`: `http/protobuf` (default) or
  ///   `http/json`.
  /// - `OTEL_SDK_DISABLED`: `true` (any case) turns dox_otel off, whatever
  ///   `OTEL_ENABLED` says.
  /// - `OTEL_TRACES_SAMPLER` and `OTEL_TRACES_SAMPLER_ARG`: the standard
  ///   samplers (see [samplerFrom]). When `OTEL_TRACES_SAMPLER` is set,
  ///   it wins over `OTEL_SAMPLE_RATIO`.
  ///
  /// A value that is not valid is ignored, with one line on [warnings]
  /// (stderr by default). [env] reads the keys: the environment, then
  /// `.env`. Every other setting comes from the arguments, with the
  /// defaults of the constructor.
  factory OtelConfig.fromEnv({
    EnvReader? env,
    StringSink? warnings,
    List<String> ignorePaths = const <String>[],
    OtelInstruments instruments = const OtelInstruments(),
    bool captureQueryText = true,
    List<String> hiddenQueryKeys = UrlMask.defaultHiddenKeys,
    List<String> hiddenKeyPrefixes = KeyMask.defaultPrefixes,
    bool captureExceptionMessage = false,
    bool captureClientAddress = false,
    bool datadogLogIds = false,
    int maxExceptionMessageLength = 4096,
    int maxStackTraceLength = 16 * 1024,
    int maxQueryTextLength = 8 * 1024,
    Duration exportInterval = const Duration(seconds: 5),
    Duration exportTimeout = const Duration(seconds: 10),
    Duration minExportGap = const Duration(milliseconds: 100),
    int maxBatchSpans = 512,
    int maxQueueSpans = 2048,
    int maxQueueBytes = 4 * 1024 * 1024,
  }) {
    EnvReader read = env ?? EnvReader();
    StringSink warn = warnings ?? stderr;
    bool enabled = read.boolean('OTEL_ENABLED') ?? false;
    if (_sdkDisabled(read, warn)) enabled = false;
    double ownRatio = read.decimal('OTEL_SAMPLE_RATIO') ?? 1.0;
    (double, bool) sampler = samplerFrom(
      read.raw('OTEL_TRACES_SAMPLER'),
      read.raw('OTEL_TRACES_SAMPLER_ARG'),
      fallbackRatio: ownRatio,
      warnings: warn,
    );
    return OtelConfig(
      enabled: enabled,
      endpoint:
          read.raw('OTEL_EXPORTER_OTLP_ENDPOINT') ?? 'http://localhost:4318',
      tracesEndpoint: read.raw('OTEL_EXPORTER_OTLP_TRACES_ENDPOINT'),
      headers: mergeHeaders(
        parseHeaders(read.raw('OTEL_EXPORTER_OTLP_HEADERS') ?? ''),
        parseHeaders(read.raw('OTEL_EXPORTER_OTLP_TRACES_HEADERS') ?? ''),
      ),
      serviceName: read.raw('OTEL_SERVICE_NAME'),
      protocol: protocolFrom(
        read.raw('OTEL_EXPORTER_OTLP_TRACES_PROTOCOL') ??
            read.raw('OTEL_EXPORTER_OTLP_PROTOCOL'),
        warn,
      ),
      sampleRatio: sampler.$1,
      parentBased: sampler.$2,
      ignorePaths: ignorePaths,
      instruments: instruments,
      captureQueryText: captureQueryText,
      hiddenQueryKeys: hiddenQueryKeys,
      hiddenKeyPrefixes: hiddenKeyPrefixes,
      captureExceptionMessage: captureExceptionMessage,
      captureClientAddress: captureClientAddress,
      datadogLogIds: datadogLogIds,
      maxExceptionMessageLength: maxExceptionMessageLength,
      maxStackTraceLength: maxStackTraceLength,
      maxQueryTextLength: maxQueryTextLength,
      exportInterval: exportInterval,
      exportTimeout: exportTimeout,
      minExportGap: minExportGap,
      maxBatchSpans: maxBatchSpans,
      maxQueueSpans: maxQueueSpans,
      maxQueueBytes: maxQueueBytes,
    );
  }

  /// The protocol of `OTEL_EXPORTER_OTLP_TRACES_PROTOCOL` (or, when it is
  /// not set, `OTEL_EXPORTER_OTLP_PROTOCOL`): `http/protobuf` or
  /// `http/json`. `grpc` (not supported) or another value gets one
  /// warning and the default.
  static OtlpProtocol protocolFrom(String? value, [StringSink? warnings]) {
    switch (value) {
      case null:
      case 'http/protobuf':
        return OtlpProtocol.httpProtobuf;
      case 'http/json':
        return OtlpProtocol.httpJson;
    }
    _warn(
      warnings ?? stderr,
      'OTLP protocol $value is not supported; http/protobuf',
    );
    return OtlpProtocol.httpProtobuf;
  }

  /// `OTEL_SDK_DISABLED`: only `true` (any case) is true; another value
  /// that is not `false` gets a warning (the SDK environment spec)
  static bool _sdkDisabled(EnvReader read, StringSink warn) {
    String? value = read.raw('OTEL_SDK_DISABLED');
    if (value == null) return false;
    String lower = value.toLowerCase();
    if (lower == 'true') return true;
    if (lower != 'false') {
      _warn(warn, 'OTEL_SDK_DISABLED=$value is not true or false; false');
    }
    return false;
  }

  /// The (ratio, parentBased) of a standard sampler name [name] and its
  /// argument [arg] (`OTEL_TRACES_SAMPLER`, `OTEL_TRACES_SAMPLER_ARG`):
  /// - `always_on`: ratio 1, the parent is not read.
  /// - `always_off`: ratio 0 (dox_otel then sets up nothing).
  /// - `traceidratio`: ratio [arg], the parent is not read.
  /// - `parentbased_always_on`: ratio 1, a parent decides.
  /// - `parentbased_always_off`: ratio 0 (dox_otel then sets up nothing,
  ///   also for a sampled parent).
  /// - `parentbased_traceidratio`: ratio [arg], a parent decides.
  ///
  /// [arg] is a number from 0 to 1; unset is 1.0, and a bad value gets a
  /// warning and 1.0. No [name] gives [fallbackRatio] with a parent that
  /// decides. Another name (eg. `jaeger_remote`, `xray`) gets a warning
  /// and the same.
  static (double, bool) samplerFrom(
    String? name,
    String? arg, {
    double fallbackRatio = 1.0,
    StringSink? warnings,
  }) {
    StringSink warn = warnings ?? stderr;
    if (name == null) return (fallbackRatio, true);
    double ratio() {
      if (arg == null) return 1.0;
      double? value = double.tryParse(arg);
      if (value == null || !(value >= 0 && value <= 1)) {
        _warn(
          warn,
          'OTEL_TRACES_SAMPLER_ARG=$arg is not a number from 0 to 1; 1.0',
        );
        return 1.0;
      }
      return value;
    }

    switch (name.toLowerCase()) {
      case 'always_on':
        return (1.0, false);
      case 'always_off':
        return (0.0, false);
      case 'traceidratio':
        return (ratio(), false);
      case 'parentbased_always_on':
        return (1.0, true);
      case 'parentbased_always_off':
        return (0.0, true);
      case 'parentbased_traceidratio':
        return (ratio(), true);
    }
    _warn(warn, 'OTEL_TRACES_SAMPLER=$name is not supported; the default');
    return (fallbackRatio, true);
  }

  static void _warn(StringSink warn, String line) {
    try {
      warn.writeln('[dox_otel] $line');
    } catch (_) {
      // stderr closed
    }
  }

  /// Off by default. When it is off, dox_otel adds nothing to the app:
  /// no middleware, no listener, no zone, no timer.
  final bool enabled;

  /// the base URL of the OTLP/HTTP receiver
  final String endpoint;

  /// where the spans go: [endpoint] with `/v1/traces`, or the
  /// `tracesEndpoint` as it is
  final Uri tracesUrl;

  /// the wire format of the export; `http/protobuf` by default
  final OtlpProtocol protocol;

  /// headers of each export request, eg. an API key
  final List<OtelHeader> headers;

  /// the `service.name` of the spans
  final String serviceName;

  /// From 0 (no trace) to 1 (every trace): the part of the new traces
  /// that is sampled. A trace with a sampled `traceparent` parent is
  /// sampled too, but a ratio of 0 samples nothing at all.
  final double sampleRatio;

  /// True (the default): a request with a valid `traceparent` keeps the
  /// sample decision of the caller. False (`always_on`, `traceidratio`):
  /// the ratio decides from the trace ID, also under a caller.
  final bool parentBased;

  /// Requests to these paths (and the paths under them) make no trace,
  /// eg. a health check.
  final List<String> ignorePaths;

  final OtelInstruments instruments;

  /// Send the SQL text of the queries. Their values are never sent.
  final bool captureQueryText;

  /// query fields whose values are sent as `REDACTED`, any case
  final List<String> hiddenQueryKeys;

  /// Cache keys with one of these parts (the sessions of the `cache`
  /// session driver, the `RateLimit` counters, the login throttle of
  /// dox_auth) are sent as the part and `REDACTED`. Redis spans send no
  /// key at all.
  final List<String> hiddenKeyPrefixes;

  /// Send the text of an error as `exception.message`. Off by default:
  /// the text of a database error can hold the values of a row. The
  /// type of the error is always sent.
  final bool captureExceptionMessage;

  /// Send the IP address of the client as `client.address`. Off by
  /// default: the server must build the address of the socket for it,
  /// which costs a few microseconds per request, and an IP address is
  /// personal data.
  final bool captureClientAddress;

  /// Also add `dd.trace_id` and `dd.span_id` to each log line of a
  /// sampled request: the low 64 bits of the IDs as decimal text, the
  /// format that Datadog uses to link a log to its trace. Off by default.
  /// `trace_id` and `span_id` (W3C hex) are always added.
  final bool datadogLogIds;

  /// the most characters of `exception.message`; the rest is cut
  final int maxExceptionMessageLength;

  /// the most characters of `exception.stacktrace`; the rest is cut
  final int maxStackTraceLength;

  /// the most characters of `db.query.text`; the rest is cut
  final int maxQueryTextLength;

  /// how long finished spans wait before they are sent
  final Duration exportInterval;

  /// the time limit of one export request
  final Duration exportTimeout;

  /// The shortest time between the starts of two export requests of one
  /// isolate. It caps the export work on the isolate that serves
  /// requests; when spans come faster, the full buffer drops the new
  /// spans and counts them. Default: 100 ms. Zero: no cap.
  final Duration minExportGap;

  /// the most spans in one export request
  final int maxBatchSpans;

  /// the most spans that wait in each isolate; then new spans are dropped
  final int maxQueueSpans;

  /// the most bytes of encoded spans that wait in each isolate
  final int maxQueueBytes;

  static String _appName() => Env.get<String?>('APP_NAME') ?? 'unknown_service';

  static Uri _tracesUrl(String endpoint, String? tracesEndpoint) {
    if (tracesEndpoint != null) {
      Uri url = Uri.parse(tracesEndpoint);
      return url.path.isEmpty ? url.replace(path: '/') : url;
    }
    String base = endpoint.endsWith('/') ? endpoint : '$endpoint/';
    return Uri.parse(base).resolve('v1/traces');
  }

  /// `key1=value1,key2=value2` as a map. A value may hold `=` and
  /// spaces; percent-encoded text is decoded.
  static List<OtelHeader> parseHeaders(String text) {
    List<OtelHeader> out = <OtelHeader>[];
    for (String pair in text.split(',')) {
      int eq = pair.indexOf('=');
      if (eq <= 0) continue;
      String key = _decode(pair.substring(0, eq).trim());
      String value = _decode(pair.substring(eq + 1).trim());
      if (key.isNotEmpty) out.add(OtelHeader(key, value));
    }
    return out;
  }

  /// [base] and [more]; a header of [more] wins over one of [base] with
  /// the same name, in any case
  static List<OtelHeader> mergeHeaders(
    List<OtelHeader> base,
    List<OtelHeader> more,
  ) {
    Set<String> names = <String>{
      for (OtelHeader h in more) h.name.toLowerCase(),
    };
    return <OtelHeader>[
      for (OtelHeader h in base)
        if (!names.contains(h.name.toLowerCase())) h,
      ...more,
    ];
  }

  static String _decode(String text) {
    try {
      return Uri.decodeComponent(text);
    } catch (_) {
      return text;
    }
  }
}

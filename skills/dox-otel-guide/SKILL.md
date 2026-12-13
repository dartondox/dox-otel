---
name: dox-otel-guide
description: Use when you add or set up dox_otel, the OpenTelemetry traces of a Dox (Dart) app, its config, .env keys, instruments, sample ratio, hidden values or the OTLP endpoint of a Collector, Sentry or Datadog.
---

# Dox otel

`dox_otel` changes the events of a Dox app into OpenTelemetry traces: requests, SQL queries, cache calls, Redis commands, HTTP client requests, jobs, scheduled tasks, view renders, emails and notifications. It sends them with OTLP over HTTP, as binary protobuf by default (`OtelConfig.protocol`, `OTEL_EXPORTER_OTLP_PROTOCOL`), or as JSON with `OtlpProtocol.httpJson`. It sends traces only.

## Set up

```bash
dart pub add dox_otel
```

Add the config in `lib/config/otel.dart`:

```dart
OtelConfig otelConfig = OtelConfig.fromEnv(
  ignorePaths: <String>['/health'],
);
```

Add a provider in `lib/`, then run `dart run build_runner build`:

```dart
class AppOtelProvider extends OtelProvider {
  AppOtelProvider() : super(otelConfig);
}
```

Set the keys in `.env`:

```bash
OTEL_ENABLED=true
OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:4318
```

## Rules

- `enabled` is false by default. When it is off, `dox_otel` adds nothing.
- `OtelConfig.fromEnv()` reads `OTEL_ENABLED`, `OTEL_EXPORTER_OTLP_ENDPOINT`, `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT`, `OTEL_EXPORTER_OTLP_HEADERS`, `OTEL_EXPORTER_OTLP_TRACES_HEADERS`, `OTEL_SERVICE_NAME`, `OTEL_SAMPLE_RATIO`, `OTEL_SDK_DISABLED`, `OTEL_TRACES_SAMPLER` and `OTEL_TRACES_SAMPLER_ARG`. `OTEL_SDK_DISABLED=true` always turns `dox_otel` off. `OTEL_TRACES_SAMPLER` has priority over `OTEL_SAMPLE_RATIO`.
- `fromEnv()` has a parameter for each field that has no `.env` key, with the same default as the `OtelConfig()` constructor.
- `endpoint` is the base URL: `dox_otel` adds `/v1/traces`. `tracesEndpoint` is the full URL, used as it is.
- Headers are a list of `OtelHeader(name, value)`, not a map.
- Do not write your own hooks for the instrumented packages. The provider connects all instruments. Turn one off with `OtelInstruments`, for example `OtelInstruments(redis: false)`.
- Child spans (queries, cache, Redis, HTTP client, views, mail) are made only in a sampled request, job run or task run.
- `sampleRatio` is from 0 to 1. A ratio of 0 sends nothing and adds no hook and no listener, the same as off. Then an incoming `traceparent` is not passed on. A request with a valid `traceparent` header uses the sample decision of the caller. The decision for a new trace comes from its trace ID (the last 56 bits), as in OpenTelemetry probability sampling.
- Put health check paths in `ignorePaths`.
- `dox_otel` sends no body, no cookie, no session data and no SQL value. Only `SELECT`, `INSERT`, `UPDATE`, `DELETE` and `WITH` statements send text, and only when each part is on the fixed list. Else `dox.db.query.text_withheld` is true. The SQL text of the query builder is sent, with each number as `?`. A list that you give to `hiddenQueryKeys` or `hiddenKeyPrefixes` replaces the default list. To add a name, give `<String>[...UrlMask.defaultHiddenKeys, 'my_key']` or `<String>[...KeyMask.defaultPrefixes, 'my_part:']`.
- The text of an error is sent only when `captureExceptionMessage` is true.
- The export is the main cost when `dox_otel` is on. For a busy app, set `sampleRatio` lower.
- `minExportGap` (default 100 milliseconds) is the minimum time between two export requests of one isolate.
- The export has a maximum rate. Each isolate sends a maximum of `maxBatchSpans` spans in each `minExportGap`. With the default values, this is approximately 5,000 spans each second for each isolate. On a busy app, set `sampleRatio` low enough to keep the sampled spans below this rate, for example 0.01 to 0.1. Then monitor the number of dropped spans on stderr.
- When the buffer is full, `dox_otel` drops the new span and counts it. This is the same rule as the OpenTelemetry SDKs.
- If the buffer is full when a sampled request starts, the request makes no spans. It continues to send `traceparent` with the same trace ID and the sampled flag.
- Each isolate has its own buffer and exporter. A failed export never stops a request. It writes a maximum of one line each minute to stderr.
- `dox_otel` needs `dox_http_client` 0.0.8 or later, and the `dox_core` version that has `DoxRequest.around`.

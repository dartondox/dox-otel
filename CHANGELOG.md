## Unreleased

- Fix: on SQLite, a double-quoted token is sent as a name only where the query builder of `dox_orm` writes a name. SQLite reads `"abc"` as a text when no column has that name. So in any other place (`api_token = "abc"`, `WHERE "secret" = email`, `IN ("abc")`, `max("a", b)`) `dox_otel` sends no SQL text, only the verb and `dox.db.query.text_withheld`. The SQL of the query builder keeps its text. A test runs the real query builder on SQLite. Three places stay open: the list after `SELECT`, the list after `ORDER BY` or `GROUP BY`, and the name after `AS`. The unqualified `whereColumn('a', 'b')` is withheld.

## 0.0.1

First version.

- New: `OtelProvider` and `OtelConfig`. `dox_otel` changes the events of a Dox app into OpenTelemetry traces. It sends them with OTLP over HTTP, as binary protobuf (`http/protobuf`, the default) or as JSON (`http/json`). `OtelConfig.protocol`, `OTEL_EXPORTER_OTLP_TRACES_PROTOCOL` and `OTEL_EXPORTER_OTLP_PROTOCOL` set the format. It sends traces only: no logs and no metrics.
- New: `dox_otel` is off by default. When it is off, it adds no middleware, no listener, no zone and no timer.
- New: `OtelConfig.fromEnv()` reads `OTEL_ENABLED`, `OTEL_EXPORTER_OTLP_ENDPOINT`, `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT`, `OTEL_EXPORTER_OTLP_HEADERS`, `OTEL_EXPORTER_OTLP_TRACES_HEADERS`, `OTEL_SERVICE_NAME` and `OTEL_SAMPLE_RATIO`, and the standard keys `OTEL_SDK_DISABLED`, `OTEL_TRACES_SAMPLER` and `OTEL_TRACES_SAMPLER_ARG`. A standard key has priority over the key of `dox_otel`. It has a parameter for each other field.
- New: a SERVER span for each request, with the HTTP server attributes. `client.address` is sent only when `captureClientAddress` is true.
- New: a CLIENT span for each SQL query of `dox_orm`, each Redis command of `ioredis` and each request of `dox_http_client`.
- New: an INTERNAL span for each call of `dox_cache`, each render of `dox_view` and `dox_inertia`, and each email and notification of `dox_mailer`.
- New: a CONSUMER span for each job run of `dox_queue`, and an INTERNAL span for each task run of `dox_scheduler`. Each run starts a new trace.
- New: an error adds an `exception` event to the span and sets the status to ERROR.
- New: W3C trace context. A request continues a valid `traceparent` header. A call with `dox_http_client` sends `traceparent` and the `tracestate` of the caller. Needs `dox_http_client` 0.0.8.
- New: `sampleRatio` and `ignorePaths`. A ratio of 0 sends nothing and adds no hook and no listener, the same as off. A trace with a caller uses the sample decision of the caller. The decision for a new trace comes from its trace ID, as in OpenTelemetry probability sampling.
- New: secrets stay in the app. `dox_otel` sends no body, no cookie, no session data and no SQL value. The SQL text is sent only for a `SELECT`, `INSERT`, `UPDATE`, `DELETE` or `WITH` statement, and only if each part of it is on a fixed list (names, the quoted names of the query builder, placeholders, numbers as `?`, plain operators). Else the span has `dox.db.query.text_withheld`. Secret query values in URLs and the secret part of cache keys become `REDACTED`. `exception.message` is sent only when `captureExceptionMessage` is on.
- New: the export sends batches from a buffer in each isolate. Each span is encoded when it ends, and the buffer keeps only its bytes. The buffer has a limit for spans and for encoded bytes. When the buffer is full, the new span is dropped and counted, before it is encoded, as in the OpenTelemetry SDKs. A request that starts with a full buffer makes no spans. It sends `traceparent` with the same trace ID, a new span ID and the sampled flag. A full buffer starts an export at once, as a full batch does. A failed export is sent again after 408, 429, 502, 503, 504 and after no answer. The export does not follow a redirect. The shutdown sends the spans that remain and waits a maximum of 5 seconds.
- New: `OtelInstruments` turns each source of spans on or off.
- New: `minExportGap` (default 100 milliseconds) limits the export requests of each isolate. `captureClientAddress` (default off) sends `client.address`.
- New: requests use `DoxRequest.around` of `dox_core`, not a global middleware. A sync request stays sync.

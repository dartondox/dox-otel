## Unreleased

- First version, in development.
- New: `Span`, `SpanKind`, `SpanStatus`, `SpanEvent` and `Attribute` (string, int, bool and double values).
- New: `IdGenerator` makes trace IDs and span IDs as lower case hex. An ID is never all zeros.
- New: `TraceContext` reads and writes the W3C `traceparent` header. A header that is not valid gives no parent.
- New: `Sampler`. A ratio of 0 samples no trace. A trace with a parent keeps the decision of the parent.
- New: `OtlpEncoder` writes spans as the JSON body of an OTLP/HTTP export request, straight to bytes. The body has `service.name` and the `telemetry.sdk.*` values. A NaN or an infinite double is sent as text, as the protobuf JSON mapping tells.
- New: `SpanBuffer` keeps the finished spans of one isolate, with a limit for the number of spans and for the bytes. When it is full, the oldest spans go and `dropped` counts them.
- New: `OtlpExporter` sends the spans in batches with `dox_http_client`, from the root zone. It sends again after 408, 429, 502, 503, 504 and after no answer. It drops the batch after other statuses. It writes a maximum of one error line each minute. `shutdown()` sends what is left and waits a maximum of 5 seconds.
- New: `OtelConfig` and `OtelInstruments`. `OtelConfig.fromEnv()` reads `OTEL_ENABLED`, `OTEL_EXPORTER_OTLP_ENDPOINT`, `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT`, `OTEL_EXPORTER_OTLP_HEADERS`, `OTEL_EXPORTER_OTLP_TRACES_HEADERS`, `OTEL_SERVICE_NAME` and `OTEL_SAMPLE_RATIO`.
- New: `OtelProvider`. When `enabled` is false, it adds no middleware, no listener, no zone and no timer. On shutdown, it sends the spans that wait.
- New: a global middleware makes a SERVER span for each sampled request, with the HTTP server attributes. It continues a valid `traceparent` header. It runs the request in a zone with a `TraceScope`. A request that is not sampled keeps only the trace context. A request to an ignored path gets no zone.
- New: an error that Dox reports adds an `exception` event to the span of the request and sets the status to ERROR.
- New: `UrlMask` sends the values of secret query fields as `REDACTED`.
- New: `maxExceptionMessageLength` and `maxStackTraceLength` cut the text of an `exception` event. `KeyMask` hides the secret part of cache and Redis keys (`hiddenKeyPrefixes`).
- New: a CLIENT span for each SQL query of dox_orm, with `db.system.name`, `db.namespace`, `db.operation.name`, `db.collection.name` and `db.query.text`. The values of a query are never sent. Literals in raw SQL are sent as `?`. `maxQueryTextLength` cuts the SQL text.
- New: an INTERNAL span for each call of dox_cache (`cache hit`, `cache set`, ...), with the key in `dox.cache.key`. The value is never sent.
- New: a CLIENT span for each Redis command of ioredis, with the command name only. No key and no value is sent.
- New: a CLIENT span for each request of dox_http_client, with the URL in `url.full` (no user info, no fragment, secret query values hidden). A 4xx, a 5xx or no answer sets the status to ERROR. The export request makes no span.

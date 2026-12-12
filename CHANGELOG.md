## Unreleased

- First version, in development.
- New: `Span`, `SpanKind`, `SpanStatus`, `SpanEvent` and `Attribute` (string, int, bool and double values).
- New: `IdGenerator` makes trace IDs and span IDs as lower case hex. An ID is never all zeros.
- New: `TraceContext` reads and writes the W3C `traceparent` header. A header that is not valid gives no parent.
- New: `Sampler`. A ratio of 0 samples no trace. A trace with a parent keeps the decision of the parent.
- New: `OtlpEncoder` writes spans as the JSON body of an OTLP/HTTP export request, straight to bytes. The body has `service.name` and the `telemetry.sdk.*` values. A NaN or an infinite double is sent as text, as the protobuf JSON mapping tells.
- New: `SpanBuffer` keeps the finished spans of one isolate, with a limit for the number of spans and for the bytes. When it is full, the oldest spans go and `dropped` counts them.
- New: `OtlpExporter` sends the spans in batches with `dox_http_client`, from the root zone. It sends again after 408, 429, 502, 503, 504 and after no answer. It drops the batch after other statuses. It writes a maximum of one error line each minute. `shutdown()` sends what is left and waits a maximum of 5 seconds.

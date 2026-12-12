## Unreleased

- First version, in development.
- New: `Span`, `SpanKind`, `SpanStatus`, `SpanEvent` and `Attribute` (string, int, bool and double values).
- New: `IdGenerator` makes trace IDs and span IDs as lower case hex. An ID is never all zeros.
- New: `TraceContext` reads and writes the W3C `traceparent` header. A header that is not valid gives no parent.
- New: `Sampler`. A ratio of 0 samples no trace. A trace with a parent keeps the decision of the parent.

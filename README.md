# dox_otel

OpenTelemetry traces for [Dox](https://dartondox.dev) apps. `dox_otel` changes the events of a Dox app into the spans of OpenTelemetry traces. The events are requests, SQL queries, cache calls, Redis commands, outgoing HTTP requests, jobs, scheduled tasks, page renders and emails. `dox_otel` sends the spans with OTLP over HTTP, as binary protobuf (`http/protobuf`, the default) or as JSON (`http/json`).

One exporter sends to each receiver that accepts OTLP over HTTP: an OpenTelemetry Collector, Grafana, Sentry or Datadog.

This version sends traces only. It sends no logs and no metrics.

## Install

```bash
dart pub add dox_otel
```

`dox_otel` is off by default. Thus the steps below change nothing in the app until you set `OTEL_ENABLED=true`.

Add a config file, `lib/config/otel.dart`. `OtelConfig.fromEnv()` reads the `.env` keys of the table below.

```dart
import 'package:dox_otel/dox_otel.dart';

OtelConfig otelConfig = OtelConfig.fromEnv(
  ignorePaths: <String>['/health'],
);
```

Add a provider in `lib/`. Dox finds it. Run `dart run build_runner build` after you add it.

```dart
import 'package:dox_otel/dox_otel.dart';
import 'package:my_app/config/otel.dart';

class AppOtelProvider extends OtelProvider {
  AppOtelProvider() : super(otelConfig);
}
```

Set the keys in `.env`:

```bash
OTEL_ENABLED=true
OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:4318
OTEL_SERVICE_NAME=my-app
```

The provider starts `dox_otel` in each isolate of the web server. It also starts it in each other process that starts the providers of the app.

### The `.env` keys

`OtelConfig.fromEnv()` reads these keys. A key that is not set, or is empty, gives the default.

| Key | Default | What it does |
| --- | --- | --- |
| `OTEL_ENABLED` | `false` | `true` turns `dox_otel` on. |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | `http://localhost:4318` | The base URL of the receiver. `dox_otel` adds `/v1/traces` to it. |
| `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` | not set | The full URL for the traces. `dox_otel` uses it as it is. It has priority over the base URL. |
| `OTEL_EXPORTER_OTLP_HEADERS` | none | The headers of each export request: `key1=value1,key2=value2`. A value can contain `=` and spaces. Percent-encoded text is decoded. |
| `OTEL_EXPORTER_OTLP_TRACES_HEADERS` | none | More headers, in the same form. A header of this key has priority over a header of `OTEL_EXPORTER_OTLP_HEADERS` with the same name. |
| `OTEL_EXPORTER_OTLP_PROTOCOL` | `http/protobuf` | The wire format: `http/protobuf` or `http/json`. `grpc` and other values write a warning, and `dox_otel` uses `http/protobuf`. |
| `OTEL_EXPORTER_OTLP_TRACES_PROTOCOL` | not set | The wire format for the traces. It has priority over `OTEL_EXPORTER_OTLP_PROTOCOL`. |
| `OTEL_SERVICE_NAME` | `APP_NAME`, then `unknown_service` | The `service.name` of the spans. |
| `OTEL_SAMPLE_RATIO` | `1` | The part of the new traces that is sampled, from 0 to 1. |
| `OTEL_SDK_DISABLED` | `false` | `true` (in any letter case) turns `dox_otel` off. It has priority over `OTEL_ENABLED`. Other values are false, and a value that is not `false` writes a warning. |
| `OTEL_TRACES_SAMPLER` | not set | A standard sampler name. Refer to the table below. When it is set, it has priority over `OTEL_SAMPLE_RATIO`. |
| `OTEL_TRACES_SAMPLER_ARG` | `1.0` | The ratio of `traceidratio` and `parentbased_traceidratio`, from 0 to 1. A value that is not valid writes a warning, and `dox_otel` uses `1.0`. |

| `OTEL_TRACES_SAMPLER` | `sampleRatio` | A caller decides |
| --- | --- | --- |
| `always_on` | 1 | no |
| `always_off` | 0 | no |
| `traceidratio` | `OTEL_TRACES_SAMPLER_ARG` | no |
| `parentbased_always_on` | 1 | yes |
| `parentbased_always_off` | 0 | yes |
| `parentbased_traceidratio` | `OTEL_TRACES_SAMPLER_ARG` | yes |

Another name, for example `jaeger_remote` or `xray`, writes one warning line, and `dox_otel` uses `OTEL_SAMPLE_RATIO` with a caller that decides. A ratio of 0 sets up nothing (refer to [Sample ratio](#sample-ratio)). Thus `parentbased_always_off` drops also a trace whose caller is sampled. This is different from the OpenTelemetry SDKs.

`OtelConfig.fromEnv()` also has a parameter for each field that has no `.env` key, for example `ignorePaths`, `instruments` and `exportInterval`. Each parameter has the same default as in the `OtelConfig()` constructor.

## On and off

`dox_otel` makes spans only when `OtelConfig.enabled` is true. The default is false.

When `dox_otel` is off, it adds nothing to the app: no middleware, no listener, no zone and no timer.

## Config

`OtelConfig` has these fields. A number that is out of range gives an `ArgumentError` when the app starts.

| Field | Type | Default | What it does |
| --- | --- | --- | --- |
| `enabled` | `bool` | `false` | Turns `dox_otel` on. |
| `endpoint` | `String` | `http://localhost:4318` | The base URL of the receiver. The spans go to `<endpoint>/v1/traces`. |
| `tracesEndpoint` | `String?` | `null` | The full URL for the traces, used as it is. It has priority over `endpoint`. |
| `headers` | `List<OtelHeader>` | none | The headers of each export request, for example an API key. |
| `protocol` | `OtlpProtocol` | `httpProtobuf` | The wire format of the export: `OtlpProtocol.httpProtobuf` (`application/x-protobuf`) or `OtlpProtocol.httpJson` (`application/json`). |
| `serviceName` | `String?` | `APP_NAME`, then `unknown_service` | The `service.name` of the spans. |
| `sampleRatio` | `double` | `1` | The part of the new traces that is sampled, from 0 to 1. Refer to [Sample ratio](#sample-ratio). |
| `parentBased` | `bool` | `true` | A request with a valid `traceparent` header uses the decision of the caller. If it is false, the trace ID gives the decision also for that request. |
| `ignorePaths` | `List<String>` | none | Requests to these paths, and to the paths below them, make no trace. `//` in a path is read as one `/`. |
| `instruments` | `OtelInstruments` | all on | The sources that make spans. |
| `captureQueryText` | `bool` | `true` | Sends the SQL text of each query as `db.query.text`, if the text is safe (refer to [What is never sent](#what-is-never-sent)). The values of a query are never sent. |
| `hiddenQueryKeys` | `List<String>` | `UrlMask.defaultHiddenKeys` | The query fields of a URL whose values are sent as `REDACTED`. The case of the letters is ignored. |
| `hiddenKeyPrefixes` | `List<String>` | `session:`, `rate_limit:`, `auth:throttle:` | A cache key with one of these parts is sent up to the end of the part, then `REDACTED`. |
| `captureExceptionMessage` | `bool` | `false` | Sends the text of an error as `exception.message`. |
| `captureClientAddress` | `bool` | `false` | Sends the IP address of the client as `client.address`. It is off because the address costs some microseconds for each request, and an IP address is personal data. |
| `maxExceptionMessageLength` | `int` | `4096` | The maximum number of characters of `exception.message`. The remaining text is cut. |
| `maxStackTraceLength` | `int` | `16384` | The maximum number of characters of `exception.stacktrace`. |
| `maxQueryTextLength` | `int` | `8192` | The maximum number of characters of `db.query.text`. |
| `exportInterval` | `Duration` | 5 seconds | The time that finished spans stay in memory before `dox_otel` sends them. It must be more than 0. |
| `exportTimeout` | `Duration` | 10 seconds | The time limit of one export request. It must be more than 0. |
| `minExportGap` | `Duration` | 100 milliseconds | The minimum time between the start of two export requests of one isolate. It limits the export work on the isolate that serves requests. When spans come faster, the buffer becomes full and drops the new spans. Set it to zero for no limit. |
| `maxBatchSpans` | `int` | `512` | The maximum number of spans in one export request. |
| `maxQueueSpans` | `int` | `2048` | The maximum number of spans in the buffer of each isolate. |
| `maxQueueBytes` | `int` | `4194304` (4 MiB) | The maximum number of bytes of encoded spans in the buffer of each isolate. |

An example with the constructor:

```dart
OtelConfig otelConfig = OtelConfig(
  enabled: env.otelEnabled,
  endpoint: env.otelEndpoint,
  headers: <OtelHeader>[OtelHeader('x-api-key', env.otelApiKey)],
  sampleRatio: 0.1,
  ignorePaths: <String>['/health'],
  instruments: const OtelInstruments(redis: false),
);
```

### `OtelInstruments`

Each field of `OtelInstruments` turns one source of spans on or off. All fields are `bool`, and the default of each is `true`.

| Field | The spans that it turns on |
| --- | --- |
| `requests` | A SERVER span for each request. |
| `queries` | A CLIENT span for each SQL query of `dox_orm`. |
| `cache` | A span for each call of `dox_cache`. |
| `redis` | A CLIENT span for each Redis command of `ioredis`. |
| `httpClient` | A CLIENT span for each request of `dox_http_client`, and the `traceparent` header on that request. |
| `jobs` | A CONSUMER span for each run of a job of `dox_queue`. |
| `schedule` | A span for each run of a task of `dox_scheduler`. |
| `views` | A span for each render of `dox_view` and `dox_inertia`. |
| `mail` | A span for each email and each notification of `dox_mailer`. |

A request, a job run and a task run each start a trace. The other sources make child spans, and only in a sampled trace. Thus, when `requests` is false, a query in a request makes no span.

## What you get

| Source | Span kind | Span name | Attributes |
| --- | --- | --- | --- |
| Request | SERVER | `{method} {route}`, for example `GET /users/{id}` | `http.request.method`, `url.path`, `url.query`, `url.scheme`, `http.route`, `http.response.status_code`, `user_agent.original`, and `client.address` when `captureClientAddress` is true |
| SQL query (`dox_orm`) | CLIENT | `{operation} {table}`, for example `SELECT users` | `db.system.name`, `db.namespace`, `db.operation.name`, `db.collection.name`, `db.query.text`, or `dox.db.query.text_withheld` |
| Cache call (`dox_cache`) | INTERNAL | `cache hit`, `cache missed`, `cache set`, `cache forget`, `cache flush` | `dox.cache.key` |
| Redis command (`ioredis`) | CLIENT | The command name, for example `GET` | `db.system.name` (`redis`), `db.operation.name` |
| HTTP client request (`dox_http_client`) | CLIENT | The method, for example `POST` | `http.request.method`, `server.address`, `server.port`, `url.full`, `http.response.status_code` |
| Job run (`dox_queue`) | CONSUMER | `process {queue}` | `messaging.system.name` (`dox_queue`), `messaging.operation.name`, `messaging.operation.type`, `messaging.destination.name`, `messaging.message.id`, `dox.job.name`, `dox.job.attempt` |
| Scheduled task run (`dox_scheduler`) | INTERNAL | The name of the task | `dox.schedule.outcome` (`ran` or `failed`) |
| View render (`dox_view`) | INTERNAL | The name of the template | none |
| Inertia page (`dox_inertia`) | INTERNAL | The name of the component | none |
| Email (`dox_mailer`) | INTERNAL | `mail send` | none |
| Notification (`dox_mailer`) | INTERNAL | `notification send` | `dox.notification.name`, `dox.notification.channel` |

Each export request also has the resource attributes `service.name`, `telemetry.sdk.name` (`dox_otel`), `telemetry.sdk.language` (`dart`) and `telemetry.sdk.version`.

More data about the spans:

- **Request.** A method that is not a standard HTTP method is sent as `_OTHER`, with the real text in `http.request.method_original`. A request that has no route makes no span.
- **SQL query.** `db.system.name` is `postgresql`, `mysql`, `sqlite` or `other_sql`. A query with more than one table has only the operation as its name.
- **Job run and task run.** Each run starts a new trace with its own sample decision. The queries of the run are below it. The trace of a job is not connected to the trace of the request that dispatched the job.
- **Scheduled task run.** The child spans of a run wait until the run ends. A run that a filter or a lock skipped sends no span. A child span that ends after its run, for example after a timeout, goes to the export immediately.
- **Job run.** A job that runs with `dispatchSync()` gets the queue of its class and attempt 1.

### Errors

An error sets the status of a span to ERROR and adds the attribute `error.type`:

- An error that Dox reports in a request adds an `exception` event to the span of the request. A job or a task that throws gets the same event.
- The `exception` event has `exception.type` and `exception.stacktrace`. It has `exception.message` only when `captureExceptionMessage` is true.
- A request with a 5xx status is ERROR. A request with a 4xx status is not ERROR, but it keeps its `exception` event.
- An HTTP client request with a 4xx status, a 5xx status or no answer is ERROR. With no answer, `error.type` is `no_response`.
- A notification that fails is ERROR.
- A task run that fails is ERROR.

## Trace context

A trace can go through more than one service. Thus `dox_otel` reads and writes the W3C `traceparent` header.

- **Incoming.** A request with a valid `traceparent` header continues the trace of the caller. The span of the request is a child of the span of the caller. A header that is not valid starts a new trace.
- **Outgoing.** A call with `dox_http_client` in a trace sends a `traceparent` header. In a sampled trace, the header has flag `01` and the ID of the CLIENT span of that call. In a trace that is not sampled, the header has flag `00`.
- **`tracestate`.** `dox_otel` sends the `tracestate` header of the caller on each outgoing call, with no changes. It does not read a `tracestate` that comes with a `traceparent` that is not valid.

A `traceparent` header that the app sets on a call stays as it is. Outside a trace, `dox_otel` adds no header. The outgoing headers need `instruments.httpClient`.

## Sample ratio

`sampleRatio` sets the part of the new traces that `dox_otel` samples. A sampled trace is a trace whose spans are made and sent.

- With a ratio of 1, each new trace is sampled. With a ratio of 0.1, approximately 1 of 10 new traces is sampled.
- The trace ID gives the decision, as the probability sampling of OpenTelemetry does. The last 56 bits of the trace ID are the randomness R. The threshold is T = (1 - ratio) × 2^56. The trace is sampled when R is equal to or more than T. Thus a different service with the same ratio makes the same decision for the same trace ID.
- A request with a valid `traceparent` header uses the decision of the caller. If the caller is sampled, the request is sampled. If the caller is not sampled, the request is not sampled. Thus a trace through many services is complete or absent. With `parentBased` false (`always_on` or `traceidratio`), the trace ID of the caller gives the decision instead.
- A ratio of 0 sends nothing, also when the caller is sampled. With a ratio of 0, `dox_otel` adds no hook and no listener, the same as when it is off. Thus a request does not pass an incoming `traceparent` on to its outgoing calls.
- A request to a path in `ignorePaths` makes no trace and gets no zone. The code in that request makes no spans.

A request that is not sampled makes no span, but it keeps the trace context. Thus an outgoing call in that request sends `traceparent` with flag `00`.

## What is never sent

A trace goes to a different system. Thus `dox_otel` sends only the data in the table above, and it hides the parts that can contain a secret.

`dox_otel` never sends these values:

- The body of a request or of an answer.
- Cookies and session data.
- The `Authorization` header and all other headers of a request. `User-Agent` is the only header value that is sent.
- The values of an SQL query. The SQL text has only placeholders.
- The value of a cache entry. The key and the value of a Redis command.
- The address, the subject and the body of an email.
- The data of a view or of an Inertia page.
- The headers and the body of an HTTP client request and of its answer.

`dox_otel` changes these values before it sends them:

- **SQL text.** `dox_otel` sends the SQL text only for a `SELECT`, `INSERT`, `UPDATE`, `DELETE` or `WITH` statement, and only if each part of the text is on a fixed list: names, the quoted names that the query builder writes, placeholders, numbers and plain operators. Each number becomes `?`. Thus the SQL text of the query builder is sent, with each number replaced by `?`.
  - Each other text is not sent. Then the span has no table and `dox.db.query.text_withheld` is true. The name of the span is the first verb (for example `SELECT` or `SET`). If the first word is not a known verb, the name is the database system (for example `postgresql`).
  - These query builder forms are not sent: JSON path columns (`meta->a`), `whereJsonContains`, `whereYear`, `whereMonth` and `whereDay` on SQLite, names that start with a digit or that contain a space or `-`, and each raw part with a literal.
  - Statements that are not on the list, for example `SET`, `CREATE TABLE` and `ALTER TABLE` of a migration, are not sent.
  - On SQLite, SQLite reads `"abc"` as a text when no column has that name. So `dox_otel` sends the text only when each double-quoted token stands where the query builder writes a name: a table, an alias, a list of columns, the left side of a comparison with a placeholder, `NULL` or a list of values on the right, or `"a"."id" = "b"."a_id"`. Any other place withholds the text, for example `WHERE "secret" = email`, `WHERE "secret" = 1`, `IN ("abc")`, `max("a", b)`, `PARTITION BY "x"`, `CAST(? AS "x")`, a quoted function name and `IS DISTINCT FROM "x"`. The unqualified `whereColumn('a', 'b')` is withheld. These places stay open, because the query builder writes the same thing and a name and a text look the same: the left side of a comparison with a placeholder (`WHERE "abc" = @p0`) or with `NULL`, the only argument of `sum`, `avg`, `min`, `max`, `date` or `time` (`datetime` is withheld), the list after `SELECT`, the list after `RETURNING` of an `INSERT`, `UPDATE` or `DELETE`, the list after `ORDER BY` or `GROUP BY`, and the name after `AS`.
  - On each dialect, a `;` is allowed only at the very end of the text. A text with a second statement (for example `SELECT 1; SET key = hunter2`) is withheld, because only the first word is read.
- **Secret query values in URLs.** The value of a query field in `hiddenQueryKeys` becomes `REDACTED`, in `url.query` and in `url.full`. The default list has, for example, `password`, `token`, `access_token`, `api_key`, `secret`, `code` and `signature`. A key such as `user[password]` is hidden when one of its parts is in the list.
- **User and password in a URL.** `url.full` has no user info (`user:pass@`) and no fragment (the part after `#`).
- **Session, rate limit and throttle keys.** A cache key with `session:`, `rate_limit:` or `auth:throttle:` is sent up to the end of that part, then `REDACTED`. Change the list with `hiddenKeyPrefixes`.

A list that you give to `hiddenQueryKeys` or `hiddenKeyPrefixes` replaces the default list. To keep the default names, start your list with `...UrlMask.defaultHiddenKeys` or `...KeyMask.defaultPrefixes`.

The text of an error is not sent by default, because the text of a database error can contain the values of a row. Set `captureExceptionMessage` to true to send it as `exception.message`. Then `maxExceptionMessageLength` cuts it at 4096 characters. The type of the error and the stack trace are always sent. `maxStackTraceLength` cuts the stack trace at 16384 characters. `maxQueryTextLength` cuts the SQL text at 8192 characters.

Set `captureQueryText` to false to send no SQL text.

WARNING: `url.path` is the path of the request as it came, and a cache key that is not in `hiddenKeyPrefixes` is sent as it is. Do not put secrets in a path or in a cache key.

## Export

A request never waits for an export. Finished spans go into a buffer in memory, and a timer sends them in batches.

The export is the main cost of `dox_otel` when it is on. The export runs on the isolate that serves the requests. For a busy app, set `sampleRatio` lower: it is the control for this cost.

The export has a maximum rate. Each isolate sends a maximum of `maxBatchSpans` spans in each `minExportGap`. With the default values, this is 512 spans each 100 milliseconds, approximately 5,000 spans each second for each isolate. If an isolate makes more spans than this, the buffer stays full and `dox_otel` drops the new spans. In a test at 300,000 requests each second with a ratio of 1, only approximately 3% of the spans went to the Collector. On a busy app, set `sampleRatio` low enough to keep the sampled spans below this rate, for example 0.01 to 0.1. Then monitor the number of dropped spans on stderr.

- **Batches.** `dox_otel` sends the buffer `exportInterval` (5 seconds) after the first span goes into an empty buffer. When the buffer has `maxBatchSpans` (512) spans, or when the buffer is full, `dox_otel` sends a batch immediately, but a maximum of one export request starts in each `minExportGap` (100 milliseconds). An app with no spans has no timer.
- **Buffer limits.** `dox_otel` encodes each span when it ends. The buffer keeps only the encoded bytes. The buffer of each isolate holds a maximum of `maxQueueSpans` (2048) spans and `maxQueueBytes` (4 MiB) of encoded spans. When the buffer is full, `dox_otel` drops each new span and counts it. This is the same rule as the batch span processor of the OpenTelemetry SDKs. `dox_otel` does a check of the limits before it encodes a span. Thus a dropped span is not encoded. The byte check before the encode is: are the bytes already at `maxQueueBytes`? If a span passes this check but its encoded bytes do not fit, `dox_otel` drops it after the encode. A batch that waits for a new try stays in the buffer, also when the buffer is full. Thus the buffer can hold one batch more than its limits. A SERVER span ends after its child spans. Thus, when the buffer becomes full, the receiver can get child spans without their SERVER span. The batch span processor of the OpenTelemetry SDKs has the same result.
- **Request with a full buffer.** If the buffer is full when a sampled request starts, `dox_otel` drops the SERVER span at that time and counts it. The request makes no SERVER span and no child spans. The sample decision does not change: the request sends `traceparent` with the same trace ID, a new span ID and the sampled flag (`01`).
- **Retry.** After the statuses 408, 429, 502, 503 and 504, and after no answer, the batch goes back into the buffer. `dox_otel` sends it again after a wait. The wait starts at `exportInterval` and doubles after each failure, to a maximum of 60 seconds. A `Retry-After` header in seconds sets the minimum wait, to a maximum of 5 minutes. The minimum wait is always 100 milliseconds.
- **Drop.** After each other status that is not 2xx, `dox_otel` drops the batch and counts its spans. `dox_otel` does not follow a redirect (3xx), because a redirect to a different host would get the headers of the export, for example an API key. It drops the batch. It does not send again the spans that the receiver rejects in a 2xx answer (`partialSuccess`).
- **Shutdown.** When the app stops, `dox_otel` sends the spans that are in the buffer. It waits a maximum of 5 seconds. Thus a receiver that does not answer does not stop the shutdown. Spans that are not sent then are dropped, and one line on stderr gives their number.
- **Failures.** A failed export never throws an error into the app. `dox_otel` writes a maximum of one line each minute to stderr. The line starts with `[dox_otel]` and gives the number of dropped spans.

The export request makes no span of its own.

## Send to a Collector

An OpenTelemetry Collector with an `otlp` receiver for HTTP listens on port 4318. Set the base URL:

```bash
OTEL_ENABLED=true
OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:4318
```

The `example` folder has a Collector config and the command to start a Collector on your computer.

## Send to Sentry

Sentry has an OTLP endpoint for the traces of each project. The URL and the public key are in the project settings, below **Client Keys (DSN)**.

```bash
OTEL_ENABLED=true
OTEL_EXPORTER_OTLP_TRACES_ENDPOINT=https://o<orgId>.ingest.sentry.io/api/<projectId>/integration/otlp/v1/traces
OTEL_EXPORTER_OTLP_TRACES_HEADERS=x-sentry-auth=sentry sentry_key=<public-key>
```

- `dox_otel` sends protobuf by default, the format of the Sentry documentation. Do a test with your project before you use it.
- Sentry drops span events. Thus the `exception` event does not show in Sentry. The ERROR status and the `error.type` attribute of the span stay.

## Send to Datadog

There are two procedures.

**With the Datadog Agent.** The OTLP receiver of the Agent is off by default. Turn it on in `datadog.yaml` (`otlp_config.receiver.protocols.http.endpoint: 0.0.0.0:4318`). Then set the base URL to the Agent:

```bash
OTEL_ENABLED=true
OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:4318
```

- `dox_otel` sends protobuf by default. Use it with the Agent.

**Direct, with no Agent.** The Datadog documentation describes an intake for traces with the path `/v1/traces`, the header `dd-api-key`, and the `http/protobuf` and `http/json` encodings.

```bash
OTEL_ENABLED=true
OTEL_EXPORTER_OTLP_TRACES_ENDPOINT=<the OTLP traces endpoint of your Datadog site>
OTEL_EXPORTER_OTLP_TRACES_HEADERS=dd-api-key=<API key>
```

- **Not verified:** the host of this endpoint for each Datadog site, and if the intake is available for your account. Get the URL from the Datadog documentation for your site.
- Datadog recommends a Collector or the Agent for production.

## Isolates

Each isolate has its own IDs, its own buffer and its own exporter. `dox_otel` sends nothing between isolates. Thus the limits of the buffer are for each isolate.

This works with `CoreFlags.isolateGroups` on and off.

## Known limits

- **Dependencies.** `dox_otel` depends on each package that it instruments: `dox_cache`, `dox_http_client`, `dox_inertia`, `dox_mailer`, `dox_orm`, `dox_queue`, `dox_scheduler`, `dox_view` and `ioredis`. An app that adds `dox_otel` gets all of them, also those that it does not use.
- **`dox_core` version.** `dox_otel` uses `DoxRequest.around` of `dox_core`, not a global middleware. Thus a sync request stays sync. `dox_otel` needs the `dox_core` version that has `DoxRequest.around`.
- **Requests with no SERVER span.** A handler that never completes gives no SERVER span. A request whose body cannot be read (for example bad JSON or a body that is too large, 413) gives no span. A request that matches no route gives no span. A request to a mounted raw handler (for example Socket.IO) gives no span.
- **Spans with no duration.** The cache, view, Inertia, mail and notification spans have a duration of zero. Their hooks give no time.
- **Failed SQL query.** A failed SQL query gives no span. Its error is on the span of the request.
- **Shutdown sequence.** A provider that stops after `OtelProvider` can make spans while it stops. Those spans are not sent.
- **Memory.** At idle, `dox_otel` adds approximately 1.5 MiB. Finished spans wait in the buffer as encoded bytes until the export. The buffer uses chunks of 64 KB again and again. Thus a span that waits for a long time does not stay as an object in old space. When spans come faster than the export can send them, the buffer drops the new spans. A dropped span is not encoded. At a very high span rate (more than 100,000 spans each second in the test), the Dart VM increases its new space from 8 MB to its maximum of 32 MB for each isolate group. This increase has that fixed limit. It is not a leak.
- **`dox_http_client` version.** `dox_otel` needs `dox_http_client` 0.0.8 or later. That is the first version with `DoxHttpClient.requestHeaders`.

## License

MIT

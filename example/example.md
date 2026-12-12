# Example

`main.dart` is a small Dox app with one route, a config and the provider of dox_otel. It sends its traces to an OpenTelemetry Collector on this computer.

## Start the Collector

`collector.yaml` has an `otlp` receiver on port 4318 and a `debug` exporter. The `debug` exporter writes each span to the log of the Collector.

Run this command in the `example` folder:

```bash
docker run -d --name otel-collector -p 127.0.0.1:4318:4318 \
  -v $PWD/collector.yaml:/etc/otelcol-contrib/config.yaml \
  otel/opentelemetry-collector-contrib:latest
```

## Start the app

Run these commands in the root folder of the package:

```bash
dart run example/main.dart
curl http://127.0.0.1:3000/users/7
```

## See the span

The app sends the span after 5 seconds (`exportInterval`). Then read the log of the Collector:

```bash
docker logs otel-collector
```

The log shows a span with the name `GET /users/{id}` and the kind `Server`.

## Stop the Collector

```bash
docker rm -f otel-collector
```

## In your app

An app that uses the generated container has the config in `lib/config/otel.dart`:

```dart
import 'package:dox_otel/dox_otel.dart';

OtelConfig otelConfig = OtelConfig.fromEnv(
  ignorePaths: <String>['/health'],
);
```

Add the provider in `lib/`. Dox finds it.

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
```

import 'package:dox_core/dox_core.dart';
import 'package:dox_otel/dox_otel.dart';

/// One route. Each request to it makes one SERVER span,
/// `GET /users/{id}`.
class UserRouter extends Router {
  @override
  void register() {
    Route.get('users/{id}', show);
  }

  Map<String, String> show(DoxRequest req, String id) {
    return <String, String>{'id': id};
  }
}

/// The config of dox_otel. In an app, this is `lib/config/otel.dart`.
/// `OtelConfig.fromEnv()` reads the same values from `.env`.
class OtelSettings {
  const OtelSettings();

  OtelConfig build() {
    return OtelConfig(
      enabled: true,
      endpoint: 'http://127.0.0.1:4318',
      serviceName: 'otel-example',
      ignorePaths: <String>['/health'],
    );
  }
}

/// The provider. In an app that uses the generated container, put it in
/// `lib/`. Dox finds it.
class AppOtelProvider extends OtelProvider {
  AppOtelProvider(OtelSettings settings) : super(settings.build());
}

/// Start the Collector first (see example.md). Then:
/// `dart run example/main.dart` and
/// `curl http://127.0.0.1:3000/users/7`.
void main() async {
  Dox().initialize(
    AppConfig(
      appKey: 'change-this-key-to-32-characters',
      routers: <Router>[UserRouter()],
      providers: <DoxProvider>[AppOtelProvider(const OtelSettings())],
    ),
  );
  await Dox().startServer();
}

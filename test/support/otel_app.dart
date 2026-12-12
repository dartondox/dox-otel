import 'dart:io';

import 'package:dox_core/dox_core.dart';

import 'app.dart';

/// The app server of test/otel_isolates_test.dart: 3 isolates on
/// `APP_PORT`, spans to `OTEL_TEST_ENDPOINT`, `CoreFlags.isolateGroups`
/// when `APP_ISOLATE_GROUPS` is `true`. The export interval is long, so
/// the spans go only with the shutdown (SIGTERM). With isolateGroups,
/// each isolate runs this `main()` again.
void main() async {
  Map<String, String> env = Platform.environment;
  Dox().initialize(
    testApp(
      Uri.parse(env['OTEL_TEST_ENDPOINT']!),
      exportInterval: const Duration(minutes: 10),
      totalIsolate: 3,
      isolateGroups: env['APP_ISOLATE_GROUPS'] == 'true',
      serverPort: int.parse(env['APP_PORT']!),
    ),
  );
  await Dox().startServer();
}

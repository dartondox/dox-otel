import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

import 'support/tracing.dart';

void main() {
  test('the exception message and the stack trace are cut', () async {
    Tracing t = await Tracing.start(
      (String endpoint) => OtelConfig(
        enabled: true,
        endpoint: endpoint,
        captureExceptionMessage: true,
        maxExceptionMessageLength: 10,
        maxStackTraceLength: 20,
      ),
    );
    t.inTrace(
      () => t.tracer.recordException(
        StateError('x' * 100),
        StackTrace.fromString('s' * 100),
      ),
    );
    t.tracer.end(t.root);
    Map<String, Object?> span = (await t.spans()).single;
    Map<String, Object?> event =
        (span['events'] as List<Object?>).single as Map<String, Object?>;
    Map<String, Object?> a = attributesOf(event);
    expect(a['exception.message'], hasLength(10));
    expect(a['exception.stacktrace'], 's' * 20);
    expect(
      (span['status'] as Map<String, Object?>).containsKey('message'),
      isFalse,
    );
  });

  test('cut keeps a surrogate pair whole', () {
    expect(OtelTracer.cut('a😀b', 2), 'a');
    expect(OtelTracer.cut('abc', 5), 'abc');
  });

  test('KeyMask hides the secret part of a key', () {
    KeyMask mask = const KeyMask();
    expect(mask.mask('app:session:abc'), 'app:session:REDACTED');
    expect(mask.mask('rate_limit:1.2.3.4'), 'rate_limit:REDACTED');
    expect(mask.mask('users:1'), 'users:1');
  });
}

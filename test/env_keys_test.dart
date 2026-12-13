import 'package:dox_core/dox_core.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

OtelConfig configOf(Map<String, String> env, [StringBuffer? warnings]) =>
    OtelConfig.fromEnv(
      env: EnvReader(environment: env, dotEnv: <String, String>{}),
      warnings: warnings ?? StringBuffer(),
    );

void main() {
  test('OTEL_SDK_DISABLED=true (any case) wins over OTEL_ENABLED', () {
    expect(configOf(<String, String>{'OTEL_ENABLED': 'true'}).enabled, isTrue);
    for (String v in <String>['true', 'TRUE', 'True']) {
      expect(
        configOf(<String, String>{
          'OTEL_ENABLED': 'true',
          'OTEL_SDK_DISABLED': v,
        }).enabled,
        isFalse,
      );
    }
    StringBuffer warnings = StringBuffer();
    // only "true" is true: "1" is false, with a warning
    expect(
      configOf(<String, String>{
        'OTEL_ENABLED': 'true',
        'OTEL_SDK_DISABLED': '1',
      }, warnings).enabled,
      isTrue,
    );
    expect('$warnings', contains('OTEL_SDK_DISABLED'));
    // empty is unset
    expect(
      configOf(<String, String>{
        'OTEL_ENABLED': 'true',
        'OTEL_SDK_DISABLED': '',
      }).enabled,
      isTrue,
    );
  });

  test('each standard sampler maps to a ratio and a parent rule', () {
    Map<String, (double, bool)> want = <String, (double, bool)>{
      'always_on': (1.0, false),
      'always_off': (0.0, false),
      'traceidratio': (0.25, false),
      'parentbased_always_on': (1.0, true),
      'parentbased_always_off': (0.0, true),
      'parentbased_traceidratio': (0.25, true),
    };
    want.forEach((String name, (double, bool) expected) {
      OtelConfig c = configOf(<String, String>{
        'OTEL_TRACES_SAMPLER': name,
        'OTEL_TRACES_SAMPLER_ARG': '0.25',
      });
      expect((c.sampleRatio, c.parentBased), expected, reason: name);
    });
  });

  test('the standard sampler wins over OTEL_SAMPLE_RATIO', () {
    OtelConfig own = configOf(<String, String>{'OTEL_SAMPLE_RATIO': '0.1'});
    expect((own.sampleRatio, own.parentBased), (0.1, true));
    OtelConfig both = configOf(<String, String>{
      'OTEL_SAMPLE_RATIO': '0.1',
      'OTEL_TRACES_SAMPLER': 'traceidratio',
      'OTEL_TRACES_SAMPLER_ARG': '0.5',
    });
    expect((both.sampleRatio, both.parentBased), (0.5, false));
    // a ratio sampler with no argument: 1.0, as the spec says
    OtelConfig noArg = configOf(<String, String>{
      'OTEL_SAMPLE_RATIO': '0.1',
      'OTEL_TRACES_SAMPLER': 'parentbased_traceidratio',
    });
    expect(noArg.sampleRatio, 1.0);
  });

  test(
    'an unsupported sampler or a bad argument: one warning, the default',
    () {
      for (String name in <String>['jaeger_remote', 'xray', 'nonsense']) {
        StringBuffer warnings = StringBuffer();
        OtelConfig c = configOf(<String, String>{
          'OTEL_SAMPLE_RATIO': '0.2',
          'OTEL_TRACES_SAMPLER': name,
        }, warnings);
        expect((c.sampleRatio, c.parentBased), (0.2, true));
        expect('\n'.allMatches('$warnings'), hasLength(1));
        expect('$warnings', contains(name));
      }
      StringBuffer warnings = StringBuffer();
      OtelConfig bad = configOf(<String, String>{
        'OTEL_TRACES_SAMPLER': 'traceidratio',
        'OTEL_TRACES_SAMPLER_ARG': '1.5',
      }, warnings);
      expect(bad.sampleRatio, 1.0);
      expect('$warnings', contains('OTEL_TRACES_SAMPLER_ARG'));
    },
  );

  test('no keys: off, ratio 1, parent-based', () {
    OtelConfig c = configOf(<String, String>{});
    expect(c.enabled, isFalse);
    expect((c.sampleRatio, c.parentBased), (1.0, true));
  });
}

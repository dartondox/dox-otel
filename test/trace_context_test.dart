import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

const String trace = '4bf92f3577b34da6a3ce929d0e0e4736';
const String span = '00f067aa0ba902b7';

void main() {
  group('TraceContext.parse', () {
    test('a valid sampled header', () {
      TraceContext? c = TraceContext.parse('00-$trace-$span-01');
      expect(c, const TraceContext(trace, span, sampled: true));
    });

    test('a valid header that is not sampled', () {
      expect(TraceContext.parse('00-$trace-$span-00')?.sampled, isFalse);
    });

    test('only the sampled bit of the flags counts', () {
      expect(TraceContext.parse('00-$trace-$span-03')?.sampled, isTrue);
      expect(TraceContext.parse('00-$trace-$span-02')?.sampled, isFalse);
      expect(TraceContext.parse('00-$trace-$span-ff')?.sampled, isTrue);
    });

    test('white space at the ends is ignored', () {
      expect(TraceContext.parse(' 00-$trace-$span-01\t'), isNotNull);
    });

    test('no header, an empty header and junk give no parent', () {
      expect(TraceContext.parse(null), isNull);
      expect(TraceContext.parse(''), isNull);
      expect(TraceContext.parse('hello'), isNull);
      expect(TraceContext.parse('x' * 55), isNull);
    });

    test('all zero IDs give no parent', () {
      String zeroTrace = '0' * 32;
      String zeroSpan = '0' * 16;
      expect(TraceContext.parse('00-$zeroTrace-$span-01'), isNull);
      expect(TraceContext.parse('00-$trace-$zeroSpan-01'), isNull);
    });

    test('a wrong length gives no parent', () {
      expect(TraceContext.parse('00-${trace}a-$span-01'), isNull);
      expect(TraceContext.parse('00-${trace.substring(1)}-$span-01'), isNull);
      expect(TraceContext.parse('00-$trace-${span}a-01'), isNull);
      expect(TraceContext.parse('00-$trace-$span-1'), isNull);
      expect(TraceContext.parse('00-$trace-$span-011'), isNull);
    });

    test('upper case hex gives no parent', () {
      expect(TraceContext.parse('00-${trace.toUpperCase()}-$span-01'), isNull);
      expect(TraceContext.parse('00-$trace-${span.toUpperCase()}-01'), isNull);
      expect(TraceContext.parse('00-$trace-$span-0A'), isNull);
      expect(TraceContext.parse('0A-$trace-$span-01'), isNull);
    });

    test('wrong separators and characters give no parent', () {
      expect(TraceContext.parse('00_${trace}_${span}_01'), isNull);
      expect(TraceContext.parse('00-$trace-$span+01'), isNull);
      expect(
        TraceContext.parse('00-${trace.replaceRange(0, 1, 'g')}-$span-01'),
        isNull,
      );
      expect(
        TraceContext.parse('00-$trace-${span.replaceRange(0, 1, '-')}-01'),
        isNull,
      );
    });

    test('version ff gives no parent', () {
      expect(TraceContext.parse('ff-$trace-$span-01'), isNull);
    });

    test('version 00 with more fields gives no parent', () {
      expect(TraceContext.parse('00-$trace-$span-01-what'), isNull);
    });

    test('a later version is read like 00, with more fields', () {
      TraceContext expected = const TraceContext(trace, span, sampled: true);
      expect(TraceContext.parse('01-$trace-$span-01'), expected);
      expect(
        TraceContext.parse('cc-$trace-$span-01-what-the-future'),
        expected,
      );
    });

    test('a later version with no dash after the flags gives no parent', () {
      expect(TraceContext.parse('cc-$trace-$span-01what'), isNull);
    });

    test('a later version still needs valid IDs', () {
      expect(TraceContext.parse('cc-${'0' * 32}-$span-01'), isNull);
      expect(TraceContext.parse('cc-$trace-$span'), isNull);
    });

    test('never throws on any short or odd text', () {
      String valid = '00-$trace-$span-01';
      for (int i = 0; i < valid.length; i++) {
        expect(TraceContext.parse(valid.substring(0, i)), isNull);
        expect(
          TraceContext.parse(valid.replaceRange(i, i + 1, '\u{1F600}')),
          isNull,
        );
      }
    });
  });

  group('TraceContext.traceparent', () {
    test('writes version 00 with the sampled flag', () {
      expect(
        const TraceContext(trace, span, sampled: true).traceparent,
        '00-$trace-$span-01',
      );
      expect(
        const TraceContext(trace, span, sampled: false).traceparent,
        '00-$trace-$span-00',
      );
    });

    test('a later version is written as 00, with the reserved flags 0', () {
      TraceContext? c = TraceContext.parse('cc-$trace-$span-ff-more');
      expect(c?.traceparent, '00-$trace-$span-01');
    });

    test('a written header parses back to the same context', () {
      IdGenerator ids = IdGenerator();
      for (int i = 0; i < 100; i++) {
        TraceContext c = TraceContext(
          ids.traceId(),
          ids.spanId(),
          sampled: i.isEven,
        );
        expect(TraceContext.parse(c.traceparent), c);
      }
    });
  });
}

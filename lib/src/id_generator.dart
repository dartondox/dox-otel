import 'dart:math';
import 'dart:typed_data';

/// Makes trace IDs (16 bytes) and span IDs (8 bytes) as lower case hex.
/// An ID is never all zeros.
///
/// Make one per isolate: it is not shared, and each new generator gets
/// its own seed from `Random.secure()`. Only the seed is secure; the IDs
/// come from the fast `Random`, because a request needs at least one ID
/// and IDs are not secrets.
class IdGenerator {
  IdGenerator([Random? random]) : _random = random ?? Random(_seed());

  final Random _random;

  /// the hex characters of the ID being made, reused for each ID
  final Uint8List _chars = Uint8List(32);

  static const int _word = 1 << 32;

  /// `0123456789abcdef`
  static const List<int> _hex = <int>[
    48, 49, 50, 51, 52, 53, 54, 55, 56, 57, //
    97, 98, 99, 100, 101, 102,
  ];

  static int _seed() {
    Random secure = Random.secure();
    return (secure.nextInt(_word) << 32) | secure.nextInt(_word);
  }

  /// the high and low 8 bytes of the trace ID of [nextTrace]
  int _high = 0;
  int _low = 0;

  /// The first 8 bytes of the trace ID that [nextTrace] made, as one
  /// 64-bit number (the sign bit is the top bit).
  int get traceHigh => _high;

  /// the last 8 bytes of that trace ID
  int get traceLow => _low;

  /// The randomness of that trace ID for the sampler: its last 7 bytes
  /// (56 bits), as W3C Trace Context level 2 and OpenTelemetry read it.
  int get traceRandomness => _low & 0x00FFFFFFFFFFFFFF;

  /// Makes the 16 random bytes of a new trace ID, not all zero, with no
  /// string: read them with [traceHigh], [traceLow] and
  /// [traceRandomness], and make the text only when it is needed
  /// ([traceIdOf]).
  void nextTrace() {
    while (true) {
      int w0 = _random.nextInt(_word);
      int w1 = _random.nextInt(_word);
      int w2 = _random.nextInt(_word);
      int w3 = _random.nextInt(_word);
      if ((w0 | w1 | w2 | w3) == 0) continue;
      _high = w0 << 32 | w1;
      _low = w2 << 32 | w3;
      return;
    }
  }

  /// the 32 hex characters of the trace ID with [high] and [low]
  String traceIdOf(int high, int low) {
    _writeHex(high, 0);
    _writeHex(low, 16);
    return String.fromCharCodes(_chars, 0, 32);
  }

  void _writeHex(int value, int at) {
    for (int i = 15; i >= 0; i--) {
      _chars[at + i] = _hex[value & 15];
      value >>>= 4;
    }
  }

  /// 32 lower case hex characters
  String traceId() {
    nextTrace();
    return traceIdOf(_high, _low);
  }

  /// 16 lower case hex characters
  String spanId() => _make(2);

  /// [words] random 32-bit words as hex; again when all are zero
  String _make(int words) {
    while (true) {
      int any = 0;
      for (int w = 0; w < words; w++) {
        int value = _random.nextInt(_word);
        any |= value;
        int at = w * 8 + 7;
        for (int i = 0; i < 8; i++) {
          _chars[at - i] = _hex[value & 15];
          value >>= 4;
        }
      }
      if (any != 0) return String.fromCharCodes(_chars, 0, words * 8);
    }
  }
}

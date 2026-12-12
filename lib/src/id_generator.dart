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

  /// 32 lower case hex characters
  String traceId() => _make(4);

  /// 16 lower case hex characters
  String spanId() => _make(2);

  /// a number from 0 (included) to 1 (not included), for the sampler
  double nextDouble() => _random.nextDouble();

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

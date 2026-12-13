import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dox_http_client/dox_http_client.dart';

import 'otel_header.dart';
import 'otlp_body.dart';
import 'span.dart';
import 'span_buffer.dart';

/// Sends the finished spans of one isolate to an OTLP/HTTP receiver, in
/// batches: a POST of the [encoder] body (protobuf or JSON) to [url]
/// (`<endpoint>/v1/traces`).
///
/// [add] only puts the span in the buffer: the request never waits for
/// an export. A timer sends the buffer [interval] after the first span
/// came into an empty buffer, and a full batch ([batchSize] spans) or a
/// full buffer is sent at once (after the gap). With no spans there is
/// no timer, so an idle app gets no wakeups.
///
/// Every export runs in the root zone, never in the zone of a request:
/// it sees no trace, so the HTTP request of the export makes no span.
///
/// The answers, after the OTLP rules:
/// - 2xx: sent. Spans that the receiver rejected (`partialSuccess`) are
///   counted as dropped and are not sent again.
/// - 408, 429, 502, 503, 504 and no answer: the batch goes back to the
///   buffer (kept, also when the buffer is full) and is sent again after
///   a wait. The wait doubles after each failure, from [interval] to
///   [maxBackoff], with random jitter. A `Retry-After` in seconds is the shortest wait, up
///   to 5 minutes; a `Retry-After` date is not read.
/// - any other status, also a redirect (it is not followed): the batch
///   is dropped and counted.
///
/// A failed export never throws into the app. It writes at most one line
/// per minute to [errors] (stderr by default).
class OtlpExporter {
  OtlpExporter({
    required this.url,
    List<OtelHeader> headers = const <OtelHeader>[],
    required this.client,
    required this.encoder,
    required this.buffer,
    this.interval = const Duration(seconds: 5),
    this.batchSize = 512,
    this.timeout = const Duration(seconds: 10),
    this.maxBackoff = const Duration(seconds: 60),
    this.minGap = Duration.zero,
    StringSink? errors,
    Random? random,
  }) : _headers = <String, String>{
         for (OtelHeader h in headers) h.name: h.value,
         'content-type': encoder.contentType,
       },
       _errors = errors ?? stderr,
       _random = random ?? Random() {
    if (batchSize < 1) {
      throw ArgumentError.value(batchSize, 'batchSize', 'must be 1 or more');
    }
    for ((Duration, String) d in <(Duration, String)>[
      (interval, 'interval'),
      (timeout, 'timeout'),
      (maxBackoff, 'maxBackoff'),
    ]) {
      // a timeout of 0 is "no timeout" for the client: a receiver that
      // never answers would hold the exporter for ever
      if (d.$1 <= Duration.zero) {
        throw ArgumentError.value(d.$1, d.$2, 'must be more than 0');
      }
    }
    if (minGap.isNegative) {
      throw ArgumentError.value(minGap, 'minGap', 'negative');
    }
  }

  /// `<endpoint>/v1/traces`
  final Uri url;

  final Duration interval;

  /// the most spans in one request
  final int batchSize;

  /// the time limit of one request
  final Duration timeout;

  /// the longest wait after failures
  final Duration maxBackoff;

  /// The shortest time from the start of one export request to the start
  /// of the next. It caps the work of the export on the isolate that
  /// serves requests: when spans come faster, the full buffer drops the
  /// new spans. Zero: no cap.
  final Duration minGap;

  /// [_clock] time of the start of the last export request
  Duration? _lastSend;

  /// The client of the exports. Close it after [shutdown]: that ends a
  /// request that still runs.
  final DoxHttpClient client;

  final OtlpBody encoder;

  final SpanBuffer buffer;

  final Map<String, String> _headers;
  final StringSink _errors;
  final Random _random;

  static const Duration _maxRetryAfter = Duration(minutes: 5);

  /// the shortest wait after a failure
  static const Duration _minBackoff = Duration(milliseconds: 100);
  static const Duration _reportEvery = Duration(minutes: 1);
  static const Set<int> _retryable = <int>{408, 429, 502, 503, 504};

  Timer? _timer;

  /// [_clock] time when [_timer] fires
  Duration _timerDue = Duration.zero;

  /// the send that runs now, or null
  Future<void>? _sending;

  /// 0 after a success, else the wait before the next try
  Duration _backoff = Duration.zero;

  /// the `Retry-After` of the last failure: the next try waits at least
  /// this long
  Duration _retryAfter = Duration.zero;

  bool _closed = false;

  final Stopwatch _clock = Stopwatch()..start();
  Duration? _lastReport;

  /// spans dropped here: after a not retryable answer, rejected by the
  /// receiver, or added after [shutdown]
  int _dropped = 0;

  /// the spans the receiver took
  int exported = 0;

  /// all dropped spans: the full buffer, the answers that drop, and the
  /// spans added after [shutdown]
  int get dropped => _dropped + buffer.dropped;

  /// the spans that wait
  int get pending => buffer.length;

  /// true while a timer for the next send is set
  bool get hasTimer => _timer != null;

  /// True when a new span would be dropped now (the buffer is full, or
  /// after [shutdown]); then it counts it as dropped. For a span that is
  /// not made yet: a request that starts with a full buffer.
  bool dropWhenFull() {
    if (_closed) {
      _dropped++;
      return true;
    }
    return buffer.dropWhenFull();
  }

  /// counts [count] spans that were dropped before they came here (eg.
  /// over the hold limit of a task run)
  void countDropped(int count) {
    _dropped += count;
  }

  /// Puts [span] in the buffer. It never waits and never throws.
  void add(Span span) {
    if (_closed) {
      _dropped++;
      return;
    }
    // a full buffer drops the new span, before its encode
    if (buffer.dropWhenFull()) return;
    // encoded now: only the bytes wait, so the span objects die young
    try {
      int length = encoder.writeRecord(span);
      buffer.add(encoder.record, length);
    } catch (error) {
      _drop(1, 'a span could not be encoded: $error');
      return;
    } finally {
      encoder.releaseRecord();
    }
    if (buffer.isEmpty || _sending != null) return;
    if (_ready && _backoff == Duration.zero) {
      // a full batch, or a full buffer (eg. by bytes, with big spans),
      // goes at the end of the gap (now, without one): a timer that
      // fires later is set again
      Duration gap = _gapLeft();
      if (_timer == null || _timerDue > _clock.elapsed + gap) _schedule(gap);
    } else {
      _timer ??= _newTimer(_nextWait());
    }
  }

  /// Sends what is left, then sends no more. It waits at most [limit]:
  /// a receiver that does not answer must not hold the shutdown. The
  /// spans that are not sent then are counted as dropped. Close the
  /// client after it: that ends a request that still runs.
  Future<void> shutdown({Duration limit = const Duration(seconds: 5)}) async {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    _timer = null;
    try {
      await Zone.root.run(_drain).timeout(limit);
    } on TimeoutException {
      // reported below
    }
    int left = buffer.length;
    if (left > 0) {
      _dropped += buffer.discard();
      _write('$left spans were not sent at shutdown', always: true);
    }
  }

  Future<void> _drain() async {
    Future<void>? running = _sending;
    if (running != null) await running;
    while (!buffer.isEmpty) {
      if (!await _sendBatch()) return;
    }
  }

  void _schedule(Duration wait) {
    _timer?.cancel();
    _timer = _newTimer(wait);
  }

  Timer _newTimer(Duration wait) {
    _timerDue = _clock.elapsed + wait;
    return Zone.root.createTimer(wait, _onTimer);
  }

  void _onTimer() {
    _timer = null;
    // with spans, the loop waits before it ends, so [_sending] is set
    // before its `finally` clears it
    if (_closed || _sending != null || buffer.isEmpty) return;
    _sending = _sendLoop();
  }

  /// Sends full batches while there are some, then one more batch with
  /// what is left. Stops at a failure that may be tried again.
  Future<void> _sendLoop() async {
    try {
      while (!buffer.isEmpty) {
        if (!await _sendBatch()) break;
        if (!_ready || minGap > Duration.zero) break;
      }
    } finally {
      _sending = null;
      if (!_closed && !buffer.isEmpty) _schedule(_nextWait());
    }
  }

  /// a full batch or a full buffer waits only for the gap
  bool get _ready => buffer.length >= batchSize || buffer.isFull;

  Duration _nextWait() {
    Duration wait;
    if (_backoff == Duration.zero) {
      wait = _ready ? _gapLeft() : interval;
    } else {
      // jitter: half to all of the wait
      wait = _backoff * (0.5 + _random.nextDouble() / 2);
    }
    // never below a Retry-After, on every path
    return wait < _retryAfter ? _retryAfter : wait;
  }

  /// what is left of [minGap] since the last export request
  Duration _gapLeft() {
    Duration? last = _lastSend;
    if (minGap == Duration.zero || last == null) return Duration.zero;
    Duration left = minGap - (_clock.elapsed - last);
    return left.isNegative ? Duration.zero : left;
  }

  /// Sends one batch. False when it went back to the buffer for a new
  /// try. Never throws.
  Future<bool> _sendBatch() async {
    Uint8List? body;
    try {
      body = buffer.takeRequest(batchSize, encoder);
    } catch (error) {
      _drop(buffer.discard(), 'a batch could not be made: $error');
      return true;
    }
    if (body == null) return true;
    int count = buffer.lastCount;
    _lastSend = _clock.elapsed;
    DoxHttpClientResponse res;
    try {
      res = await client.send(
        'POST',
        url,
        headers: _headers,
        bodyBytes: body,
        timeout: timeout,
        // a redirect would carry the headers (an API key) to another
        // host, and turn the POST into a GET
        followRedirects: false,
      );
    } catch (error) {
      _retry(body, count, null, 'export to $url failed: $error');
      return false;
    }
    int status = res.statusCode;
    if (status >= 200 && status < 300) {
      _backoff = Duration.zero;
      _retryAfter = Duration.zero;
      int rejected = _rejected(res, encoder).clamp(0, count);
      exported += count - rejected;
      if (rejected > 0) {
        _drop(rejected, 'the receiver rejected $rejected spans');
      }
      return true;
    }
    if (_retryable.contains(status)) {
      _retry(
        body,
        count,
        res.header('retry-after'),
        'export to $url got $status${_why(res)}',
      );
      return false;
    }
    _drop(
      count,
      'export to $url got $status${_why(res)}; the batch is dropped',
    );
    return true;
  }

  void _drop(int count, String why) {
    _dropped += count;
    _write(why);
  }

  /// the request [body] of [count] spans goes back for a new try; after
  /// [shutdown] there is none
  void _retry(Uint8List body, int count, String? retryAfter, String why) {
    if (_closed) {
      _dropped += count;
      _write('$why; shutdown, the batch is dropped', always: true);
      return;
    }
    buffer.putBack(body, count);
    _failed(retryAfter);
    _write('$why; it is tried again');
  }

  /// the next wait after a failure
  void _failed(String? retryAfter) {
    Duration next = _backoff == Duration.zero ? interval : _backoff * 2;
    if (next < _minBackoff) next = _minBackoff;
    if (next > maxBackoff) next = maxBackoff;
    _backoff = next;
    int? seconds = retryAfter == null ? null : int.tryParse(retryAfter.trim());
    Duration asked = seconds != null && seconds > 0
        ? Duration(seconds: seconds)
        : Duration.zero;
    _retryAfter = asked > _maxRetryAfter ? _maxRetryAfter : asked;
  }

  /// `partial_success.rejected_spans` of a 2xx answer, or 0
  static int _rejected(DoxHttpClientResponse res, OtlpBody encoder) {
    if (res.bodyBytes.isEmpty) return 0;
    try {
      return encoder.rejectedSpans(res.bodyBytes);
    } catch (_) {
      return 0;
    }
  }

  /// ` (message)`: the `Status` message of an error answer, cut, or ''
  String _why(DoxHttpClientResponse res) {
    if (res.bodyBytes.isEmpty) return '';
    String? message;
    try {
      message = encoder.errorMessage(res.bodyBytes);
    } catch (_) {
      message = null;
    }
    if (message == null || message.isEmpty) return '';
    String cut = message.length > 200 ? message.substring(0, 200) : message;
    return ' ($cut)';
  }

  /// one line to [_errors], at most once per minute unless [always]
  void _write(String line, {bool always = false}) {
    Duration now = _clock.elapsed;
    Duration? last = _lastReport;
    if (!always && last != null && now - last < _reportEvery) return;
    _lastReport = now;
    try {
      _errors.writeln('[dox_otel] $line (dropped so far: $dropped)');
    } catch (_) {
      // stderr closed
    }
  }
}

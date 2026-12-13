import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// One request that the [Receiver] got.
class Received {
  Received(
    this.method,
    this.path,
    this.headers,
    this.body,
    this.at, [
    this.raw = const <int>[],
  ]);

  /// the bytes of a body that is not JSON (protobuf)
  final List<int> raw;

  final String method;
  final String path;
  final Map<String, String> headers;
  final Map<String, Object?> body;
  final DateTime at;

  /// the spans of an OTLP body
  List<Map<String, Object?>> get spans {
    List<Map<String, Object?>> out = <Map<String, Object?>>[];
    for (Object? rs in body['resourceSpans'] as List<Object?>) {
      for (Object? ss
          in (rs as Map<String, Object?>)['scopeSpans'] as List<Object?>) {
        for (Object? s
            in (ss as Map<String, Object?>)['spans'] as List<Object?>) {
          out.add(s as Map<String, Object?>);
        }
      }
    }
    return out;
  }
}

/// The answer the [Receiver] gives to one request.
class Answer {
  const Answer(
    this.status, {
    this.headers = const <String, String>{},
    this.body = '',
  });

  /// never answers
  const Answer.hang()
    : status = -1,
      headers = const <String, String>{},
      body = '';

  final int status;
  final Map<String, String> headers;
  final String body;
}

/// A local OTLP receiver for tests: it records each request and gives
/// the next answer of [answers] (200 when there is none).
class Receiver {
  Receiver._(this._server) {
    _server.listen(_onRequest);
  }

  static Future<Receiver> start() async =>
      Receiver._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;

  final List<Received> requests = <Received>[];

  final List<Answer> answers = <Answer>[];

  final StreamController<void> _got = StreamController<void>.broadcast();

  Uri get endpoint => Uri.parse('http://127.0.0.1:${_server.port}');

  Uri get tracesUrl => endpoint.resolve('/v1/traces');

  /// every span of every request
  List<Map<String, Object?>> get spans => <Map<String, Object?>>[
    for (Received r in requests) ...r.spans,
  ];

  Future<void> _onRequest(HttpRequest req) async {
    List<int> bytes = <int>[];
    await for (List<int> part in req) {
      bytes.addAll(part);
    }
    Map<String, String> headers = <String, String>{};
    req.headers.forEach((String name, List<String> values) {
      headers[name] = values.join(', ');
    });
    requests.add(
      Received(
        req.method,
        req.uri.path,
        headers,
        req.headers.contentType?.mimeType == 'application/x-protobuf'
            ? <String, Object?>{'resourceSpans': <Object?>[]}
            : json.decode(utf8.decode(bytes)) as Map<String, Object?>,
        DateTime.now(),
        bytes,
      ),
    );
    _got.add(null);
    Answer answer = answers.isEmpty ? const Answer(200) : answers.removeAt(0);
    if (answer.status < 0) return;
    req.response.statusCode = answer.status;
    answer.headers.forEach(req.response.headers.set);
    req.response.write(answer.body);
    await req.response.close();
  }

  /// waits until [count] requests came, at most [limit]
  Future<void> waitFor(
    int count, {
    Duration limit = const Duration(seconds: 10),
  }) async {
    DateTime end = DateTime.now().add(limit);
    while (requests.length < count) {
      Duration left = end.difference(DateTime.now());
      if (left <= Duration.zero) {
        throw TimeoutException('got ${requests.length} of $count requests');
      }
      await _got.stream.first.timeout(left, onTimeout: _none);
    }
  }

  static void _none() {}

  Future<void> close() => _server.close(force: true);
}

/// waits until [done] is true, at most [limit]
Future<void> until(
  bool Function() done, {
  Duration limit = const Duration(seconds: 10),
}) async {
  Stopwatch watch = Stopwatch()..start();
  while (!done()) {
    if (watch.elapsed > limit) throw TimeoutException('condition not met');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

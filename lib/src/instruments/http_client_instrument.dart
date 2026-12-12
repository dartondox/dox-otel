import 'package:dox_http_client/dox_http_client.dart';

import '../otel_tracer.dart';
import '../span.dart';
import '../trace_scope.dart';
import 'instrument.dart';

/// A CLIENT span for each request of dox_http_client, after the
/// OpenTelemetry HTTP client conventions: named after the method, with
/// `http.request.method`, `server.address`, `server.port`, `url.full`
/// (user info, fragment and secret query values taken out) and
/// `http.response.status_code`. A 4xx, a 5xx or no answer is ERROR with
/// `error.type`. Uses `DoxHttpClient.requestListener`, which runs in the
/// zone of the caller and gives the time.
///
/// The export of dox_otel runs in the root zone, so its requests make
/// no span. The listener has one slot; see `RedisInstrument` for how
/// the old one is kept.
class HttpClientInstrument extends Instrument {
  HttpClientInstrument(this._tracer);

  final OtelTracer _tracer;

  static HttpClientInstrument? _active;

  static bool _put = false;

  static const Set<String> _knownMethods = <String>{
    'GET',
    'HEAD',
    'POST',
    'PUT',
    'DELETE',
    'CONNECT',
    'OPTIONS',
    'TRACE',
    'PATCH',
  };

  @override
  void start() {
    _active = this;
    if (_put && DoxHttpClient.requestListener != null) return;
    _put = true;
    DoxHttpRequestListener? previous = DoxHttpClient.requestListener;
    DoxHttpClient.requestListener =
        (
          String method,
          Uri url,
          Map<String, String> headers,
          DoxHttpClientResponseHead? response,
          Duration time,
        ) {
          previous?.call(method, url, headers, response, time);
          _active?._onRequest(method, url, headers, response, time);
        };
  }

  @override
  void stop() {
    if (identical(_active, this)) _active = null;
  }

  void _onRequest(
    String method,
    Uri url,
    Map<String, String> headers,
    DoxHttpClientResponseHead? response,
    Duration elapsed,
  ) {
    Span? parent = TraceScope.current?.span;
    if (parent == null) return;
    OtelTracer tracer = _tracer;
    bool known = _knownMethods.contains(method);
    List<Attribute> a = <Attribute>[
      Attribute.string('http.request.method', known ? method : '_OTHER'),
      if (!known) Attribute.string('http.request.method_original', method),
      Attribute.string('server.address', url.host),
      Attribute.int('server.port', url.port),
      Attribute.string('url.full', tracer.urlMask.url(url.toString())),
    ];
    int? status = response?.statusCode;
    if (status != null) {
      a.add(Attribute.int('http.response.status_code', status));
    }
    Span span = tracer.child(
      parent,
      known ? method : 'HTTP',
      SpanKind.client,
      elapsed,
      a,
    );
    if (status == null || status >= 400) {
      span.status = SpanStatus.error;
      a.add(
        Attribute.string(
          'error.type',
          status == null ? 'no_response' : '$status',
        ),
      );
    }
    tracer.send(span);
  }
}

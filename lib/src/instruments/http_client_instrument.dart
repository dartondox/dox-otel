import 'package:dox_http_client/dox_http_client.dart';

import '../otel_tracer.dart';
import '../span.dart';
import '../trace_context.dart';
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
/// It also passes the trace on, with `DoxHttpClient.requestHeaders`: a
/// sampled trace sends `traceparent` with a new span ID and flag `01`,
/// and the CLIENT span of the request gets that ID, so the span of the
/// other service is its child. A trace that is not sampled sends its
/// context with flag `00`. The `tracestate` of the caller goes on as it
/// came. A `traceparent` that the app set itself is kept. Outside a
/// trace nothing is added.
///
/// The export of dox_otel runs in the root zone, so its requests make
/// no span and get no header. Both hooks have one slot; see
/// `RedisInstrument` for how the old one is kept.
class HttpClientInstrument extends Instrument {
  HttpClientInstrument(this._tracer);

  final OtelTracer _tracer;

  static HttpClientInstrument? _active;

  static bool _put = false;
  static bool _headersPut = false;

  /// the span ID that [_addHeaders] sent in a header map, for the span
  static final Expando<String> _sentIds = Expando<String>('dox_otel span');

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
    _putHeaders();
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

  void _putHeaders() {
    if (_headersPut && DoxHttpClient.requestHeaders != null) return;
    _headersPut = true;
    DoxHttpRequestHeaders? previous = DoxHttpClient.requestHeaders;
    DoxHttpClient.requestHeaders =
        (String method, Uri url, Map<String, String>? headers) {
          Map<String, String>? given = previous?.call(method, url, headers);
          Map<String, String>? ours = _active?._addHeaders(given ?? headers);
          return ours ?? given;
        };
  }

  @override
  void stop() {
    if (identical(_active, this)) _active = null;
  }

  /// [headers] with the trace headers, or null to keep them
  Map<String, String>? _addHeaders(Map<String, String>? headers) {
    TraceScope? scope = TraceScope.current;
    if (scope == null) return null;
    if (headers != null) {
      for (String name in headers.keys) {
        if (name.toLowerCase() == 'traceparent') return null;
      }
    }
    Span? span = scope.span;
    String parent;
    String? id;
    if (span == null) {
      parent = scope.context.traceparent;
    } else {
      id = _tracer.ids.spanId();
      parent = '00-${span.traceId}-$id-01';
      _issue(scope, id);
    }
    String? state = scope.traceState;
    Map<String, String> out = <String, String>{
      ...?headers,
      'traceparent': parent,
      if (state != null && !_has(headers, 'tracestate')) 'tracestate': state,
    };
    if (id != null) _sentIds[out] = id;
    return out;
  }

  /// the span IDs that [_addHeaders] sent in this scope and no span has
  /// taken yet
  static final Expando<List<String>> _issued = Expando<List<String>>(
    'dox_otel issued span ids',
  );

  /// the most IDs kept per scope; the oldest goes first
  static const int _maxIssued = 64;

  static void _issue(TraceScope scope, String id) {
    List<String> ids = _issued[scope] ??= <String>[];
    if (ids.length >= _maxIssued) ids.removeAt(0);
    ids.add(id);
  }

  /// [id] when dox_otel sent it in this scope and no span took it yet;
  /// it is taken now. Null else.
  static String? _take(TraceScope scope, String? id) {
    if (id == null) return null;
    List<String>? ids = _issued[scope];
    return ids != null && ids.remove(id) ? id : null;
  }

  /// The span ID of the `traceparent` in [headers] (any letter case), for
  /// a map that a later hook copied. Only an ID of [_issued] is taken, so
  /// a header that the app set (eg. forwarded from its caller) never
  /// gives its ID to the span.
  static String? _headerSpanId(Map<String, String> headers) {
    for (MapEntry<String, String> e in headers.entries) {
      if (e.key.toLowerCase() == 'traceparent') {
        return TraceContext.parse(e.value)?.spanId;
      }
    }
    return null;
  }

  static bool _has(Map<String, String>? headers, String name) {
    if (headers == null) return false;
    for (String key in headers.keys) {
      if (key.toLowerCase() == name) return true;
    }
    return false;
  }

  void _onRequest(
    String method,
    Uri url,
    Map<String, String> headers,
    DoxHttpClientResponseHead? response,
    Duration elapsed,
  ) {
    TraceScope? scope = TraceScope.current;
    Span? parent = scope?.span;
    if (scope == null || parent == null) return;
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
      spanId:
          _take(scope, _sentIds[headers]) ??
          _take(scope, _headerSpanId(headers)),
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

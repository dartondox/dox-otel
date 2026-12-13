import 'dart:async';
import 'dart:io';

import 'package:dox_core/dox_core.dart';
import 'package:dox_core/router/route_data.dart';
import 'package:dox_core/server/dox_server.dart';
import 'package:dox_core/utils/utils.dart' show requestPath;

import 'exception_event.dart';
import 'id_generator.dart';
import 'otel_tracer.dart';
import 'span.dart';
import 'trace_context.dart';
import 'trace_scope.dart';

/// The request wrapper of dox_otel (`DoxRequest.around`). `OtelProvider`
/// puts it in when dox_otel is on and `instruments.requests` is true.
/// Not for app code.
///
/// It continues the trace of a valid `traceparent` header, or starts a
/// new one, and runs the handling of the request in a zone with the
/// trace ([TraceScope]). A sampled request gets a SERVER span named
/// `{method} {route}`, with attributes after the OpenTelemetry HTTP
/// server conventions; the status is the one that was sent. A request
/// that is not sampled keeps only the trace context: no span, no
/// attributes, no clock read; it still runs in a zone, so its calls send
/// `traceparent` with flag `00`. A request to an ignored path gets no
/// zone at all.
///
/// It never sends a body, a cookie, session data or a header value
/// except `User-Agent`. The query is sent with the values of hidden keys
/// as `REDACTED`.
class OtelRequestHook {
  OtelRequestHook(this._tracerOf);

  final TracerSource _tracerOf;

  /// the `http.request.method` of each method of RFC 9110 and PATCH;
  /// others are `_OTHER`
  static const Map<String, Attribute> _methods = <String, Attribute>{
    'GET': Attribute.string('http.request.method', 'GET'),
    'HEAD': Attribute.string('http.request.method', 'HEAD'),
    'POST': Attribute.string('http.request.method', 'POST'),
    'PUT': Attribute.string('http.request.method', 'PUT'),
    'DELETE': Attribute.string('http.request.method', 'DELETE'),
    'CONNECT': Attribute.string('http.request.method', 'CONNECT'),
    'OPTIONS': Attribute.string('http.request.method', 'OPTIONS'),
    'TRACE': Attribute.string('http.request.method', 'TRACE'),
    'PATCH': Attribute.string('http.request.method', 'PATCH'),
  };

  static const Attribute _other = Attribute.string(
    'http.request.method',
    '_OTHER',
  );
  static const Attribute _http = Attribute.string('url.scheme', 'http');
  static const Attribute _https = Attribute.string('url.scheme', 'https');

  /// the span name of each route, for the method it was made for
  static final Expando<(String, String, String)> _names =
      Expando<(String, String, String)>('dox_otel span name');

  /// For `DoxRequest.around`. The cheapest path comes first: a new trace
  /// that is not sampled needs only the header lookup and the sample
  /// decision (one random number).
  FutureOr<void> around(DoxRequest req, RequestHandling handle) {
    OtelTracer? tracer = _tracerOf.tracer;
    // ratio 0 (the provider does not even put the hook in then)
    if (tracer == null || tracer.sampler.ratio == 0) return handle(req);
    if (tracer.hasIgnoredPaths &&
        tracer.ignores(requestPath(req.httpRequest))) {
      return handle(req);
    }
    List<String>? header = req.httpHeaders['traceparent'];
    TraceContext? parent = header != null && header.length == 1
        ? TraceContext.parse(header.first)
        : null;
    IdGenerator ids = tracer.ids;
    if (parent == null) {
      // a new trace: its random bytes first, the decision from them; no
      // text of the ID unless it is sampled
      ids.nextTrace();
      if (!tracer.sampler.sampleNew(ids.traceRandomness)) {
        return TraceScope.unsampled(
          null,
          ids,
          traceHigh: ids.traceHigh,
          traceLow: ids.traceLow,
        ).run(() => handle(req));
      }
    }
    // the tracestate of a caller whose traceparent is not valid is not read
    String? state = parent == null ? null : _joined(req, 'tracestate');
    if (parent != null && !tracer.sampler.sampleParent(parent)) {
      return TraceScope.unsampled(
        parent,
        ids,
        traceState: state,
      ).run(() => handle(req));
    }
    String traceId =
        parent?.traceId ?? ids.traceIdOf(ids.traceHigh, ids.traceLow);
    if (tracer.exporter.dropWhenFull()) {
      // the buffer is full: the SERVER span is dropped (and counted) now,
      // so it and its child spans build nothing; the decision goes on
      return TraceScope.unrecorded(
        TraceContext(traceId, ids.spanId(), sampled: true),
        traceState: state,
      ).run(() => handle(req));
    }
    Span span = Span(
      traceId: traceId,
      spanId: tracer.ids.spanId(),
      parentSpanId: parent?.spanId,
      name: req.method,
      kind: SpanKind.server,
      startMicros: tracer.now(),
    );
    TraceScope scope = TraceScope.sampled(span, traceState: state);
    FutureOr<void> result;
    try {
      result = scope.run(() => handle(req));
    } catch (error, stackTrace) {
      _failed(tracer, req, span, error, stackTrace);
      rethrow;
    }
    if (result is Future<void>) {
      return result.then(
        (void _) => _end(tracer, req, span),
        onError: (Object error, StackTrace stackTrace) {
          _failed(tracer, req, span, error, stackTrace);
          Error.throwWithStackTrace(error, stackTrace);
        },
      );
    }
    _end(tracer, req, span);
    return null;
  }

  /// The handling threw: only a wrapper of `DoxRequest.around` that runs
  /// inside this one can do that, as the handling answers its own errors.
  /// dox_core sends the error answer after this, outside the trace: the
  /// span gets the status of that answer and the exception event now.
  void _failed(
    OtelTracer tracer,
    DoxRequest req,
    Span span,
    Object error,
    StackTrace stackTrace,
  ) {
    HttpResponse res = req.httpRequest.response;
    int status = DoxServer.adapter.answerStarted(res)
        ? res.statusCode
        : error is IHttpException
        ? error.code
        : 500;
    addExceptionEvent(tracer, span, error, stackTrace);
    _end(tracer, req, span, status: status);
  }

  void _end(OtelTracer tracer, DoxRequest req, Span span, {int? status}) {
    try {
      HttpRequest raw = req.httpRequest;
      // the status that was sent, also of an error answer
      int sent = status ?? raw.response.statusCode;
      String method = req.method;
      Attribute? methodAttribute = _methods[method];
      RouteData route = req.route;
      String pattern = route.path;
      List<Attribute> a = span.attributes;
      a.add(methodAttribute ?? _other);
      if (methodAttribute == null) {
        a.add(Attribute.string('http.request.method_original', method));
      }
      // the path and the query as they came, with no Uri when the server
      // can give them
      a.add(Attribute.string('url.path', requestPath(raw)));
      String query = DoxServer.adapter.plainQuery(raw) ?? req.uri.query;
      if (query.isNotEmpty) {
        a.add(Attribute.string('url.query', tracer.urlMask.query(query)));
      }
      a.add(_scheme(req) == 'https' ? _https : _http);
      if (pattern.isNotEmpty) a.add(Attribute.string('http.route', pattern));
      a.add(Attribute.int('http.response.status_code', sent));
      if (tracer.config.captureClientAddress) {
        String ip = req.ip();
        if (ip != UNKNOWN) a.add(Attribute.string('client.address', ip));
      }
      String? agent = _one(req, 'user-agent');
      if (agent != null) a.add(Attribute.string('user_agent.original', agent));
      span.name = nameOf(route, method, methodAttribute != null);
      if (sent >= 500) {
        span.status = SpanStatus.error;
        if (!OtelTracer.hasAttribute(span, 'error.type')) {
          a.add(Attribute.string('error.type', '$sent'));
        }
      } else if (span.status == SpanStatus.error) {
        // an error the app rendered as 4xx: not an error of a SERVER
        // span; its exception event stays
        span.status = SpanStatus.unset;
        _removeErrorType(a);
      }
    } catch (_) {
      // the span still goes, with what it has
    }
    tracer.end(span);
  }

  /// The scheme with no read of the peer address: the server gives it,
  /// unless trusted proxies may change it (`X-Forwarded-Proto`).
  static String _scheme(DoxRequest req) {
    if (Dox().config.trustedProxies.isNotEmpty) return req.scheme();
    return DoxServer.adapter.scheme(req.httpRequest) ?? req.scheme();
  }

  /// `{method} {route}`, made once per route and method
  static String nameOf(RouteData route, String method, bool known) {
    (String, String, String)? kept = _names[route];
    // the path of a route can change: the name is used only for the
    // same path object
    if (kept != null && kept.$1 == method && identical(kept.$2, route.path)) {
      return kept.$3;
    }
    String head = known ? method : 'HTTP';
    String name = route.path.isEmpty ? head : '$head ${route.path}';
    if (known) _names[route] = (method, route.path, name);
    return name;
  }

  static void _removeErrorType(List<Attribute> attributes) {
    for (int i = attributes.length - 1; i >= 0; i--) {
      if (attributes[i].key == 'error.type') attributes.removeAt(i);
    }
  }

  /// the one value of the header [name]; null when it is missing or
  /// came more than once
  static String? _one(DoxRequest req, String name) {
    List<String>? values = req.httpHeaders[name];
    return values != null && values.length == 1 ? values.first : null;
  }

  /// the values of the header [name], joined with `,`
  static String? _joined(DoxRequest req, String name) {
    List<String>? values = req.httpHeaders[name];
    if (values == null || values.isEmpty) return null;
    return values.length == 1 ? values.first : values.join(',');
  }
}

/// gives the tracer of this isolate, or null when there is none
abstract interface class TracerSource {
  OtelTracer? get tracer;
}

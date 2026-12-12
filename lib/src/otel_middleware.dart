import 'dart:async';

import 'package:dox_core/dox_core.dart';

import 'otel_tracer.dart';
import 'span.dart';
import 'trace_context.dart';
import 'trace_scope.dart';

/// The global middleware of dox_otel. `OtelProvider` adds it when
/// dox_otel is on and `instruments.requests` is true. Not for app code.
///
/// It continues the trace of a valid `traceparent` header, or starts a
/// new one, and runs the rest of the request in a zone with the trace
/// ([TraceScope]). A sampled request gets a SERVER span named
/// `{method} {route}`, with attributes after the OpenTelemetry HTTP
/// server conventions. A request that is not sampled keeps only the
/// trace context: no span, no attributes, no clock read. A request to an
/// ignored path gets no zone at all.
///
/// It never sends a body, a cookie, session data or a header value
/// except `User-Agent`. The query is sent with the values of hidden keys
/// as `REDACTED`.
///
/// One instance per provider: it reads the tracer of the provider at
/// each request, so a second `setup()` in one isolate changes the tracer
/// and does not add a second middleware.
class OtelMiddleware implements IDoxNextMiddleware {
  OtelMiddleware(this._tracerOf);

  final TracerSource _tracerOf;

  /// the methods of RFC 9110 and PATCH; others are `_OTHER`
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
  Future<DoxResponse> handle(DoxRequest req, Next next) {
    OtelTracer? tracer = _tracerOf.tracer;
    if (tracer == null || tracer.ignores(req.uri.path)) return next();
    TraceContext? parent = TraceContext.parse(_one(req, 'traceparent'));
    // the tracestate of a caller whose traceparent is not valid is not read
    String? state = parent == null ? null : _joined(req, 'tracestate');
    if (!tracer.sampler.sample(parent)) {
      return TraceScope.unsampled(
        parent,
        tracer.ids,
        traceState: state,
      ).run(next);
    }
    Span span = Span(
      traceId: parent?.traceId ?? tracer.ids.traceId(),
      spanId: tracer.ids.spanId(),
      parentSpanId: parent?.spanId,
      name: req.method,
      kind: SpanKind.server,
      startMicros: tracer.now(),
    );
    return _traced(
      tracer,
      req,
      next,
      TraceScope.sampled(span, traceState: state),
    );
  }

  Future<DoxResponse> _traced(
    OtelTracer tracer,
    DoxRequest req,
    Next next,
    TraceScope scope,
  ) async {
    DoxResponse? res;
    try {
      DoxResponse answer = await scope.run(next);
      res = answer;
      return answer;
    } finally {
      _end(tracer, req, res, scope.span!);
    }
  }

  void _end(OtelTracer tracer, DoxRequest req, DoxResponse? res, Span span) {
    try {
      int status = res == null ? 500 : _statusOf(res);
      String method = req.method;
      bool known = _knownMethods.contains(method);
      String route = req.route.path;
      List<Attribute> a = span.attributes;
      a.add(Attribute.string('http.request.method', known ? method : '_OTHER'));
      if (!known) {
        a.add(Attribute.string('http.request.method_original', method));
      }
      Uri uri = req.uri;
      a.add(Attribute.string('url.path', uri.path));
      if (uri.query.isNotEmpty) {
        a.add(Attribute.string('url.query', tracer.urlMask.query(uri.query)));
      }
      a.add(Attribute.string('url.scheme', req.scheme()));
      if (route.isNotEmpty) a.add(Attribute.string('http.route', route));
      a.add(Attribute.int('http.response.status_code', status));
      String ip = req.ip();
      if (ip != UNKNOWN) a.add(Attribute.string('client.address', ip));
      String? agent = _one(req, 'user-agent');
      if (agent != null) a.add(Attribute.string('user_agent.original', agent));
      String name = known ? method : 'HTTP';
      span.name = route.isEmpty ? name : '$name $route';
      if (status >= 500) {
        span.status = SpanStatus.error;
        if (!OtelTracer.hasAttribute(span, 'error.type')) {
          a.add(Attribute.string('error.type', '$status'));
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

  /// the status the client gets. An error object as content is a 500,
  /// like the response handler sends it.
  static int _statusOf(DoxResponse res) {
    int? status = res.status;
    if (status != null) return status;
    Object? content = res.getContent();
    if (content is IHttpException) return content.code;
    if (content is Error || content is Exception) return 500;
    return 200;
  }
}

/// gives the tracer of this isolate, or null when there is none
abstract interface class TracerSource {
  OtelTracer? get tracer;
}

import 'dart:async';

import 'package:dox_core/dox_core.dart';

import 'otel_tracer.dart';
import 'span.dart';
import 'trace_context.dart';
import 'trace_scope.dart';

/// V1 (true): every request that is not ignored runs in a zone with a
/// [TraceScope], also a new trace that is not sampled, so its calls send
/// `traceparent` with flag `00`. V2 (false): a new trace that is not
/// sampled gets no zone and costs only the header lookup and one random
/// number; its calls send no `traceparent`. A request with a valid
/// `traceparent` keeps its zone in both.
///
/// V1 is the default. Build with `-Ddox_otel.unsampled_zone=false` (for
/// `dart compile exe`, `dart run` or `dart build`) for V2.
const bool zoneForUnsampledNewTraces = bool.fromEnvironment(
  'dox_otel.unsampled_zone',
  defaultValue: true,
);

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
/// attributes, no clock read (see [zoneForUnsampledNewTraces]). A
/// request to an ignored path gets no zone at all.
///
/// It never sends a body, a cookie, session data or a header value
/// except `User-Agent`. The query is sent with the values of hidden keys
/// as `REDACTED`.
class OtelRequestHook {
  OtelRequestHook(this._tracerOf);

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

  /// For `DoxRequest.around`. The cheapest path comes first: a new trace
  /// that is not sampled needs only the header lookup and the sample
  /// decision (one random number).
  FutureOr<void> around(DoxRequest req, RequestHandling handle) {
    OtelTracer? tracer = _tracerOf.tracer;
    if (tracer == null ||
        tracer.hasIgnoredPaths && tracer.ignores(req.uri.path)) {
      return handle(req);
    }
    List<String>? header = req.httpHeaders['traceparent'];
    if (header == null && !tracer.sampler.sample(null)) {
      if (!zoneForUnsampledNewTraces) return handle(req);
      return TraceScope.unsampled(null, tracer.ids).run(() => handle(req));
    }
    TraceContext? parent = header != null && header.length == 1
        ? TraceContext.parse(header.first)
        : null;
    // the tracestate of a caller whose traceparent is not valid is not read
    String? state = parent == null ? null : _joined(req, 'tracestate');
    // no header: sampled above; else the parent decides
    if (header != null && !tracer.sampler.sample(parent)) {
      return TraceScope.unsampled(
        parent,
        tracer.ids,
        traceState: state,
      ).run(() => handle(req));
    }
    Span span = Span(
      traceId: parent?.traceId ?? tracer.ids.traceId(),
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
    } catch (_) {
      _end(tracer, req, span);
      rethrow;
    }
    if (result is Future<void>) {
      return result.whenComplete(() => _end(tracer, req, span));
    }
    _end(tracer, req, span);
    return null;
  }

  void _end(OtelTracer tracer, DoxRequest req, Span span) {
    try {
      // the status that was sent, also of an error answer
      int status = req.httpRequest.response.statusCode;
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
}

/// gives the tracer of this isolate, or null when there is none
abstract interface class TracerSource {
  OtelTracer? get tracer;
}

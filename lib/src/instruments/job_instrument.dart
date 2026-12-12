import 'package:dox_queue/dox_queue.dart';

import '../exception_event.dart';
import '../otel_tracer.dart';
import '../span.dart';
import '../trace_scope.dart';
import 'instrument.dart';

/// A CONSUMER span for each run of a job of dox_queue, as the root of a
/// new trace with its own sample decision, so the queries of the job sit
/// below it. Named and attributed after the OpenTelemetry messaging
/// conventions (in Development): `process {queue}`, with
/// `messaging.system.name` `dox_queue`, `messaging.operation.name` and
/// `messaging.operation.type` `process`, `messaging.destination.name`
/// (the queue) and `messaging.message.id` (the job id), and our own
/// `dox.job.name` and `dox.job.attempt` (the try).
///
/// A job that throws is ERROR with an `exception` event; the error goes
/// on as it was. Uses `JobMiddleware.global` and `QueueEvent` of the
/// `processing` step (for the queue, the id and the try). A job run with
/// `dispatchSync()` has no such step: it gets the queue of its class and
/// try 1.
class JobInstrument extends Instrument {
  JobInstrument(this._tracer);

  final OtelTracer _tracer;

  late final _JobSpans _middleware = _JobSpans(_tracer);

  @override
  void start() {
    if (!JobMiddleware.global.contains(_middleware)) {
      JobMiddleware.global.add(_middleware);
    }
    QueueEvent.removeListener(QueueEventType.processing, _onProcessing);
    QueueEvent.listen(QueueEventType.processing, _onProcessing);
  }

  @override
  void stop() {
    JobMiddleware.global.remove(_middleware);
    QueueEvent.removeListener(QueueEventType.processing, _onProcessing);
  }

  static void _onProcessing(QueueEvent e) {
    DoxJob? job = e.job;
    if (job != null) _JobSpans.info[job] = e;
  }
}

class _JobSpans extends JobMiddleware {
  _JobSpans(this._tracer);

  final OtelTracer _tracer;

  /// the `processing` event of each job that a worker runs now
  static final Expando<QueueEvent> info = Expando<QueueEvent>('dox_otel job');

  @override
  Future<void> handle(DoxJob job, JobNext next) async {
    OtelTracer tracer = _tracer;
    QueueEvent? event = info[job];
    info[job] = null;
    String queue = event?.queue ?? job.queue;
    Span? span = tracer.startRoot('process $queue', SpanKind.consumer);
    if (span == null) {
      return TraceScope.unsampled(null, tracer.ids).run(next);
    }
    try {
      await TraceScope.sampled(span).run(next);
    } catch (error, stack) {
      addExceptionEvent(tracer, span, error, stack);
      rethrow;
    } finally {
      String? id = event?.id;
      span.attributes.addAll(<Attribute>[
        const Attribute.string('messaging.system.name', 'dox_queue'),
        const Attribute.string('messaging.operation.name', 'process'),
        const Attribute.string('messaging.operation.type', 'process'),
        Attribute.string('messaging.destination.name', queue),
        if (id != null) Attribute.string('messaging.message.id', id),
        Attribute.string('dox.job.name', event?.name ?? '${job.runtimeType}'),
        Attribute.int('dox.job.attempt', event == null ? 1 : event.attempts),
      ]);
      tracer.end(span);
    }
  }
}

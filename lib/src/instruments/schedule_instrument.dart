import 'package:dox_scheduler/dox_scheduler.dart';

import '../held_scope.dart';
import '../exception_event.dart';
import '../otel_tracer.dart';
import '../span.dart';
import 'instrument.dart';

/// An INTERNAL span for each run of a task of dox_scheduler, named after
/// the task, as the root of a new trace with its own sample decision, so
/// the queries of the task sit below it. There is no OpenTelemetry
/// convention for a scheduled task: the outcome is `dox.schedule.outcome`
/// (`ran` or `failed`). The child spans of a run wait until it ends; a
/// run that a filter or a lock skipped sends no span at all. A failed run is ERROR, with an `exception` event when the task
/// threw.
///
/// Uses `Scheduler.around` (one slot, kept as in `RedisInstrument`) and
/// a failure hook on each task.
class ScheduleInstrument extends Instrument {
  ScheduleInstrument(this._tracer);

  final OtelTracer _tracer;

  static ScheduleInstrument? _active;

  static bool _put = false;

  /// the tasks that have the failure hook
  static final Expando<bool> _hooked = Expando<bool>('dox_otel task');

  @override
  void start() {
    _active = this;
    if (_put && Scheduler.around != null) return;
    _put = true;
    TaskAround? previous = Scheduler.around;
    Scheduler.around = (ScheduledTask task, TaskRun run) {
      TaskRun inner = previous == null ? run : () => previous(task, run);
      ScheduleInstrument? active = _active;
      return active == null ? inner() : active._around(task, inner);
    };
  }

  @override
  void stop() {
    if (identical(_active, this)) _active = null;
  }

  Future<TaskOutcome> _around(ScheduledTask task, TaskRun run) async {
    OtelTracer tracer = _tracer;
    if (_hooked[task] != true) {
      _hooked[task] = true;
      task.failureHooks.add(_failed);
    }
    Span? span = tracer.startRoot(task.name, SpanKind.internal);
    if (span == null) return tracer.unsampledScope().run(run);
    HeldTraceScope scope = HeldTraceScope(
      span,
      // one place is left for the root
      maxSpans: tracer.exporter.buffer.maxSpans - 1,
      maxBytes: tracer.exporter.buffer.maxBytes,
    );
    TaskOutcome? outcome;
    try {
      TaskOutcome result = await scope.run(run);
      outcome = result;
      return result;
    } catch (error, stack) {
      addExceptionEvent(tracer, span, error, stack);
      rethrow;
    } finally {
      bool skipped = outcome == TaskOutcome.skipped;
      List<Span> held = scope.release(keep: !skipped);
      if (!skipped) {
        tracer.exporter.countDropped(scope.dropped);
        TaskOutcome done = outcome ?? TaskOutcome.failed;
        span.attributes.add(
          Attribute.string('dox.schedule.outcome', done.name),
        );
        if (done == TaskOutcome.failed) {
          span.status = SpanStatus.error;
          if (!OtelTracer.hasAttribute(span, 'error.type')) {
            span.attributes.add(const Attribute.string('error.type', 'failed'));
          }
        }
        // the root first: with many children it must not be the span that
        // a full buffer drops
        tracer.end(span);
        for (Span child in held) {
          tracer.exporter.add(child);
        }
      }
    }
  }

  /// the failure hook of a task: it runs in the zone of the run
  static void _failed(Object error, StackTrace stack) {
    _active?._tracer.recordException(error, stack);
  }
}

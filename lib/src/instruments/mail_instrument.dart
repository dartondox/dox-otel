import 'package:dox_mailer/dox_mailer.dart'
    show
        Mail,
        Notification,
        NotificationChannel,
        NotificationListener,
        SentMessage;

import '../otel_tracer.dart';
import '../span.dart';
import '../trace_scope.dart';
import 'instrument.dart';

/// An INTERNAL span `mail send` for each email of dox_mailer, and
/// `notification send` for each notification on each channel. There is
/// no OpenTelemetry convention for them. No address, subject or body is
/// sent; a notification has `dox.notification.name` and
/// `dox.notification.channel` (the class names). A failed notification
/// is ERROR. The hooks give no time, so the spans have none.
///
/// Uses `Mail.onSent` and `Notification.sentListener`. `Mail.onSent`
/// can not be removed and a mail provider may clear it in its own
/// `setup()`, so it is added in [start] and again in [boot]; each email
/// makes one span. `Notification.sentListener` has one slot, kept as in
/// `RedisInstrument`.
class MailInstrument extends Instrument {
  MailInstrument(this._tracer);

  final OtelTracer _tracer;

  static MailInstrument? _active;

  static bool _notificationPut = false;

  /// the emails that have a span already
  static final Expando<bool> _seen = Expando<bool>('dox_otel mail');

  @override
  void start() {
    _active = this;
    Mail.onSent(_onSent);
    if (!_notificationPut || Notification.sentListener == null) {
      _notificationPut = true;
      NotificationListener? previous = Notification.sentListener;
      Notification.sentListener =
          (Object who, Notification n, NotificationChannel c, Object? error) {
            previous?.call(who, n, c, error);
            _active?._onNotification(n, c, error);
          };
    }
  }

  @override
  void boot() => Mail.onSent(_onSent);

  @override
  void stop() {
    if (identical(_active, this)) _active = null;
  }

  static void _onSent(SentMessage sent) {
    MailInstrument? active = _active;
    if (active == null || _seen[sent] == true) return;
    Span? parent = TraceScope.current?.span;
    if (parent == null) return;
    _seen[sent] = true;
    OtelTracer tracer = active._tracer;
    tracer.send(
      tracer.child(
        parent,
        'mail send',
        SpanKind.internal,
        Duration.zero,
        const <Attribute>[],
      ),
    );
  }

  void _onNotification(
    Notification notification,
    NotificationChannel channel,
    Object? error,
  ) {
    Span? parent = TraceScope.current?.span;
    if (parent == null) return;
    OtelTracer tracer = _tracer;
    List<Attribute> a = <Attribute>[
      Attribute.string('dox.notification.name', '${notification.runtimeType}'),
      Attribute.string('dox.notification.channel', '${channel.runtimeType}'),
    ];
    Span span = tracer.child(
      parent,
      'notification send',
      SpanKind.internal,
      Duration.zero,
      a,
    );
    if (error != null) {
      span.status = SpanStatus.error;
      a.add(Attribute.string('error.type', '${error.runtimeType}'));
    }
    tracer.send(span);
  }
}

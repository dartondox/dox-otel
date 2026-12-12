import 'package:dox_mailer/dox_mailer.dart';
import 'package:dox_otel/src/instruments/mail_instrument.dart';
import 'package:test/test.dart';

import 'support/tracing.dart';

class Welcome extends Notification {
  const Welcome();

  @override
  List<NotificationChannel> via(Object notifiable) => <NotificationChannel>[];
}

class SmsChannel implements NotificationChannel {
  const SmsChannel();

  @override
  Future<void> send(Object notifiable, Notification notification) async {}
}

void main() {
  test('one span per email, no address; notifications by class', () async {
    Mail.clearHooks();
    Tracing t = await Tracing.start();
    MailInstrument instrument = MailInstrument(t.tracer)..start();
    // the hook added twice (start and boot) still makes one span
    instrument.boot();
    addTearDown(instrument.stop);
    Mailer mailer = Mailer('array', ArrayTransport());
    Message message = Message(
      from: Address('from@example.com'),
      to: <Address>[Address('secret-person@example.com')],
      subject: 'secret subject',
      text: 'secret body',
    );
    await t.inTrace(() async {
      await mailer.send(message);
      Notification.sentListener!(
        Object(),
        const Welcome(),
        const SmsChannel(),
        null,
      );
      Notification.sentListener!(
        Object(),
        const Welcome(),
        const SmsChannel(),
        StateError('down'),
      );
    });
    await mailer.send(message);
    await t.inUnsampled(() => mailer.send(message));
    List<Map<String, Object?>> spans = await t.spans();
    expect(spans.map((Map<String, Object?> s) => s['name']), <String>[
      'mail send',
      'notification send',
      'notification send',
    ]);
    expect(spans.first['parentSpanId'], t.root.spanId);
    expect(spans.first.containsKey('attributes'), isFalse);
    expect(attributesOf(spans[1]), <String, Object?>{
      'dox.notification.name': 'Welcome',
      'dox.notification.channel': 'SmsChannel',
    });
    expect((spans[2]['status'] as Map<String, Object?>)['code'], 2);
    expect(attributesOf(spans[2])['error.type'], 'StateError');
    expect('$spans', isNot(contains('secret')));
  });
}

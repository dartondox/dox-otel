import 'dart:convert';

import 'package:dox_core/dox_core.dart';
import 'package:dox_core/testing.dart';
import 'package:dox_core/utils/log_buffer.dart';
import 'package:dox_otel/dox_otel.dart';
import 'package:test/test.dart';

import 'support/receiver.dart';

class LogRouter extends Router {
  @override
  void register() {
    Route.get('log', log);
  }

  /// logs one line after an await, and returns the IDs of its span
  Future<Map<String, Object?>> log(DoxRequest req) async {
    await Future<void>.delayed(const Duration(milliseconds: 1));
    Logger.warn('inside');
    Span span = TraceScope.current!.span!;
    return <String, Object?>{'trace': span.traceId, 'span': span.spanId};
  }
}

/// the JSON lines that were written with the message [message]
List<Map<String, Object?>> linesOf(List<String> writes, String message) =>
    <Map<String, Object?>>[
      for (String w in writes)
        for (String l in w.split('\n'))
          if (l.isNotEmpty && jsonDecode(l)['message'] == message)
            jsonDecode(l) as Map<String, Object?>,
    ];

void main() {
  late Receiver receiver;
  late DoxTestClient client;
  late OtelProvider provider;
  List<String> writes = <String>[];

  setUpAll(() async {
    LogBuffer.writer = writes.add;
    receiver = await Receiver.start();
    provider = OtelProvider(
      OtelConfig(
        enabled: true,
        protocol: OtlpProtocol.httpJson,
        endpoint: '${receiver.endpoint}',
        datadogLogIds: true,
      ),
    );
    client = await DoxTestClient.start(
      AppConfig(
        appKey: 'k' * 32,
        logger: LoggerConfig(enabled: true),
        routers: <Router>[LogRouter()],
        providers: <DoxProvider>[provider],
      ),
    );
  });

  tearDownAll(() async {
    await client.close();
    await receiver.close();
  });

  setUp(writes.clear);

  test('a log in a traced request has its trace_id and span_id', () async {
    Map<String, Object?> ids =
        (await client.get('/log')).json as Map<String, Object?>;
    LogBuffer.flush();
    Map<String, Object?> line = linesOf(writes, 'inside').single;
    expect(line['trace_id'], ids['trace']);
    expect(line['span_id'], ids['span']);
    expect(line['trace_id'], matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(line['span_id'], matches(RegExp(r'^[0-9a-f]{16}$')));
    String trace = ids['trace'] as String;
    String span = ids['span'] as String;
    expect(line['dd'], <String, Object?>{
      'trace_id': BigInt.parse(trace.substring(16), radix: 16).toString(),
      'span_id': BigInt.parse(span, radix: 16).toString(),
    });
  });

  test('a log outside a request has no trace fields', () {
    Logger.warn('outside');
    LogBuffer.flush();
    Map<String, Object?> line = linesOf(writes, 'outside').single;
    expect(line.containsKey('trace_id'), isFalse);
    expect(line.containsKey('span_id'), isFalse);
    expect(line.containsKey('dd'), isFalse);
  });

  test('lowDecimal reads the low 64 bits as unsigned', () {
    expect(OtelProvider.lowDecimal('f' * 16), '18446744073709551615');
    expect(OtelProvider.lowDecimal('${'a' * 16}${'0' * 15}1'), '1');
    expect(OtelProvider.lowDecimal('8${'0' * 15}'), '9223372036854775808');
    expect(OtelProvider.lowDecimal('ABCDEF0123456789'), '12379813738877118345');
    IdGenerator ids = IdGenerator();
    for (int i = 0; i < 1000; i++) {
      String id = i.isEven ? ids.traceId() : ids.spanId();
      String low = id.substring(id.length - 16);
      expect(
        OtelProvider.lowDecimal(id),
        BigInt.parse(low, radix: 16).toString(),
      );
    }
  });

  test('the Datadog fields are off by default', () {
    expect(OtelConfig().datadogLogIds, isFalse);
  });
}

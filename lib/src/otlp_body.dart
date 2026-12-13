import 'dart:typed_data';

import 'span.dart';

/// The wire format of the OTLP/HTTP export: the body of the request and
/// the reading of the answer. [OtlpProtobufEncoder] (`http/protobuf`, the
/// default) and `OtlpEncoder` (`http/json`) implement it.
abstract interface class OtlpBody {
  /// the `Content-Type` of the request
  String get contentType;

  /// [spans] as the body of one `ExportTraceServiceRequest`
  Uint8List encode(List<Span> spans);

  /// Encodes [span] alone, as one item of the spans of a request, into
  /// [record]; gives its length. The bytes are good until the next call:
  /// copy them before (`SpanBuffer.add`).
  int writeRecord(Span span);

  /// the bytes of the last [writeRecord], from 0 to its length
  Uint8List get record;

  /// The [record] is copied (or dropped): lets go of the memory of a
  /// huge span at once, so an app that goes idle does not keep it.
  void releaseRecord();

  /// the body of one request with the first [count] records of [records]
  Uint8List join(SpanRecords records, int count);

  /// `partial_success.rejected_spans` of a 2xx answer [body], or 0 for
  /// none or a body that can not be read; it never throws
  int rejectedSpans(Uint8List body);

  /// the message of the error answer [body] (a `Status`), or null; it
  /// never throws
  String? errorMessage(Uint8List body);
}

/// Encoded spans that wait (`SpanBuffer`), as [OtlpBody.join] reads them.
abstract interface class SpanRecords {
  /// the length of record [index] (0 is the oldest)
  int recordLength(int index);

  /// copies record [index] into [out] at [at]; gives the end
  int copyRecord(int index, Uint8List out, int at);
}

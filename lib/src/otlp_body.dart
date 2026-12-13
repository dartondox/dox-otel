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

  /// `partial_success.rejected_spans` of a 2xx answer [body], or 0 for
  /// none or a body that can not be read; it never throws
  int rejectedSpans(Uint8List body);

  /// the message of the error answer [body] (a `Status`), or null; it
  /// never throws
  String? errorMessage(Uint8List body);
}

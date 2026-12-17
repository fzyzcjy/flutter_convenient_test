import 'package:convenient_test_common_dart/convenient_test_common_dart.dart';
import 'package:protobuf/protobuf.dart';

/// Saved runs concatenate Protobuf batches. Screenshots can push the file
/// beyond Protobuf's default size limit, so allow up to 1 GiB.
ReportCollection decodeSavedReport(List<int> bytes) {
  final reader = CodedBufferReader(bytes, sizeLimit: 1 << 30);
  return ReportCollection.create()..mergeFromCodedBufferReader(reader);
}

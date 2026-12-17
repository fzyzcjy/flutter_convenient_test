import 'dart:convert';
import 'dart:io';

import 'package:convenient_test_manager_dart/services/cucumber_report_exporter.dart';
import 'package:convenient_test_manager_dart/services/misc_dart_service.dart';
import 'package:cucumber_messages/cucumber_messages.dart';
import 'package:protobuf/protobuf.dart';

const _usage =
    'Usage: dart run bin/export_cucumber.dart <report.bin> <messages.ndjson>';

Future<void> main(List<String> args) async {
  if (args.length == 1 && (args.single == '--help' || args.single == '-h')) {
    stdout.writeln(_usage);
    return;
  }
  if (args.length != 2) {
    stderr.writeln(_usage);
    exitCode = 64;
    return;
  }

  final input = File(args[0]);
  final output = File(args[1]);
  try {
    if (await output.exists() &&
        await FileSystemEntity.identical(
          await input.resolveSymbolicLinks(),
          await output.resolveSymbolicLinks(),
        )) {
      throw const FormatException(
        'The input and output must be different files.',
      );
    }

    final messages = exportCucumberReport(
      decodeSavedReport(await input.readAsBytes()),
      reportName: input.uri.pathSegments.last,
    );
    await _writeReport(output, messages);
  } on FileSystemException catch (error) {
    stderr.writeln('Could not export Cucumber Messages: $error');
    exitCode = 1;
  } on InvalidProtocolBufferException {
    stderr.writeln('Invalid Convenient Test Protobuf report: ${input.path}');
    exitCode = 1;
  } on FormatException catch (error) {
    stderr.writeln('Could not export Cucumber Messages: ${error.message}');
    exitCode = 1;
  }
}

Future<void> _writeReport(File output, Iterable<Envelope> messages) async {
  // Only replace an existing export once the entire report was written.
  await output.parent.create(recursive: true);
  final temp = await output.parent.createTemp('.cucumber-export-');
  try {
    final staged = File('${temp.path}/messages.ndjson');
    final lines = encodeNdjsonEnvelopes(Stream.fromIterable(messages));
    await lines.transform(utf8.encoder).pipe(staged.openWrite());
    await staged.rename(output.path);
  } finally {
    await temp.delete(recursive: true);
  }
}

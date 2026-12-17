import 'dart:convert';
import 'dart:io';

import 'package:convenient_test_common_dart/convenient_test_common_dart.dart';
import 'package:convenient_test_manager_dart/services/cucumber_report_exporter.dart';
import 'package:cucumber_messages/cucumber_messages.dart';
import 'package:protobuf/protobuf.dart';

const _usage =
    'Usage: dart run convenient_test_manager_dart:export_cucumber '
    '<saved-report> <messages.ndjson>';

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

    final report = ReportCollection.fromBuffer(await input.readAsBytes());
    if (report.items.isEmpty) {
      throw const FormatException('The saved report contains no report items.');
    }

    await output.parent.create(recursive: true);
    final temp = await output.parent.createTemp('.cucumber-export-');
    try {
      final staged = File('${temp.path}/messages.ndjson');
      final envelopes = exportCucumberReport(
        report,
        reportName: input.uri.pathSegments.last,
      );
      await encodeNdjsonEnvelopes(
        Stream.fromIterable(envelopes),
      ).transform(utf8.encoder).pipe(staged.openWrite());
      await staged.rename(output.path);
    } finally {
      await temp.delete(recursive: true);
    }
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

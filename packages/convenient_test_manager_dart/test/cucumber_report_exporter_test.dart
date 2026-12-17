import 'dart:convert';
import 'dart:io';

import 'package:convenient_test_common_dart/convenient_test_common_dart.dart';
import 'package:convenient_test_manager_dart/services/cucumber_report_exporter.dart';
import 'package:cucumber_messages/cucumber_messages.dart' as cm;
import 'package:fixnum/fixnum.dart';
import 'package:test/test.dart';

import '../bin/convenient_test_manager_dart.dart' as cli;

void main() {
  test('exports both screenshots on the matching visit step', () async {
    final dir = await Directory.systemTemp.createTemp('cucumber_test');
    addTearDown(() => dir.delete(recursive: true));
    final input = File('${dir.path}/report.bin');
    final output = File('${dir.path}/messages.ndjson');
    final items = [
      _log(1, 'VISIT'),
      _snapshot(1, 'before', [1, 2]),
      _log(2, 'VISIT', message: '/other'),
      _snapshot(2, 'after', [3]),
      _log(1, 'VISIT', message: '/checkout'),
      _snapshot(1, 'after', [4, 5]),
      _complete('Checkout', 'success'),
    ];
    // The report saver appends a separate Protobuf message for each batch.
    await input.writeAsBytes([
      for (final item in items)
        ...ReportCollection(items: [item]).writeToBuffer(),
    ]);
    await cli.main(['export-cucumber', input.path, output.path]);
    final messages = (await output.readAsLines())
        .map(cm.parseEnvelopeJson)
        .toList();
    final pickle = messages.map((e) => e.pickle).nonNulls.single;
    expect(pickle.steps.map((step) => step.text), [
      'VISIT /checkout',
      'VISIT /other',
    ]);

    final testCase = messages.map((e) => e.testCase).nonNulls.single;
    final started = messages.map((e) => e.testCaseStarted).nonNulls.single;
    final visit = testCase.testSteps.first;
    expect(visit.pickleStepId, pickle.steps.first.id);
    final images = messages
        .map((e) => e.attachment)
        .nonNulls
        .where((image) => image.testStepId == visit.id);
    expect(images.map((image) => image.fileName), ['before.png', 'after.png']);
    expect(images.map((image) => base64Decode(image.body)), [
      [1, 2],
      [4, 5],
    ]);
    for (final image in images) {
      expect(image.testCaseStartedId, started.id);
      expect(image.mediaType, 'image/png');
      expect(image.contentEncoding, cm.AttachmentContentEncoding.base64);
    }
    expect(messages.last.testRunFinished!.success, isTrue);
  });

  test('reports a failed assertion once even without a runner result', () {
    final messages = _export([
      _log(1, 'VISIT', message: '/checkout'),
      _log(2, 'ASSERT'),
      _log(2, 'ASSERT', error: 'Order not found'),
    ]);
    final results = messages
        .map((e) => e.testStepFinished?.testStepResult)
        .nonNulls;
    expect(results.map((result) => result.status), [
      cm.TestStepResultStatus.passed,
      cm.TestStepResultStatus.failed,
    ]);
    expect(results.last.message, 'Order not found');
    expect(messages.last.testRunFinished!.success, isFalse);
  });

  test('uses final runner results and omits unexecuted tests and hooks', () {
    final messages = _export([
      ReportItem(
        suiteInfoProto: SuiteInfoProto(
          tests: [
            for (final name in ['Retried', 'Skipped', 'Not run'])
              TestInfoProto(name: name),
          ],
        ),
      ),
      _complete('Retried', 'failure'),
      _complete('Retried', 'success'),
      _complete('Skipped', 'skipped'),
      _complete('(tearDownAll)', 'success'),
    ]);
    expect(messages.map((e) => e.pickle?.name).nonNulls, [
      'Retried',
      'Skipped',
    ]);
    expect(
      messages.map((e) => e.testStepFinished?.testStepResult.status).nonNulls,
      [cm.TestStepResultStatus.passed, cm.TestStepResultStatus.skipped],
    );
    expect(messages.last.testRunFinished!.success, isTrue);
  });

  test('exports only the final attempt, including its own screenshots', () {
    final messages = _export([
      _state('Checkout', 'running', 'success'),
      _log(1, 'VISIT', message: '/sign-in'),
      _snapshot(1, 'before', [1]),
      _log(2, 'ASSERT', error: 'Not signed in'),
      _state('Checkout', 'complete', 'failure'),
      ReportItem(
        runnerError: RunnerError(testName: 'Checkout', error: 'Not signed in'),
      ),
      _state('Checkout', 'running', 'success'),
      _log(3, 'VISIT', message: '/checkout'),
      _snapshot(3, 'after', [2]),
      _state('Checkout', 'complete', 'success'),
    ]);
    expect(
      messages.map((e) => e.pickle).nonNulls.single.steps.single.text,
      'VISIT /checkout',
    );
    expect(
      messages.map((e) => e.attachment).nonNulls.single.fileName,
      'after.png',
    );
    expect(
      messages.map((e) => e.testStepFinished?.testStepResult.status).nonNulls,
      [cm.TestStepResultStatus.passed],
    );
    expect(messages.last.testRunFinished!.success, isTrue);
  });

  test('does not carry a failed attempt into an unfinished retry', () {
    final messages = _export([
      _state('Checkout', 'running', 'success'),
      _log(1, 'ASSERT', error: 'Not signed in'),
      _complete('Checkout', 'failure'),
      _state('Checkout', 'running', 'success'),
    ]);
    expect(
      messages.map((e) => e.testStepFinished?.testStepResult.status).nonNulls,
      [cm.TestStepResultStatus.unknown],
    );
  });

  test('uses the latest start marker in older widget reports', () {
    final messages = _export([
      _log(1, 'START', type: LogSubEntryType.TEST_START),
      _log(2, 'ASSERT', error: 'Not signed in'),
      _log(3, 'START', type: LogSubEntryType.TEST_START),
      _log(4, 'VISIT', message: '/checkout'),
      _log(3, 'START', type: LogSubEntryType.TEST_START),
    ]);
    expect(
      messages.map((e) => e.pickle).nonNulls.single.steps.single.text,
      'VISIT /checkout',
    );
    expect(
      messages.map((e) => e.testStepFinished?.testStepResult.status).nonNulls,
      [cm.TestStepResultStatus.unknown],
    );
  });

  test('preserves runner errors and does not infer success from logs', () {
    final messages = _export([
      _log(1, 'VISIT', message: '/checkout'),
      ReportItem(
        runnerError: RunnerError(
          testName: 'Login',
          error: 'Sign-in failed',
          stackTrace: 'login_test.dart:42',
        ),
      ),
    ]);
    final results = messages
        .map((e) => e.testStepFinished?.testStepResult)
        .nonNulls;
    expect(results.first.status, cm.TestStepResultStatus.unknown);
    expect(results.last.status, cm.TestStepResultStatus.failed);
    expect(results.last.message, 'Sign-in failed\nlogin_test.dart:42');
    expect(messages.last.testRunFinished!.success, isFalse);
  });
}

List<cm.Envelope> _export(List<ReportItem> items) => exportCucumberReport(
  ReportCollection(items: items),
  reportName: 'report.bin',
).toList();

ReportItem _log(
  int id,
  String title, {
  String? message,
  String? error,
  LogSubEntryType? type,
}) => ReportItem(
  logEntry: LogEntry(
    id: Int64(id),
    testName: 'Checkout',
    subEntries: [
      LogSubEntry(title: title, message: message, error: error, type: type),
    ],
  ),
);

ReportItem _snapshot(int id, String name, List<int> image) => ReportItem(
  snapshot: Snapshot(logEntryId: Int64(id), name: name, image: image),
);

ReportItem _complete(String name, String result) =>
    _state(name, 'complete', result);

ReportItem _state(String name, String status, String result) => ReportItem(
  runnerStateChange: RunnerStateChange(
    testName: name,
    state: TestEntryState(status: status, result: result),
  ),
);

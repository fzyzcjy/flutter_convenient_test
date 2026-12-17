import 'dart:convert';

import 'package:convenient_test_common_dart/convenient_test_common_dart.dart';
import 'package:convenient_test_manager_dart/services/cucumber_report_exporter.dart';
import 'package:cucumber_messages/cucumber_messages.dart' as cm;
import 'package:fixnum/fixnum.dart';
import 'package:test/test.dart';

void main() {
  test('joins both snapshots and log updates to the visit step', () {
    final items = [
      ReportItem(snapshot: _snapshot(10, 'before', [1, 2])),
      _log(10, 'Checkout', LogSubEntry(title: 'VISIT', message: '/checkout')),
      _log(20, 'Other test', LogSubEntry(title: 'VISIT', message: '/checkout')),
      ReportItem(snapshot: _snapshot(20, 'after', [3])),
      _log(10, 'Checkout', LogSubEntry(title: 'Redirected to sign-in')),
      ReportItem(snapshot: _snapshot(10, 'after', [4, 5])),
      ReportItem(snapshot: _snapshot(30, 'orphan', [6])),
      ReportItem(
        runnerError: RunnerError(
          testName: 'Checkout',
          error: 'Expected order summary',
          stackTrace: 'checkout_test.dart:42',
        ),
      ),
      _complete('Checkout', 'failure'),
      _complete('Other test', 'success'),
    ];
    // Saved files concatenate separate ReportCollection protobuf messages.
    final report = ReportCollection.fromBuffer([
      for (final item in items)
        ...ReportCollection(items: [item]).writeToBuffer(),
    ]);
    final messages = exportCucumberReport(
      report,
      reportName: 'checkout.bin',
    ).map(cm.envelopeToJsonString).map(cm.parseEnvelopeJson).toList();

    final pickles = messages.map((message) => message.pickle).nonNulls;
    final checkout = pickles.first;
    expect(checkout.name, 'Checkout');
    expect(checkout.steps.map((step) => step.text), [
      'VISIT /checkout',
      'Test result',
    ]);
    final testCase = messages.map((message) => message.testCase).nonNulls.first;
    final visit = testCase.testSteps.first;
    expect(visit.pickleStepId, checkout.steps.first.id);

    final attachments = messages.map((message) => message.attachment).nonNulls;
    final visitAttachments = attachments.where(
      (attachment) => attachment.testStepId == visit.id,
    );
    final images = visitAttachments.where(
      (attachment) => attachment.mediaType == 'image/png',
    );
    expect(images.map((attachment) => attachment.fileName), [
      'before.png',
      'after.png',
    ]);
    expect(images.map((attachment) => base64Decode(attachment.body)), [
      [1, 2],
      [4, 5],
    ]);
    expect(
      images.map((attachment) => attachment.contentEncoding),
      everyElement(cm.AttachmentContentEncoding.base64),
    );
    final started = messages
        .map((message) => message.testCaseStarted)
        .nonNulls
        .first;
    expect(
      visitAttachments.map((attachment) => attachment.testCaseStartedId),
      everyElement(started.id),
    );
    expect(visitAttachments.last.body, 'Redirected to sign-in');
    expect(
      attachments.where((attachment) => attachment.fileName == 'orphan.png'),
      isEmpty,
    );

    final results = messages
        .map((message) => message.testStepFinished)
        .nonNulls;
    final failure = results.singleWhere(
      (result) => result.testStepId == testCase.testSteps.last.id,
    );
    expect(failure.testStepResult.status, cm.TestStepResultStatus.failed);
    expect(
      failure.testStepResult.message,
      'Expected order summary\ncheckout_test.dart:42',
    );
    expect(messages.last.testRunFinished!.success, isFalse);
  });

  test('keeps final runner outcomes and handles older widget logs', () {
    final report = ReportCollection(
      items: [
        ReportItem(
          suiteInfoProto: SuiteInfoProto(
            tests: [TestInfoProto(name: 'Not run')],
          ),
        ),
        _complete('Retried', 'failure'),
        _complete('Retried', 'success'),
        _complete('Skipped', 'skipped'),
        _log(
          1,
          'Widget failure',
          LogSubEntry(
            title: 'ASSERT',
            type: LogSubEntryType.ASSERT_FAIL,
            error: 'Widget not found',
          ),
        ),
        _log(2, 'Unknown', LogSubEntry(title: 'LOG')),
      ],
    );
    final messages = exportCucumberReport(
      report,
      reportName: 'report.bin',
    ).toList();
    final steps = {
      for (final message in messages)
        if (message.testStepFinished case final step?)
          step.testStepId: step.testStepResult.status,
    };
    final cases = messages.map((message) => message.testCase).nonNulls;
    final names = messages.map((message) => message.pickle).nonNulls;
    expect(names.map((pickle) => pickle.name), [
      'Retried',
      'Skipped',
      'Widget failure',
      'Unknown',
    ]);
    expect(cases.map((testCase) => steps[testCase.testSteps.last.id]), [
      cm.TestStepResultStatus.passed,
      cm.TestStepResultStatus.skipped,
      cm.TestStepResultStatus.failed,
      cm.TestStepResultStatus.unknown,
    ]);
  });
}

ReportItem _log(int id, String testName, LogSubEntry entry) => ReportItem(
  logEntry: LogEntry(id: Int64(id), testName: testName, subEntries: [entry]),
);

Snapshot _snapshot(int id, String name, List<int> image) =>
    Snapshot(logEntryId: Int64(id), name: name, image: image);

ReportItem _complete(String testName, String result) => ReportItem(
  runnerStateChange: RunnerStateChange(
    testName: testName,
    state: TestEntryState(status: 'complete', result: result),
  ),
);

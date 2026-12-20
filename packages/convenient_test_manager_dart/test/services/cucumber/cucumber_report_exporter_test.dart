import 'dart:convert';
import 'dart:io';

import 'package:convenient_test_common_dart/convenient_test_common_dart.dart';
import 'package:convenient_test_manager_dart/misc/saved_report.dart';
import 'package:convenient_test_manager_dart/services/cucumber/cucumber_report_exporter.dart';
import 'package:cucumber_messages/cucumber_messages.dart' as cm;
import 'package:fixnum/fixnum.dart';
import 'package:test/test.dart';

import '../../../bin/convenient_test_manager_dart.dart' as cli;

void main() {
  test('exports the final attempts from the saved manager fixture', () async {
    final file = File('../convenient_test_manager/test/report.bin');
    final report = decodeSavedReport(await file.readAsBytes());
    final messages = exportCucumberReport(
      report,
      reportName: 'report.bin',
    ).toList();
    final scenarios = messages.map((e) => e.pickle).nonNulls;
    expect(scenarios, hasLength(14));
    // 21 of the fixture's 117 screenshots belong to earlier attempts.
    final images = messages
        .map((e) => e.attachment)
        .nonNulls
        .where((a) => a.mediaType == 'image/png');
    expect(images, hasLength(96));
    final failures = messages
        .map((e) => e.testStepFinished)
        .nonNulls
        .where(
          (step) =>
              step.testStepResult.status == cm.TestStepResultStatus.failed,
        );
    // Four golden assertions are also reported as wrapped Flutter exceptions.
    expect(failures, hasLength(5));
    final golden = failures.firstWhere(
      (step) => step.testStepResult.message!.contains('sample_golden.png'),
    );
    expect(
      messages
          .map((e) => e.attachment)
          .nonNulls
          .where(
            (a) =>
                a.testStepId == golden.testStepId &&
                a.mediaType == 'text/plain',
          )
          .single
          .body,
      contains('The following TestFailure was thrown'),
    );
    expect(
      scenarios.expand((s) => s.steps).map((s) => s.text),
      isNot(contains('Test result')),
    );
    expect(messages.last.testRunFinished!.success, isFalse);
  });

  test(
    'refuses to overwrite the input or replace an export on failure',
    () async {
      final (input, output) = await _reportFiles();
      final bytes = ReportCollection(items: [_log(1, 'VISIT')]).writeToBuffer();
      await input.writeAsBytes(bytes);
      await expectLater(
        exportCucumberReportFile(input, input),
        throwsFormatException,
      );
      expect(await input.readAsBytes(), bytes);

      await output.writeAsString('previous export');
      await input.writeAsBytes([]);
      await expectLater(
        exportCucumberReportFile(input, output),
        throwsFormatException,
      );
      expect(await output.readAsString(), 'previous export');
    },
  );

  test('CLI rejects a truncated Protobuf report', () async {
    final (input, output) = await _reportFiles();
    await input.writeAsBytes([0x0a, 0x05, 0x01]);
    final result = await Process.run('dart', [
      'bin/convenient_test_manager_dart.dart',
      'export-cucumber',
      input.path,
      output.path,
    ]);
    expect(result.exitCode, 1);
    expect(result.stderr, contains('Invalid Convenient Test Protobuf report'));
  });

  test('exports the latest screenshot per name on each visit step', () async {
    final (input, output) = await _reportFiles();
    final items = [
      _log(1, 'VISIT'),
      _snapshot(1, 'before', [0]),
      _log(2, 'VISIT', message: '/other'),
      _snapshot(2, 'after', [3]),
      _log(1, 'VISIT', message: '/checkout'),
      _snapshot(1, 'after', [4, 5]),
      _snapshot(1, 'before', [1, 2]),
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

  test('groups a reflowed legacy assertion without relying on Flutter wording', () {
    final messages = _export([
      _log(
        1,
        'ASSERT',
        type: LogSubEntryType.ASSERT_FAIL,
        error:
            'nullExpected: one widget\n\nFound none\nExtra info for matched elements: ...',
      ),
      _log(
        2,
        'ERROR',
        error:
            'TestFailure:\r\nExpected: one\r\nwidget\r\n\r\nFound none\r\n\r\nStack trace:\r\n#0 fail',
      ),
    ]);
    expect(messages.map((e) => e.testStepFinished).nonNulls, hasLength(1));
    expect(
      messages.map((e) => e.attachment?.body).nonNulls.single,
      contains('Stack trace'),
    );
  });

  test('keeps a different Flutter failure after an assertion', () {
    final messages = _export([
      _log(
        1,
        'ASSERT',
        type: LogSubEntryType.ASSERT_FAIL,
        error: 'Expected: 1',
      ),
      _log(
        2,
        'ERROR',
        error:
            'The following TestFailure was thrown running a test:\nExpected: 10',
      ),
    ]);
    expect(messages.map((e) => e.testStepFinished).nonNulls, hasLength(2));
  });

  test('attaches console output without repeating a logged failure', () {
    final messages = _export([
      _log(1, 'ASSERT', error: 'Order not found'),
      ReportItem(
        runnerError: RunnerError(
          testName: 'Checkout',
          error: 'Order not found',
        ),
      ),
      ReportItem(
        runnerMessage: RunnerMessage(testName: 'Checkout', message: 'order 42'),
      ),
      _complete('Checkout', 'failure'),
    ]);
    final step = messages.map((e) => e.testStepFinished).nonNulls.single;
    expect(step.testStepResult.status, cm.TestStepResultStatus.failed);
    expect(step.testStepResult.message, 'Order not found');
    final output = messages.map((e) => e.attachment).nonNulls.single;
    expect(output.testStepId, step.testStepId);
    expect(output.body, 'order 42');
  });

  test('a completed runner result takes precedence over log errors', () {
    final messages = _export([
      _log(1, 'ASSERT', error: 'Handled error'),
      _complete('Checkout', 'success'),
    ]);
    expect(messages.last.testRunFinished!.success, isTrue);
    expect(
      messages.map((e) => e.attachment?.body).nonNulls.single,
      'Handled error',
    );
  });

  test(
    'omits unexecuted tests and successful hooks but keeps failed hooks',
    () {
      final messages = _export([
        ReportItem(
          suiteInfoProto: SuiteInfoProto(
            tests: [
              for (final name in ['Retried', 'Skipped', 'Not run'])
                TestInfoProto(name: name),
            ],
          ),
        ),
        _complete('Retried', 'success'),
        _complete('Skipped', 'skipped'),
        _complete('(setUpAll)', 'error'),
        _complete('(tearDownAll)', 'success'),
      ]);
      expect(messages.map((e) => e.pickle?.name).nonNulls, [
        'Retried',
        'Skipped',
        '(setUpAll)',
      ]);
      expect(
        messages.map((e) => e.testStepFinished?.testStepResult.status).nonNulls,
        [
          cm.TestStepResultStatus.passed,
          cm.TestStepResultStatus.skipped,
          cm.TestStepResultStatus.failed,
        ],
      );
      expect(messages.last.testRunFinished!.success, isFalse);
    },
  );

  test('a later isolated run cannot erase a failed teardown', () {
    const hook = '(tearDownAll)';
    final messages = _export([
      ReportItem(
        suiteInfoProto: SuiteInfoProto(
          tests: [
            TestInfoProto(name: 'A'),
            TestInfoProto(name: 'B'),
          ],
        ),
      ),
      _complete('A', 'success'),
      _state(hook, 'running', 'success'),
      _complete(hook, 'error'),
      ReportItem(
        runnerError: RunnerError(testName: hook, error: 'cleanup failed'),
      ),
      ReportItem(tearDownAll: TearDownAll()),
      ReportItem(setUpAll: SetUpAll()),
      _complete('B', 'success'),
      _state(hook, 'running', 'success'),
      _complete(hook, 'success'),
    ]);
    expect(messages.map((e) => e.pickle?.name).nonNulls, ['A', hook, 'B']);
    expect(
      messages.map((e) => e.testStepFinished?.testStepResult.message).nonNulls,
      ['cleanup failed'],
    );
    expect(messages.last.testRunFinished!.success, isFalse);
  });

  test('a retry after a dynamic skip starts with clean logs', () {
    final messages = _export([
      _state('Checkout', 'running', 'success'),
      _log(1, 'FIRST'),
      _snapshot(1, 'before', [1]),
      _state('Checkout', 'pending', 'skipped'),
      _state('Checkout', 'running', 'success'),
      _log(2, 'SECOND'),
      _complete('Checkout', 'success'),
    ]);
    final scenario = messages.map((e) => e.pickle).nonNulls.single;
    expect(scenario.steps.map((step) => step.text), ['SECOND']);
    expect(messages.map((e) => e.attachment).nonNulls, isEmpty);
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

  test('unrecognized runner states do not turn into successes', () {
    final messages = _export([
      _state('Checkout', 'unrecognized', 'success'),
      _complete('Login', 'unrecognized'),
    ]);
    expect(
      messages.map((e) => e.testStepFinished?.testStepResult.status).nonNulls,
      [cm.TestStepResultStatus.unknown, cm.TestStepResultStatus.unknown],
    );
    expect(messages.last.testRunFinished!.success, isFalse);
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

Future<(File, File)> _reportFiles() async {
  final dir = await Directory.systemTemp.createTemp('cucumber_test');
  addTearDown(() => dir.delete(recursive: true));
  return (File('${dir.path}/report.bin'), File('${dir.path}/messages.ndjson'));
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

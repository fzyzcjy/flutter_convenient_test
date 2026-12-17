import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:convenient_test_common_dart/convenient_test_common_dart.dart';
import 'package:convenient_test_manager_dart/services/misc_dart_service.dart';
import 'package:cucumber_messages/cucumber_messages.dart' as cm;

/// Writes a saved Protobuf report to [output] as UTF-8 Cucumber NDJSON.
Future<void> exportCucumberReportFile(File input, File output) async {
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
  // Only replace an existing export once the entire report was written.
  await output.parent.create(recursive: true);
  final temp = await output.parent.createTemp('.cucumber-export-');
  try {
    final staged = File('${temp.path}/messages.ndjson');
    final lines = cm.encodeNdjsonEnvelopes(Stream.fromIterable(messages));
    await lines.transform(utf8.encoder).pipe(staged.openWrite());
    await staged.rename(output.path);
  } finally {
    await temp.delete(recursive: true);
  }
}

/// Converts a saved [report] to Cucumber Messages, one scenario per test.
///
/// Convenient Test has no Gherkin source, so the feature and line numbers are
/// generated from the recorded actions in order of first appearance.
Iterable<cm.Envelope> exportCucumberReport(
  ReportCollection report, {
  required String reportName,
}) sync* {
  final tests = _collectTests(report);
  if (tests.isEmpty) {
    throw const FormatException('No recorded tests in the saved report.');
  }

  final uri = '${Uri.encodeComponent(reportName)}.feature';
  final start = tests.map((test) => test.start).nonNulls.minOrNull ?? 0;
  final end = tests.map((test) => test.end).nonNulls.maxOrNull ?? start;
  var line = 1;
  final scenarios = [
    for (final (index, test) in tests.indexed)
      cm.Scenario(
        id: 'scenario-$index',
        location: cm.Location(line: ++line),
        keyword: 'Scenario',
        name: test.name,
        description: '',
        tags: const [],
        examples: const [],
        steps: [
          for (final (stepIndex, step) in test.steps.indexed)
            cm.Step(
              id: 'step-$index-$stepIndex',
              location: cm.Location(line: ++line),
              keyword: '* ',
              text: step.text,
            ),
        ],
      ),
  ];
  yield cm.Envelope(testRunStarted: cm.TestRunStarted(timestamp: _time(start)));
  yield cm.Envelope(
    gherkinDocument: cm.GherkinDocument(
      uri: uri,
      comments: const [],
      feature: cm.Feature(
        location: const cm.Location(line: 1),
        language: 'en',
        keyword: 'Feature',
        name: reportName,
        description: '',
        tags: const [],
        children: [
          for (final scenario in scenarios) cm.FeatureChild(scenario: scenario),
        ],
      ),
    ),
  );
  for (final (index, test) in tests.indexed) {
    yield* _testMessages(test, scenarios[index], uri, start);
  }
  yield cm.Envelope(
    testRunFinished: cm.TestRunFinished(
      success: tests.every((test) => test.passedOrSkipped),
      timestamp: _time(end),
    ),
  );
}

List<_RecordedTest> _collectTests(ReportCollection report) {
  final tests = <String, _RecordedTest>{};
  final testNames = <String>{};
  final snapshots = <int, List<Snapshot>>{};
  _RecordedTest testFor(String name) =>
      tests.putIfAbsent(name, () => _RecordedTest(name));

  for (final item in report.items) {
    switch (item.whichSubType()) {
      case ReportItem_SubType.suiteInfoProto:
        testNames.addAll(item.suiteInfoProto.tests.map((test) => test.name));
      case ReportItem_SubType.logEntry:
        final log = item.logEntry;
        var test = testFor(log.testName);
        // Older widget reports have no runner states. A new start log is
        // their only record of a retry.
        if (test.state == null && test.startsAnotherAttempt(log)) {
          test = tests[log.testName] = _RecordedTest(log.testName);
        }
        test.addLog(log);
      case ReportItem_SubType.snapshot:
        final image = item.snapshot;
        snapshots.putIfAbsent(image.logEntryId.toInt(), () => []).add(image);
      case ReportItem_SubType.runnerStateChange:
        final change = item.runnerStateChange;
        var test = testFor(change.testName);
        if (test.state?.status == 'complete' &&
            change.state.status == 'running') {
          test = tests[change.testName] = _RecordedTest(change.testName);
        }
        test.state = change.state;
      case ReportItem_SubType.runnerError:
        final error = item.runnerError;
        final test = testFor(error.testName);
        test.result.errors.add('${error.error}\n${error.stackTrace}'.trim());
      case ReportItem_SubType.runnerMessage:
        final message = item.runnerMessage;
        testFor(message.testName).result.messages.add(message.message);
      default:
        break;
    }
  }

  for (final test in tests.values) {
    test.buildSteps(snapshots);
  }
  // Ignore successful runner hooks, but surface setup and teardown failures.
  if (testNames.isNotEmpty) {
    tests.removeWhere(
      (name, test) => !testNames.contains(name) && test.passedOrSkipped,
    );
  }
  return tests.values.toList();
}

class _RecordedTest {
  _RecordedTest(this.name);

  final String name;
  final logs = <int, _Step>{};
  final result = _Step();
  final steps = <_Step>[];
  TestEntryState? state;
  int? start;
  int? end;
  bool _hasStart = false;

  bool startsAnotherAttempt(LogEntry log) =>
      _hasStart &&
      !logs.containsKey(log.id.toInt()) &&
      log.subEntries.any((entry) => entry.type == LogSubEntryType.TEST_START);

  void addLog(LogEntry log) {
    if (log.subEntries.isEmpty) return;
    final step = logs.putIfAbsent(log.id.toInt(), _Step.new);
    for (final entry in log.subEntries) {
      // Log updates reuse the ID. The manager displays the latest sub-entry.
      step.entry = entry;
      if (entry.type == LogSubEntryType.TEST_START) _hasStart = true;
      if (entry.type == LogSubEntryType.ASSERT_FAIL || entry.error.isNotEmpty) {
        step.errors.add('${entry.error}\n${entry.stackTrace}'.trim());
      }
      final time = entry.time.toInt();
      if (time <= 0) continue;
      step.time ??= time;
      start = min(start ?? time, time);
      end = max(end ?? time, time);
    }
  }

  // Older widget reports can have just log entries, with no runner state.
  cm.TestStepResultStatus _testStatus() {
    switch ((state?.status, state?.result)) {
      case ('complete', 'success'):
        return cm.TestStepResultStatus.passed;
      case ('complete', 'skipped'):
        return cm.TestStepResultStatus.skipped;
      case (_, 'failure' || 'error'):
        return cm.TestStepResultStatus.failed;
    }
    if (result.errors.isNotEmpty ||
        logs.values.any((step) => step.errors.isNotEmpty)) {
      return cm.TestStepResultStatus.failed;
    }
    return cm.TestStepResultStatus.unknown;
  }

  bool get passedOrSkipped =>
      result.status == cm.TestStepResultStatus.passed ||
      result.status == cm.TestStepResultStatus.skipped;

  void buildSteps(Map<int, List<Snapshot>> snapshots) {
    result.status = _testStatus();
    result.time = end;
    for (final log in logs.entries) {
      final step = log.value;
      step.images = snapshots[log.key] ?? const [];
      final type = step.entry?.type;
      if (step.images.isEmpty &&
          step.errors.isEmpty &&
          (type == LogSubEntryType.TEST_START ||
              type == LogSubEntryType.TEST_END)) {
        continue;
      }
      // The runner also logs its errors, so don't show them twice.
      result.errors.removeAll(step.errors);
      step.status =
          result.status == cm.TestStepResultStatus.failed && step.errors.isEmpty
          ? cm.TestStepResultStatus.passed
          : result.status;
      steps.add(step);
    }

    // A test can fail outside a logged action, or have no actions at all.
    if (!steps.any((step) => step.status == result.status) ||
        result.errors.isNotEmpty ||
        result.messages.isNotEmpty) {
      steps.add(result);
    }
  }
}

class _Step {
  LogSubEntry? entry;
  int? time;
  List<Snapshot> images = const [];
  final errors = <String>{};
  final messages = <String>[];
  cm.TestStepResultStatus status = cm.TestStepResultStatus.unknown;

  String get text {
    final log = entry;
    if (log == null) return 'Test result';
    final text = '${log.title} ${log.message}'.trim();
    return text.isEmpty ? 'Log entry' : text;
  }

  String? get error =>
      status == cm.TestStepResultStatus.failed && errors.isNotEmpty
      ? errors.join('\n')
      : null;

  String get details => [
    ...messages,
    if (status != cm.TestStepResultStatus.failed) ...errors,
  ].join('\n');
}

Iterable<cm.Envelope> _testMessages(
  _RecordedTest test,
  cm.Scenario scenario,
  String uri,
  int runStart,
) sync* {
  // Cucumber links the scenario to its executable form (pickle), then to
  // the test case. Attachments reference the execution and test step IDs.
  final pickle = cm.Pickle(
    id: 'pickle-${scenario.id}',
    uri: uri,
    location: scenario.location,
    name: scenario.name,
    language: 'en',
    tags: const [],
    astNodeIds: [scenario.id],
    steps: [
      for (final step in scenario.steps)
        cm.PickleStep(
          id: 'pickle-${step.id}',
          astNodeIds: [step.id],
          text: step.text,
        ),
    ],
  );
  final testCase = cm.TestCase(
    id: 'case-${scenario.id}',
    pickleId: pickle.id,
    testSteps: [
      for (final step in pickle.steps)
        cm.TestStep(id: 'test-${step.id}', pickleStepId: step.id),
    ],
  );
  final startedId = 'started-${scenario.id}';
  var time = test.start ?? runStart;
  yield cm.Envelope(pickle: pickle);
  yield cm.Envelope(testCase: testCase);
  yield cm.Envelope(
    testCaseStarted: cm.TestCaseStarted(
      attempt: 0,
      id: startedId,
      testCaseId: testCase.id,
      timestamp: _time(time),
    ),
  );
  for (final (index, step) in test.steps.indexed) {
    final stepId = testCase.testSteps[index].id;
    time = max(time, step.time ?? time);
    final timestamp = _time(time);
    yield cm.Envelope(
      testStepStarted: cm.TestStepStarted(
        testCaseStartedId: startedId,
        testStepId: stepId,
        timestamp: timestamp,
      ),
    );
    for (final image in step.images) {
      yield cm.Envelope(
        attachment: cm.Attachment(
          body: base64Encode(image.image),
          contentEncoding: cm.AttachmentContentEncoding.base64,
          mediaType: 'image/png',
          fileName: '${image.name}.png',
          testCaseStartedId: startedId,
          testStepId: stepId,
        ),
      );
    }
    final details = step.details;
    if (details.isNotEmpty) {
      yield cm.Envelope(
        attachment: cm.Attachment(
          body: details,
          contentEncoding: cm.AttachmentContentEncoding.identity,
          mediaType: 'text/plain',
          testCaseStartedId: startedId,
          testStepId: stepId,
        ),
      );
    }
    yield cm.Envelope(
      testStepFinished: cm.TestStepFinished(
        testCaseStartedId: startedId,
        testStepId: stepId,
        timestamp: timestamp,
        testStepResult: cm.TestStepResult(
          // The log records a timestamp, not an action duration.
          duration: const cm.Duration(seconds: 0, nanos: 0),
          status: step.status,
          message: step.error,
        ),
      ),
    );
  }
  yield cm.Envelope(
    testCaseFinished: cm.TestCaseFinished(
      testCaseStartedId: startedId,
      timestamp: _time(test.end ?? time),
      willBeRetried: false,
    ),
  );
}

cm.Timestamp _time(int micros) => cm.Timestamp(
  seconds: micros ~/ Duration.microsecondsPerSecond,
  nanos: (micros % Duration.microsecondsPerSecond) * 1000,
);

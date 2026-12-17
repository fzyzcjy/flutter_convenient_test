import 'dart:convert';

import 'package:convenient_test_common_dart/convenient_test_common_dart.dart';
import 'package:cucumber_messages/cucumber_messages.dart' as cm;

/// Projects one saved Convenient Test run onto a synthetic Cucumber feature.
/// Tests are scenarios and log entries are steps. The original run has no
/// Gherkin source, so locations are synthetic and IDs are local to this export.
Iterable<cm.Envelope> exportCucumberReport(
  ReportCollection report, {
  required String reportName,
}) sync* {
  final tests = <String, _RecordedTest>{};
  final snapshots = <int, List<Snapshot>>{};
  var firstTime = 0;
  var lastTime = 0;

  _RecordedTest test(String name) =>
      tests.putIfAbsent(name, () => _RecordedTest(name));

  for (final item in report.items) {
    switch (item.whichSubType()) {
      case ReportItem_SubType.logEntry:
        final log = item.logEntry;
        final entries = test(
          log.testName,
        ).logs.putIfAbsent(log.id.toInt(), () => []);
        entries.addAll(log.subEntries);
        for (final entry in log.subEntries) {
          final time = entry.time.toInt();
          if (time <= 0) continue;
          if (firstTime == 0 || time < firstTime) firstTime = time;
          if (time > lastTime) lastTime = time;
        }
      case ReportItem_SubType.snapshot:
        final snapshot = item.snapshot;
        snapshots
            .putIfAbsent(snapshot.logEntryId.toInt(), () => [])
            .add(snapshot);
      case ReportItem_SubType.runnerStateChange:
        final change = item.runnerStateChange;
        test(change.testName).state = change.state;
      case ReportItem_SubType.runnerError:
        final error = item.runnerError;
        test(
          error.testName,
        ).errors.add(_join([error.error, error.stackTrace], '\n'));
      case ReportItem_SubType.runnerMessage:
        final message = item.runnerMessage;
        test(message.testName).messages.add(message.message);
      default:
        // Suite metadata can include tests that were never run.
        break;
    }
  }

  var nextId = 0;
  String id() => '${++nextId}';
  var line = 1;
  final uri = '${Uri.encodeComponent(reportName)}.feature';
  final runId = id();
  final scenarios = <cm.FeatureChild>[];
  final executions = <Iterable<cm.Envelope>>[];
  var success = tests.isNotEmpty;
  for (final test in tests.values) {
    final status = test.status;
    success &=
        status == cm.TestStepResultStatus.passed ||
        status == cm.TestStepResultStatus.skipped;
    final steps = <_RecordedStep>[];
    for (final log in test.logs.entries) {
      final entries = log.value;
      final images = snapshots[log.key] ?? const [];
      if (entries.isEmpty) continue;
      final first = entries.first;
      if (images.isEmpty &&
          (first.type == LogSubEntryType.TEST_START ||
              first.type == LogSubEntryType.TEST_END)) {
        continue;
      }
      final title = _join([first.title, first.message], ' ');
      final error = _join([
        for (final entry in entries)
          _join([entry.error, entry.stackTrace], '\n'),
      ], '\n');
      final stepStatus = switch (status) {
        cm.TestStepResultStatus.failed when !entries.any(_isFailure) =>
          cm.TestStepResultStatus.passed,
        _ => status,
      };
      final failed = stepStatus == cm.TestStepResultStatus.failed;
      final details = {
        for (final entry in entries.skip(1))
          _join([entry.title, entry.message], ' '),
        if (!failed) error,
      }..remove(title);
      steps.add(
        _RecordedStep(
          text: title.isEmpty ? 'Log entry' : title,
          details: _join(details, '\n'),
          images: images,
          time: first.time > 0 ? first.time.toInt() : null,
          status: stepStatus,
          error: failed ? error : '',
        ),
      );
    }

    final errors = _join(test.errors, '\n');
    steps.add(
      _RecordedStep(
        text: 'Test result',
        status: status,
        error: status == cm.TestStepResultStatus.failed ? errors : '',
        details: _join([
          ...test.messages,
          if (status != cm.TestStepResultStatus.failed) errors,
        ], '\n'),
      ),
    );

    final astSteps = <cm.Step>[];
    final pickleSteps = <cm.PickleStep>[];
    final testSteps = <cm.TestStep>[];
    final scenarioId = id();
    final scenarioLocation = cm.Location(line: ++line);
    for (final step in steps) {
      final astId = id();
      final pickleStepId = id();
      astSteps.add(
        cm.Step(
          location: cm.Location(line: ++line),
          keyword: '* ',
          keywordType: cm.StepKeywordType.unknown,
          text: step.text,
          docString: null,
          dataTable: null,
          id: astId,
        ),
      );
      pickleSteps.add(
        cm.PickleStep(astNodeIds: [astId], id: pickleStepId, text: step.text),
      );
      testSteps.add(cm.TestStep(id: id(), pickleStepId: pickleStepId));
    }
    scenarios.add(
      cm.FeatureChild(
        scenario: cm.Scenario(
          location: scenarioLocation,
          tags: const [],
          keyword: 'Scenario',
          name: test.name,
          description: '',
          steps: astSteps,
          examples: const [],
          id: scenarioId,
        ),
      ),
    );
    final pickle = cm.Pickle(
      id: id(),
      uri: uri,
      location: scenarioLocation,
      name: test.name,
      language: 'en',
      steps: pickleSteps,
      tags: const [],
      astNodeIds: [scenarioId],
    );
    final testCase = cm.TestCase(
      id: id(),
      pickleId: pickle.id,
      testSteps: testSteps,
      testRunStartedId: runId,
    );
    executions.add(_execution(pickle, testCase, id(), steps, firstTime));
  }

  yield cm.Envelope(
    testRunStarted: cm.TestRunStarted(
      id: runId,
      timestamp: _timestamp(firstTime),
    ),
  );
  yield cm.Envelope(
    gherkinDocument: cm.GherkinDocument(
      uri: uri,
      comments: const [],
      feature: cm.Feature(
        location: const cm.Location(line: 1),
        tags: const [],
        language: 'en',
        keyword: 'Feature',
        name: reportName,
        description: '',
        children: scenarios,
      ),
    ),
  );
  for (final execution in executions) {
    yield* execution;
  }
  yield cm.Envelope(
    testRunFinished: cm.TestRunFinished(
      testRunStartedId: runId,
      success: success,
      timestamp: _timestamp(lastTime),
    ),
  );
}

Iterable<cm.Envelope> _execution(
  cm.Pickle pickle,
  cm.TestCase testCase,
  String startedId,
  List<_RecordedStep> steps,
  int fallbackTime,
) sync* {
  var time = steps.first.time ?? fallbackTime;
  yield cm.Envelope(pickle: pickle);
  yield cm.Envelope(testCase: testCase);
  yield cm.Envelope(
    testCaseStarted: cm.TestCaseStarted(
      attempt: 0,
      id: startedId,
      testCaseId: testCase.id,
      timestamp: _timestamp(time),
    ),
  );
  for (final (index, step) in steps.indexed) {
    final stepId = testCase.testSteps[index].id;
    final recordedTime = step.time;
    if (recordedTime != null && recordedTime > time) time = recordedTime;
    final timestamp = _timestamp(time);
    yield cm.Envelope(
      testStepStarted: cm.TestStepStarted(
        testCaseStartedId: startedId,
        testStepId: stepId,
        timestamp: timestamp,
      ),
    );
    for (final snapshot in step.images) {
      yield cm.Envelope(
        attachment: cm.Attachment(
          body: base64Encode(snapshot.image),
          contentEncoding: cm.AttachmentContentEncoding.base64,
          mediaType: 'image/png',
          fileName: '${snapshot.name}.png',
          testCaseStartedId: startedId,
          testStepId: stepId,
        ),
      );
    }
    if (step.details.isNotEmpty) {
      yield cm.Envelope(
        attachment: cm.Attachment(
          body: step.details,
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
          // Log records mark points in time, not the boundaries of an action.
          duration: const cm.Duration(seconds: 0, nanos: 0),
          status: step.status,
          message: step.error.isEmpty ? null : step.error,
        ),
      ),
    );
  }
  yield cm.Envelope(
    testCaseFinished: cm.TestCaseFinished(
      testCaseStartedId: startedId,
      timestamp: _timestamp(time),
      willBeRetried: false,
    ),
  );
}

cm.Timestamp _timestamp(int micros) => cm.dateTimeToTimestamp(
  DateTime.fromMicrosecondsSinceEpoch(micros, isUtc: true),
);

String _join(Iterable<String> parts, String separator) =>
    parts.where((part) => part.isNotEmpty).join(separator);

bool _isFailure(LogSubEntry entry) =>
    entry.type == LogSubEntryType.ASSERT_FAIL || entry.error.isNotEmpty;

class _RecordedStep {
  const _RecordedStep({
    required this.text,
    this.details = '',
    this.error = '',
    this.images = const [],
    this.time,
    required this.status,
  });

  final String text;
  final String details;
  final String error;
  final List<Snapshot> images;
  final int? time;
  final cm.TestStepResultStatus status;
}

class _RecordedTest {
  _RecordedTest(this.name);

  final String name;
  final logs = <int, List<LogSubEntry>>{};
  final errors = <String>[];
  final messages = <String>[];
  TestEntryState? state;

  cm.TestStepResultStatus get status {
    if (state case TestEntryState(status: 'complete', :final result)) {
      switch (result) {
        case 'success':
          return cm.TestStepResultStatus.passed;
        case 'skipped':
          return cm.TestStepResultStatus.skipped;
        case 'failure':
        case 'error':
          return cm.TestStepResultStatus.failed;
      }
    }
    if (errors.isNotEmpty ||
        logs.values.expand((entries) => entries).any(_isFailure)) {
      return cm.TestStepResultStatus.failed;
    }
    return cm.TestStepResultStatus.unknown;
  }
}

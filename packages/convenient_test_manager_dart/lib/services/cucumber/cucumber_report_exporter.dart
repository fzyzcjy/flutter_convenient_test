import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:convenient_test_common_dart/convenient_test_common_dart.dart';
import 'package:convenient_test_manager_dart/misc/saved_report.dart';
import 'package:convenient_test_manager_dart/misc/test_entry_state.dart';
import 'package:convenient_test_manager_dart/services/cucumber/cucumber_report_mapper.dart';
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
  final tests = collectRecordedTests(report);
  if (tests.isEmpty) {
    throw const FormatException('No recorded tests in the saved report.');
  }

  final uri = '${Uri.encodeComponent(reportName)}.feature';
  final start = tests.map((test) => test.start).nonNulls.minOrNull ?? 0;
  final end = tests.map((test) => test.end).nonNulls.maxOrNull ?? start;
  final scenarios = <_Scenario>[];
  var line = 1;
  for (final (index, test) in tests.indexed) {
    final steps = _stepsFor(test);
    scenarios.add((
      test: test,
      steps: steps,
      scenario: cm.Scenario(
        id: 'scenario-$index',
        location: cm.Location(line: ++line),
        keyword: 'Scenario',
        name: test.name,
        description: '',
        tags: const [],
        examples: const [],
        steps: [
          for (final (stepIndex, step) in steps.indexed)
            cm.Step(
              id: 'step-$index-$stepIndex',
              location: cm.Location(line: ++line),
              keyword: '* ',
              text: step.text,
            ),
        ],
      ),
    ));
  }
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
          for (final item in scenarios)
            cm.FeatureChild(scenario: item.scenario),
        ],
      ),
    ),
  );
  for (final item in scenarios) {
    yield* _testMessages(item, uri, start);
  }
  yield cm.Envelope(
    testRunFinished: cm.TestRunFinished(
      success: tests.every((test) => test.passedOrSkipped),
      timestamp: _time(end),
    ),
  );
}

typedef _Scenario = ({
  RecordedTest test,
  List<_Step> steps,
  cm.Scenario scenario,
});

typedef _Step = ({
  String text,
  int? time,
  Iterable<Snapshot> images,
  Set<String> errors,
  List<String> diagnostics,
  cm.TestStepResultStatus status,
});

// Compare the complete assertion, allowing Flutter to reflow it. Keep
// unfamiliar wrappers as separate failures rather than guessing.
bool _reportsAssertion(String error, String assertion) {
  if (error.isEmpty) return false;
  if (error == assertion) return true;
  final header = RegExp(r'\bTestFailure[^\n]*:\r?\n').firstMatch(error);
  if (header == null) return false;
  String normalize(String text) => text.trim().replaceAll(RegExp(r'\s+'), ' ');
  final body = error.substring(header.end);
  final stack = RegExp(r'\r?\n\r?\n[^\n]*:\r?\n#\d+').firstMatch(body);
  final message = normalize(body.substring(0, stack?.start));
  final original = normalize(assertion.split(RegExp(r'\nExtra [Ii]nfo')).first);
  // Older workers prefixed the assertion with a nullable extraError.
  return message.isNotEmpty &&
      (original == message || original == 'null$message');
}

List<_Step> _stepsFor(RecordedTest test) {
  final status = switch (test.outcome) {
    SimplifiedStateEnum.completeSuccess ||
    SimplifiedStateEnum.completeSuccessButFlaky =>
      cm.TestStepResultStatus.passed,
    SimplifiedStateEnum.completeSkipped => cm.TestStepResultStatus.skipped,
    SimplifiedStateEnum.completeFailureOrError =>
      cm.TestStepResultStatus.failed,
    _ => cm.TestStepResultStatus.unknown,
  };
  final failed = status == cm.TestStepResultStatus.failed;
  final steps = <_Step>[];
  LogSubEntry? previous;
  for (final log in test.logs) {
    final entry = log.entry;
    if (log.images.isEmpty &&
        log.errors.isEmpty &&
        (entry.type == LogSubEntryType.TEST_START ||
            entry.type == LogSubEntryType.TEST_END)) {
      continue;
    }
    if (entry.title == 'ERROR' &&
        log.images.isEmpty &&
        previous?.type == LogSubEntryType.ASSERT_FAIL &&
        _reportsAssertion(entry.error, previous!.error)) {
      steps.last.diagnostics.addAll(log.errors);
      continue;
    }
    previous = entry;
    final text = '${entry.title} ${entry.message}'.trim();
    steps.add((
      text: text.isEmpty ? 'Log entry' : text,
      time: log.time,
      images: log.images,
      errors: log.errors,
      diagnostics: [],
      status: failed && log.errors.isEmpty
          ? cm.TestStepResultStatus.passed
          : status,
    ));
  }
  // Only synthesize a step for an empty test or a failure outside an action.
  final missingFailure =
      failed &&
      (test.errors.isNotEmpty || steps.every((step) => step.errors.isEmpty));
  if (steps.isEmpty || missingFailure) {
    steps.add((
      text: 'Test result',
      time: test.end,
      images: const [],
      errors: failed ? test.errors : const <String>{},
      diagnostics: const [],
      status: status,
    ));
  }
  return steps;
}

Iterable<cm.Envelope> _testMessages(
  _Scenario item,
  String uri,
  int runStart,
) sync* {
  final (:test, :steps, :scenario) = item;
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
  for (final (index, step) in steps.indexed) {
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
    final failed = step.status == cm.TestStepResultStatus.failed;
    // Console output belongs to the test, not a separate action.
    final details = [
      ...step.diagnostics,
      if (!failed) ...step.errors,
      if (index == steps.length - 1) ...[
        ...test.messages,
        if (!failed) ...test.errors,
      ],
    ].join('\n');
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
          message: failed && step.errors.isNotEmpty
              ? step.errors.join('\n')
              : null,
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

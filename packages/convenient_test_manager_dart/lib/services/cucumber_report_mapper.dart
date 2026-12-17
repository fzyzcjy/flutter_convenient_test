import 'dart:math';

import 'package:convenient_test_common_dart/convenient_test_common_dart.dart';
import 'package:convenient_test_manager_dart/misc/test_entry_state.dart';

/// Reconstructs the last recorded attempt of each test in first-seen order.
List<RecordedTest> collectRecordedTests(ReportCollection report) {
  final tests = <String, RecordedTest>{};
  final declared = <String>{};
  final images = <int, Map<String, Snapshot>>{};
  RecordedTest testFor(String name) =>
      tests.putIfAbsent(name, () => RecordedTest._(name));

  for (final item in report.items) {
    switch (item.whichSubType()) {
      case ReportItem_SubType.suiteInfoProto:
        declared.addAll(item.suiteInfoProto.tests.map((test) => test.name));
      case ReportItem_SubType.logEntry:
        final log = item.logEntry;
        var test = testFor(log.testName);
        // Widget reports without runner states only have START markers.
        if (test._startsRetry(log)) {
          test = tests[log.testName] = RecordedTest._(log.testName);
        }
        test._addLog(log);
      case ReportItem_SubType.snapshot:
        final image = item.snapshot;
        (images[image.logEntryId.toInt()] ??= {})[image.name] = image;
      case ReportItem_SubType.runnerStateChange:
        final change = item.runnerStateChange;
        var test = testFor(change.testName);
        final state = change.state.tryToState();
        if (test._state?.isComplete == true && state?.isRunning == true) {
          test = tests[change.testName] = RecordedTest._(change.testName);
        }
        test._state = state;
      case ReportItem_SubType.runnerError:
        final error = item.runnerError;
        final details = '${error.error}\n${error.stackTrace}'.trim();
        testFor(error.testName).errors.add(details);
      case ReportItem_SubType.runnerMessage:
        final message = item.runnerMessage;
        testFor(message.testName).messages.add(message.message);
      default:
        break;
    }
  }

  // Ignore successful runner hooks, but surface setup and teardown failures.
  if (declared.isNotEmpty) {
    tests.removeWhere(
      (name, test) => !declared.contains(name) && test.passedOrSkipped,
    );
  }
  for (final test in tests.values) {
    for (final log in test._logs.entries) {
      log.value.images = images[log.key]?.values ?? const [];
      // The runner also emits a log entry for each exception.
      test.errors.removeAll(log.value.errors);
    }
  }
  return tests.values.toList();
}

class RecordedTest {
  RecordedTest._(this.name);

  final String name;
  final _logs = <int, RecordedLog>{};
  final errors = <String>{};
  final messages = <String>[];
  TestApiState? _state;
  bool _hasStart = false;
  int? start;
  int? end;

  Iterable<RecordedLog> get logs => _logs.values;

  bool _startsRetry(LogEntry log) =>
      _state == null &&
      _hasStart &&
      !_logs.containsKey(log.id.toInt()) &&
      log.subEntries.any((entry) => entry.type == LogSubEntryType.TEST_START);

  void _addLog(LogEntry log) {
    if (log.subEntries.isEmpty) return;
    final action = _logs.putIfAbsent(log.id.toInt(), RecordedLog._);
    for (final entry in log.subEntries) {
      // As in the manager, display the latest update for each log ID.
      action.entry = entry;
      if (entry.type == LogSubEntryType.TEST_START) _hasStart = true;
      if (entry.type == LogSubEntryType.ASSERT_FAIL || entry.error.isNotEmpty) {
        action.errors.add('${entry.error}\n${entry.stackTrace}'.trim());
      }
      final time = entry.time.toInt();
      if (time <= 0) continue;
      action.time ??= time;
      start = min(start ?? time, time);
      end = max(end ?? time, time);
    }
  }

  // A completed runner result is authoritative. Logs alone can show failure,
  // but a clean log does not prove that a test finished successfully.
  SimplifiedStateEnum? get outcome {
    final state = _state;
    if (state != null && state.isComplete) {
      return state.toSimplifiedStateEnum(isFlaky: false);
    }
    if (state?.result.isFailing == true ||
        errors.isNotEmpty ||
        logs.any((log) => log.errors.isNotEmpty)) {
      return SimplifiedStateEnum.completeFailureOrError;
    }
    return null;
  }

  bool get passedOrSkipped => _state?.shouldBeDone ?? false;
}

class RecordedLog {
  RecordedLog._();

  late LogSubEntry entry;
  int? time;
  final errors = <String>{};
  Iterable<Snapshot> images = const [];
}

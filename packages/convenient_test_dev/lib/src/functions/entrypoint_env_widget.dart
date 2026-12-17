import 'dart:async';

import 'package:convenient_test_common_dart/convenient_test_common_dart.dart';
import 'package:convenient_test_dev/src/support/get_it.dart';
import 'package:convenient_test_dev/src/support/reporter_service.dart';
import 'package:convenient_test_dev/src/support/spy_declarer.dart';
import 'package:convenient_test_dev/src/utils/util.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meta/meta.dart';
// ignore: implementation_imports
import 'package:test_api/src/backend/invoker.dart' show Invoker;

@internal
Future<void> convenientTestEntrypointWhenEnvWidget(
  FutureOr<void> Function() testBody,
) async {
  final workerReportSaverService = WorkerReportSaverServiceSaveToLocal.create();
  if (workerReportSaverService != null) {
    myGetIt.registerSingleton<WorkerReportSaverService>(
      workerReportSaverService,
    );
    _recordWidgetTestResults(workerReportSaverService);
  }

  // https://github.com/fzyzcjy/yplusplus/issues/8554#issuecomment-1530977507
  // setUpLogTestStartAndEnd();

  final spyDeclarerResult = SpyDeclarer.withSpy(testBody);
  await spyDeclarerResult.item1;

  await WorkerReportSaverService.I?.reportSuiteInfo(spyDeclarerResult.item2);
}

void _recordWidgetTestResults(WorkerReportSaverService reporter) {
  setUp(() {
    final test = Invoker.current!.liveTest;
    final name = test.test.name;
    void reportError(String error, StackTrace? stack) {
      unawaited(
        reporter.report(
          ReportItem(
            runnerError: RunnerError(
              testName: name,
              error: error,
              stackTrace: stack?.toString(),
            ),
          ),
        ),
      );
    }

    // Flutter's default exception reporter forwards a generic error to the
    // runner. Save the original details and still call the installed reporter.
    final originalReporter = reportTestException;
    var forwardingFlutterError = false;
    reportTestException = (details, description) {
      reportError(details.exceptionAsString(), details.stack);
      forwardingFlutterError = true;
      try {
        originalReporter(details, description);
      } finally {
        forwardingFlutterError = false;
      }
    };
    addTearDown(() => reportTestException = originalReporter);

    void reportState(TestEntryState state) {
      unawaited(
        reporter.report(
          ReportItem(
            runnerStateChange: RunnerStateChange(testName: name, state: state),
          ),
        ),
      );
    }

    // The running event preceded setUp. Record it as the attempt boundary.
    reportState(test.state.toProto());
    test.onStateChange.listen((state) => reportState(state.toProto()));
    test.onError.listen((error) {
      if (forwardingFlutterError) return;
      reportError(error.error.toString(), error.stackTrace);
    });
  });
}

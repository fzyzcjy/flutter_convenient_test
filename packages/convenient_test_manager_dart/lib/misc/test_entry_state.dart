import 'package:collection/collection.dart';
import 'package:convenient_test_common_dart/convenient_test_common_dart.dart';
import 'package:test_api/src/backend/state.dart'; // ignore: implementation_imports

extension ExtTestEntryState on TestEntryState {
  State toState() => State(Status.parse(status), Result.parse(result));

  // Saved reports may contain unfamiliar status or result names.
  State? tryToState() {
    final parsedStatus = Status.values.firstWhereOrNull(
      (s) => s.name == status,
    );
    final parsedResult = Result.values.firstWhereOrNull(
      (r) => r.name == result,
    );
    if (parsedStatus == null || parsedResult == null) return null;
    return State(parsedStatus, parsedResult);
  }

  SimplifiedStateEnum toSimplifiedStateEnum({required bool isFlaky}) =>
      toState().toSimplifiedStateEnum(isFlaky: isFlaky);
}

extension ExtState on State {
  bool get isComplete => status == Status.complete;
  bool get isRunning => status == Status.running;
  bool get canRetry =>
      isComplete || (status == Status.pending && result == Result.skipped);

  SimplifiedStateEnum toSimplifiedStateEnum({required bool isFlaky}) {
    switch (status) {
      case Status.pending:
        return SimplifiedStateEnum.pending;
      case Status.running:
        return SimplifiedStateEnum.running;
      case Status.complete:
        switch (result) {
          case Result.success:
            return isFlaky
                ? SimplifiedStateEnum.completeSuccessButFlaky
                : SimplifiedStateEnum.completeSuccess;
          case Result.skipped:
            return SimplifiedStateEnum.completeSkipped;
          case Result.failure:
          case Result.error:
            return SimplifiedStateEnum.completeFailureOrError;
        }
    }
  }
}

// avoid name conflict
typedef TestApiState = State;

// simplified: It is possible to have combination like `running + failed`, but we all think it as `running`
enum SimplifiedStateEnum {
  pending,
  // can be running+success/skipped/failure/error, but we group into one
  running,
  completeSuccess,
  completeSuccessButFlaky,
  completeSkipped,
  completeFailureOrError,
}

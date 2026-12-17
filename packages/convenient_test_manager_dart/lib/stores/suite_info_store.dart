import 'package:convenient_test_common_dart/convenient_test_common_dart.dart';
import 'package:convenient_test_manager_dart/misc/test_entry_state.dart';
import 'package:convenient_test_manager_dart/stores/log_store.dart';
import 'package:get_it/get_it.dart';
import 'package:mobx/mobx.dart';

export 'package:convenient_test_manager_dart/misc/test_entry_state.dart';

part 'suite_info_store.g.dart';

class SuiteInfoStore = _SuiteInfoStore with _$SuiteInfoStore;

abstract class _SuiteInfoStore with Store {
  @observable
  SuiteInfo? suiteInfo;

  final testEntryStateMap = ObservableDefaultMap<int, TestEntryState>(
    createDefaultValue: (_) =>
        TestEntryState(status: 'pending', result: 'success'),
  );

  SimplifiedStateEnum getSimplifiedState(int testInfoId) =>
      testEntryStateMap[testInfoId].toSimplifiedStateEnum(
        isFlaky: GetIt.I.get<LogStore>().isTestFlaky(testInfoId),
      );

  void clear() {
    suiteInfo = null;
    testEntryStateMap.clear();
  }

  ExhaustiveMap<SimplifiedStateEnum, int> calcStateCountMap(GroupInfo info) {
    final stateCountMap = ExhaustiveMap(SimplifiedStateEnum.values, (_) => 0);
    info.traverse(suiteInfo!, (groupEntryInfo) {
      if (groupEntryInfo is TestInfo) {
        stateCountMap[getSimplifiedState(groupEntryInfo.id)]++;
      }
    });
    return stateCountMap;
  }
}

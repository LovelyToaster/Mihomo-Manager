import '../../domain/models/models.dart';

typedef RuntimeLogCallback = void Function(String line, {required bool error});
typedef RuntimeStateCallback = void Function(RuntimeSnapshot snapshot);

enum RuntimeRestoreStatus { restored, absent, unknown }

class RuntimeRestoreResult {
  const RuntimeRestoreResult(this.status, {this.snapshot});
  final RuntimeRestoreStatus status;
  final RuntimeSnapshot? snapshot;
}

abstract interface class MihomoRuntime {
  RuntimeLogCallback? onLog;
  RuntimeStateCallback? onState;

  RuntimeSnapshot get snapshot;
  bool get isOwnedProcessRunning;

  Future<RuntimeSnapshot> start({
    required Profile profile,
    required String corePath,
    bool requiresElevation,
  });

  Future<RuntimeRestoreResult> restoreManagedProcess(
    ManagedRuntimeState managed,
  );

  Future<void> stop();
}

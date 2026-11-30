import 'dart:convert';
import 'dart:io';

import '../../core/logging/app_logger.dart';
import '../../core/paths/app_paths.dart';
import '../../domain/models/models.dart';
import '../../platform/files/atomic_file.dart';

class StateStore {
  StateStore(this.paths, this.logger);

  final AppPaths paths;
  final AppLogger logger;
  bool migratedOnLastLoad = false;

  Future<AppState> load() async {
    migratedOnLastLoad = false;
    if (!await paths.stateFile.exists()) return const AppState();
    try {
      final raw = await paths.stateFile.readAsString();
      final value = jsonDecode(raw);
      if (value is! Map) throw const FormatException('state.json 不是 JSON 对象');
      final state = AppState.fromJson(Map<String, dynamic>.from(value));
      if (state.schemaVersion < AppState.currentSchemaVersion) {
        migratedOnLastLoad = true;
        return state.copyWith(schemaVersion: AppState.currentSchemaVersion);
      }
      return state;
    } catch (error) {
      logger.error('读取 state.json 失败，将使用空状态', error);
      try {
        final backup = File(
          '${paths.stateFile.path}.corrupt-${DateTime.now().millisecondsSinceEpoch}',
        );
        await paths.stateFile.copy(backup.path);
      } catch (_) {
        // A corrupt-state backup is best effort only.
      }
      return const AppState();
    }
  }

  Future<void> save(AppState state) async {
    await paths.ensureDirectories();
    final temp = File('${paths.stateFile.path}.tmp');
    await temp.writeAsString(state.encode(), flush: true);
    await AtomicFile.replace(temporary: temp, target: paths.stateFile);
  }
}

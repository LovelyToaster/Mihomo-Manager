import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_exception.dart';
import '../core/logging/app_logger.dart';
import '../core/paths/app_paths.dart';
import '../data/config/config_service.dart';
import '../data/mihomo_api/geo_service.dart';
import '../data/release_catalog/core_update_service.dart';
import '../data/settings_transfer/settings_bundle_service.dart';
import '../data/state_store/state_store.dart';
import '../data/webdav/webdav_service.dart';
import '../data/webdav/profile_sync_service.dart';
import '../domain/models/models.dart';
import '../platform/files/atomic_file.dart';
import '../platform/documents/android_document_access.dart';
import '../platform/runtime/mihomo_runtime.dart';
import '../platform/runtime/windows_runtime.dart';
import '../platform/secure/secret_store.dart';

final appControllerProvider = ChangeNotifierProvider<AppController>((ref) {
  throw StateError('AppController 尚未注入');
});

class AppController extends ChangeNotifier {
  AppController({
    required this.paths,
    required this.logger,
    required this.stateStore,
    required this.configService,
    required this.geoService,
    required this.webDav,
    required this.coreService,
    required this.settingsBundleService,
    required this.credentials,
    required this.runtime,
    this.documentAccess,
  }) {
    runtime.onState = _onRuntimeState;
    runtime.onLog = _onRuntimeLog;
  }

  final AppPaths paths;
  final AppLogger logger;
  final StateStore stateStore;
  final ConfigService configService;
  final GeoService geoService;
  final WebDavService webDav;
  final CoreUpdateService coreService;
  final SettingsBundleService settingsBundleService;
  final SecretStore credentials;
  final MihomoRuntime runtime;
  final AndroidDocumentAccess? documentAccess;

  AppState state = const AppState();
  RuntimeSnapshot runtimeSnapshot = const RuntimeSnapshot();
  final Map<String, ConfigSnapshot> snapshots = <String, ConfigSnapshot>{};
  final Map<String, SyncStatus> syncStatuses = <String, SyncStatus>{};
  final List<String> recentLogs = <String>[];
  CoreRelease? latestRelease;
  String? operationMessage;
  String? errorMessage;
  bool initialized = false;
  bool syncingOnStartup = false;
  String? startupSyncMessage;
  final Map<String, String> syncErrors = <String, String>{};
  bool _startupSyncStarted = false;
  bool _disposed = false;
  bool _restoringRuntime = false;
  Timer? _restoreRetry;
  int _restoreRetryIndex = 0;
  bool busy = false;
  bool checkingCore = false;
  bool updatingCore = false;
  bool updatingGeo = false;
  List<RemoteFile> remoteFiles = const <RemoteFile>[];
  String remoteBrowsePath = '';
  Future<void>? _operation;
  String? _operationLabel;
  Future<void> _saveQueue = Future<void>.value();

  List<Profile> get profiles => state.profiles;
  Profile? get activeProfile => _profileById(state.activeProfileId);
  ConfigSnapshot? get activeSnapshot => _snapshotById(state.activeProfileId);
  bool get isRunning =>
      runtimeSnapshot.status == RuntimeStatus.running ||
      runtimeSnapshot.status == RuntimeStatus.starting;

  bool get statusIsBusy =>
      busy ||
      checkingCore ||
      runtimeSnapshot.status == RuntimeStatus.starting ||
      runtimeSnapshot.status == RuntimeStatus.stopping;

  String get statusText {
    if (!initialized) return '正在初始化';
    if (runtimeSnapshot.status == RuntimeStatus.unknown) {
      return 'Mihomo 状态待确认，请重新识别';
    }
    if (syncingOnStartup) return '正在检查云端配置';
    if (runtimeSnapshot.status == RuntimeStatus.starting) return '正在启动 Mihomo';
    if (runtimeSnapshot.status == RuntimeStatus.stopping) return '正在停止 Mihomo';
    if (checkingCore) return '正在检查核心更新';
    if (updatingCore) return '正在下载并安装核心';
    if (updatingGeo) return '正在下载缺失 Geo';
    if (errorMessage != null) {
      final message = runtimeSnapshot.status == RuntimeStatus.failed
          ? runtimeSnapshot.message
          : null;
      return message == null || message.isEmpty
          ? '操作失败'
          : 'Mihomo 启动失败：$message';
    }
    if (busy) return _operationLabel ?? '正在执行操作';
    if (isCoreUpdateAvailable) {
      return '发现核心更新：${latestRelease!.tag}';
    }
    if (runtimeSnapshot.status == RuntimeStatus.running) return 'Mihomo 运行中';
    if (runtimeSnapshot.status == RuntimeStatus.failed) {
      final message = runtimeSnapshot.message;
      return message == null || message.isEmpty
          ? 'Mihomo 启动失败'
          : 'Mihomo 启动失败：$message';
    }
    if (runtimeSnapshot.status == RuntimeStatus.externalProcessDetected) {
      return '检测到外部 Mihomo';
    }
    return operationMessage ?? '就绪';
  }

  Future<void> initialize() async {
    try {
      state = await stateStore.load();
      if (stateStore.migratedOnLastLoad) {
        await _save();
      }
      await _restoreManagedRuntime();
      await _migrateProfilesToWorkspace();
      if (Platform.isWindows &&
          (state.corePath == null || state.corePath!.isEmpty)) {
        state = state.copyWith(corePath: paths.defaultCoreFile.path);
        await _save();
      }
      final corePath = state.corePath ?? paths.defaultCoreFile.path;
      final detectedCoreVersion = await coreService.localCoreVersion(corePath);
      if (_shouldPersistDetectedCoreVersion(detectedCoreVersion)) {
        state = state.copyWith(coreVersion: detectedCoreVersion);
        await _save();
      }
      await refreshProfiles(saveHashes: false);
    } catch (error) {
      errorMessage = userMessage(error);
      logger.error('应用启动初始化失败', error);
    } finally {
      initialized = true;
      notifyListeners();
      if (errorMessage == null) unawaited(syncMappedProfilesOnStartup());
      if (Platform.isWindows) unawaited(_checkCoreUpdatesInBackground());
    }
  }

  Future<void> setThemeMode(AppThemeMode value) async {
    if (state.themeMode == value) return;
    state = state.copyWith(
      schemaVersion: AppState.currentSchemaVersion,
      themeMode: value,
    );
    notifyListeners();
    await _save();
  }

  Future<void> exportSettings() async {
    await _run(() async {
      final bundle = await settingsBundleService.exportBundle(state);
      try {
        if (documentAccess != null) {
          final exported = await documentAccess!.exportFile(
            bundle.path,
            suggestedName: 'mihomo-manager-settings.zip',
          );
          if (!exported) return;
        } else {
          final location = await getSaveLocation(
            acceptedTypeGroups: const <XTypeGroup>[
              XTypeGroup(
                label: 'Mihomo Manager 设置备份',
                extensions: <String>['zip'],
              ),
            ],
            suggestedName: 'mihomo-manager-settings.zip',
            confirmButtonText: '导出',
          );
          if (location == null) return;
          var targetPath = location.path;
          if (p.extension(targetPath).toLowerCase() != '.zip') {
            targetPath = '$targetPath.zip';
          }
          final target = File(targetPath);
          final temporary = File('${target.path}.export.tmp');
          await bundle.copy(temporary.path);
          await AtomicFile.replace(temporary: temporary, target: target);
        }
        operationMessage = '已导出全部可迁移设置。WebDAV 密码未包含在备份中。';
      } finally {
        try {
          if (await bundle.exists()) await bundle.delete();
        } catch (error) {
          logger.warning('清理设置导出文件失败：$error');
        }
      }
    }, label: '正在导出设置');
  }

  Future<void> importSettings() async {
    if (runtimeSnapshot.status == RuntimeStatus.running ||
        runtimeSnapshot.status == RuntimeStatus.starting ||
        runtimeSnapshot.status == RuntimeStatus.stopping ||
        runtimeSnapshot.status == RuntimeStatus.unknown) {
      throw const AppException(
        'settings_import_runtime_running',
        '导入设置前请先停止 Mihomo。',
      );
    }
    await _run(() async {
      File? selected;
      var temporary = false;
      try {
        if (documentAccess != null) {
          final selectedPath = await documentAccess!.importBundle(
            paths.staging.path,
          );
          if (selectedPath == null) return;
          selected = File(selectedPath);
          temporary = true;
        } else {
          final file = await openFile(
            acceptedTypeGroups: const <XTypeGroup>[
              XTypeGroup(
                label: 'Mihomo Manager 设置备份',
                extensions: <String>['zip'],
              ),
            ],
          );
          if (file == null) return;
          selected = File(file.path);
        }
        final result = await settingsBundleService.importBundle(
          selected,
          state,
        );
        state = result.state;
        snapshots.clear();
        syncStatuses.clear();
        await _refreshProfilesInternal();
        await _save();
        final passwordNotice = state.webdav == null
            ? ''
            : ' WebDAV 密码未导入，请重新保存 WebDAV 设置。';
        operationMessage =
            '已新增 ${result.importedProfiles} 个配置，合并 ${result.mergedProfiles} 个配置。$passwordNotice';
      } finally {
        if (temporary && selected != null) {
          try {
            if (await selected.exists()) await selected.delete();
          } catch (error) {
            logger.warning('清理设置导入文件失败：$error');
          }
        }
      }
    }, label: '正在导入设置');
  }

  Future<void> chooseConfigDirectory() async {
    if (documentAccess != null) {
      final imported = await documentAccess!.importDirectory(
        paths.workspaceDirectory.path,
      );
      if (imported.isEmpty) {
        throw const AppException(
          'config_directory_empty',
          '所选目录中没有可读取的 YAML 配置文件。',
        );
      }
      for (final path in imported) {
        await addProfile(path);
      }
      return;
    }
    final directory = await getDirectoryPath(confirmButtonText: '选择此目录');
    if (directory == null || directory.isEmpty) return;
    await importDirectory(directory);
  }

  Future<void> importDirectory(String directoryPath) async {
    await _run(() async {
      final discovered = await configService.discoverProfiles(directoryPath);
      final existingIds = profiles.map((profile) => profile.id).toSet();
      if (discovered.every((profile) => existingIds.contains(profile.id))) {
        return;
      }
      final imported = await configService.importDirectory(
        directoryPath,
        paths.workspaceDirectory,
      );
      final merged = <Profile>[
        ...profiles,
        ...imported.where((profile) => !existingIds.contains(profile.id)),
      ];
      state = state.copyWith(
        profiles: _uniqueProfiles(merged),
        configDirectory: paths.workspaceDirectory.path,
        activeProfileId:
            state.activeProfileId ??
            (imported.isEmpty ? null : imported.first.id),
      );
      await _refreshProfilesInternal();
      await _save();
      operationMessage =
          '已导入 ${imported.where((profile) => !existingIds.contains(profile.id)).length} 个 YAML 配置。';
    }, label: '正在导入配置');
  }

  Future<void> chooseConfigFile() async {
    if (documentAccess != null) {
      final path = await documentAccess!.importFile(
        paths.workspaceDirectory.path,
      );
      if (path != null) await addProfile(path);
      return;
    }
    final file = await openFile(
      acceptedTypeGroups: const <XTypeGroup>[
        XTypeGroup(label: 'Mihomo YAML', extensions: <String>['yaml', 'yml']),
      ],
    );
    if (file == null) return;
    await addProfile(file.path);
  }

  Future<void> addProfile(String configPath, {String? displayName}) async {
    await _run(() async {
      final normalized = p.normalize(configPath);
      final id = ConfigService.profileIdForPath(normalized);
      if (profiles.any((profile) => profile.id == id)) {
        operationMessage = '配置已经在列表中。';
        return;
      }
      final profile = await configService.importFile(
        normalized,
        paths.workspaceDirectory,
        displayName: displayName,
      );
      state = state.copyWith(
        profiles: <Profile>[...profiles, profile],
        activeProfileId: state.activeProfileId ?? profile.id,
        configDirectory: paths.workspaceDirectory.path,
      );
      await _refreshProfilesInternal();
      await _save();
      operationMessage = '已添加配置：${profile.displayName}。';
    }, label: '正在添加配置');
  }

  Future<void> removeProfile(String profileId) async {
    if (runtimeSnapshot.profileId == profileId && isRunning) {
      throw const AppException('profile_running', '运行中的配置不能直接移除，请先停止 Mihomo。');
    }
    await _run(() async {
      final remaining = profiles
          .where((profile) => profile.id != profileId)
          .toList(growable: false);
      state = state.copyWith(
        profiles: remaining,
        activeProfileId: state.activeProfileId == profileId
            ? (remaining.isEmpty ? null : remaining.first.id)
            : state.activeProfileId,
      );
      snapshots.remove(profileId);
      syncStatuses.remove(profileId);
      _syncGeoTimestamp();
      await _save();
      operationMessage = '已从列表移除配置。';
    }, label: '正在移除配置');
  }

  Future<void> refreshProfiles({bool saveHashes = false}) async {
    await _run(() async {
      final previousGeoUpdateAt = state.lastGeoUpdateAt;
      await _refreshProfilesInternal();
      if (saveHashes || previousGeoUpdateAt != state.lastGeoUpdateAt) {
        await _save();
      }
      operationMessage = '配置状态已刷新。';
    }, label: '正在刷新配置');
  }

  Future<void> startActive() async {
    _assertRuntimeConfirmed();
    final profile = activeProfile;
    if (profile == null) {
      throw const AppException('profile_missing', '请先添加并选择一个配置。');
    }
    await _run(() async {
      if (runtimeSnapshot.status == RuntimeStatus.running) {
        operationMessage = 'Mihomo 已在运行。';
        return;
      }
      await _startProfileInternal(profile);
    }, label: '正在启动 Mihomo');
  }

  Future<void> switchProfile(String profileId) async {
    _assertRuntimeConfirmed();
    final target = _profileById(profileId);
    if (target == null) throw const AppException('profile_missing', '目标配置不存在。');
    await _run(() async {
      final targetSnapshot = await _inspect(target);
      _assertValid(targetSnapshot);
      final previousId = runtimeSnapshot.profileId;
      final previous = _profileById(previousId);
      final wasRunning = runtimeSnapshot.status == RuntimeStatus.running;
      if (wasRunning) await runtime.stop();
      try {
        state = state.copyWith(activeProfileId: target.id);
        await _startProfileInternal(target);
        operationMessage = '已切换到 ${target.displayName}。';
      } catch (error) {
        state = state.copyWith(activeProfileId: previous?.id ?? target.id);
        if (wasRunning && previous != null) {
          try {
            await _startProfileInternal(previous);
            operationMessage = '目标配置启动失败，已恢复上一个配置。';
          } catch (restoreError) {
            logger.error('恢复上一个 Mihomo 配置失败', restoreError);
            operationMessage = '目标配置启动失败，且上一个配置恢复失败。';
          }
        }
        await _save();
        rethrow;
      }
      await _save();
    }, label: '正在切换配置');
  }

  Future<void> stopMihomo() async {
    _assertRuntimeConfirmed();
    await _run(() async {
      await runtime.stop();
      runtimeSnapshot = runtime.snapshot;
      operationMessage = 'Mihomo 已停止。';
      notifyListeners();
    }, label: '正在停止 Mihomo');
  }

  Future<void> downloadMissingGeo(String profileId) async {
    final profile = _profileById(profileId);
    if (profile == null) {
      throw const AppException('profile_missing', '请先添加并选择一个配置。');
    }
    await _run(() async {
      updatingGeo = true;
      notifyListeners();
      try {
        final directory = profile.workDir;
        final snapshot = await _inspect(
          profile,
          includeGeoFiles: true,
          geoDirectory: directory,
        );
        _assertValid(snapshot);
        await geoService.downloadFromSources(snapshot, directory);
        snapshots[profile.id] = await configService.withGeoFiles(
          snapshot,
          directory: directory,
        );
        _syncGeoTimestamp();
        await _save();
        operationMessage = '已下载缺失 Geo 文件。';
      } finally {
        updatingGeo = false;
        notifyListeners();
      }
    }, label: '正在下载缺失 Geo');
  }

  Future<SyncCheck> checkSync(String profileId) async {
    final profile = _profileById(profileId);
    final account = state.webdav;
    if (profile == null) throw const AppException('profile_missing', '配置不存在。');
    if (account == null) {
      throw const AppException('webdav_missing', '请先配置 WebDAV。');
    }
    final remotePath = profile.remotePath;
    if (remotePath == null || remotePath.trim().isEmpty) {
      throw const AppException(
        'webdav_mapping_missing',
        '请先为此配置填写明确的远端 YAML 路径。',
      );
    }
    _assertYamlRemotePath(remotePath);
    final password = await _webDavPassword(account);
    final snapshot = await _inspect(profile);
    final remote = await webDav.head(account, password, remotePath);
    final metadata = state.sync[profile.id];
    final hasBaseline =
        metadata?.localHash != null || metadata?.remoteEtag != null;
    final localHash = snapshot.isValid ? snapshot.sha256 : null;
    final localChanged = hasBaseline
        ? localHash != metadata?.localHash
        : !remote.exists;
    final remoteChanged = hasBaseline
        ? remote.exists && remote.etag != metadata?.remoteEtag
        : remote.exists;
    final status = switch ((localChanged, remoteChanged)) {
      (false, false) => SyncStatus.unchanged,
      (true, false) => SyncStatus.localChanged,
      (false, true) => SyncStatus.remoteChanged,
      (true, true) => SyncStatus.conflict,
    };
    syncStatuses[profile.id] = status;
    notifyListeners();
    return SyncCheck(
      status: status,
      localHash: localHash,
      remote: remote,
      message: status == SyncStatus.conflict ? '本地和远端都发生了变化，禁止自动覆盖。' : null,
    );
  }

  ProfileSyncService get _profileSync =>
      ProfileSyncService(webDav, configService, paths.profileBackups);

  Future<void> downloadProfile(String profileId) async {
    await _run(() async {
      final check = await checkSync(profileId);
      if (check.status == SyncStatus.conflict) {
        throw const AppException('webdav_conflict', '检测到冲突，请先手动选择保留本地或远端版本。');
      }
      if (!check.remote.exists) {
        throw const AppException('webdav_remote_missing', '远端文件不存在，不能拉取。');
      }
      final profile = _profileById(profileId)!;
      final account = state.webdav!;
      final prepared = await _profileSync.prepare(
        account,
        await _webDavPassword(account),
        profile,
        state.sync[profileId],
      );
      final changed = await _commitProfileSync(prepared, account);
      operationMessage = changed ? '已从 WebDAV 拉取配置；当前运行实例不会自动重启。' : '配置内容无变化。';
    }, label: '正在从 WebDAV 拉取');
  }

  Future<bool> _commitProfileSync(
    PreparedProfileSync prepared,
    WebDavAccount account,
  ) async {
    final current = _profileById(prepared.profile.id);
    if (!identical(state.webdav, account) ||
        current == null ||
        current.remotePath != prepared.profile.remotePath ||
        current.configPath != prepared.profile.configPath ||
        current.workDir != prepared.profile.workDir) {
      throw const AppException(
        'sync_mapping_changed',
        '同步期间账号或配置映射发生变化，已取消替换。',
      );
    }
    final changed = await _profileSync.commit(prepared);
    final old = state.sync[current.id];
    state = state.copyWith(
      sync: <String, SyncMetadata>{
        ...state.sync,
        current.id: SyncMetadata(
          resourceKey: ProfileSyncService.resourceKey(account, current),
          localHash: prepared.candidate?.sha256 ?? prepared.localHash,
          remoteEtag: prepared.download.etag,
          remoteModifiedAt:
              prepared.download.modifiedAt ??
              (prepared.download.notModified ? old?.remoteModifiedAt : null),
          lastSyncAt: DateTime.now(),
        ),
      },
    );
    await _inspect(
      current,
      includeGeoFiles: true,
      geoDirectory: _geoDirectoryFor(current),
    );
    _syncGeoTimestamp();
    await _save();
    syncStatuses[current.id] = SyncStatus.unchanged;
    syncErrors.remove(current.id);
    return changed;
  }

  /// Exactly one download-only round per application launch.
  Future<void> syncMappedProfilesOnStartup() async {
    if (_startupSyncStarted || _disposed) return;
    _startupSyncStarted = true;
    final account = state.webdav;
    final mapped = profiles
        .where((profile) => profile.remotePath?.trim().isNotEmpty == true)
        .toList();
    if (account == null || mapped.isEmpty) return;
    syncingOnStartup = true;
    startupSyncMessage = '正在检查云端配置…';
    notifyListeners();
    var updated = 0;
    var unchanged = 0;
    var failed = 0;
    try {
      for (final profile in mapped) {
        if (_disposed) return;
        syncStatuses[profile.id] = SyncStatus.syncing;
        notifyListeners();
        try {
          _assertYamlRemotePath(profile.remotePath!);
          final prepared = await _profileSync.prepare(
            account,
            await _webDavPassword(account),
            profile,
            state.sync[profile.id],
          );
          // Never hold the application mutation lock during automatic network I/O.
          while (busy && !_disposed) {
            final pending = _operation;
            if (pending != null) {
              try {
                await pending;
              } catch (_) {
                /* User operation owns its error. */
              }
            } else {
              await Future<void>.delayed(const Duration(milliseconds: 50));
            }
          }
          if (_disposed) return;
          var changed = false;
          await _run(
            () async {
              changed = await _commitProfileSync(prepared, account);
            },
            label: '正在更新云端配置',
            reportError: false,
          );
          if (changed) {
            updated++;
          } else {
            unchanged++;
          }
        } catch (error) {
          failed++;
          if (_profileById(profile.id) != null) {
            syncStatuses[profile.id] = SyncStatus.failed;
            syncErrors[profile.id] = userMessage(error);
          }
          logger.warning('启动同步失败，profile=${profile.id}：${userMessage(error)}');
        }
        notifyListeners();
      }
      startupSyncMessage =
          '启动同步：更新 $updated 个，无变化 $unchanged 个，失败 $failed 个。'
          '${updated > 0 && isRunning ? ' 文件已更新，运行实例待重新加载。' : ''}';
    } finally {
      syncingOnStartup = false;
      notifyListeners();
    }
  }

  Future<void> uploadProfile(String profileId) async {
    final profile = _profileById(profileId);
    final account = state.webdav;
    if (profile == null || account == null) {
      throw const AppException('webdav_missing', '配置或 WebDAV 不存在。');
    }
    await _run(() async {
      final remotePath = profile.remotePath;
      if (remotePath == null || remotePath.trim().isEmpty) {
        throw const AppException('webdav_mapping_missing', '请先填写远端 YAML 路径。');
      }
      _assertYamlRemotePath(remotePath);
      final check = await checkSync(profileId);
      if (check.status == SyncStatus.conflict ||
          check.status == SyncStatus.remoteChanged) {
        throw const AppException('webdav_conflict', '远端已变化，已阻止无提示覆盖。');
      }
      if (check.remote.exists &&
          (check.remote.etag == null || check.remote.etag!.isEmpty)) {
        throw const AppException(
          'webdav_validator_missing',
          '远端没有 ETag，已阻止无条件覆盖。',
        );
      }
      final bytes = await File(profile.configPath).readAsBytes();
      final snapshot = configService.inspectBytes(
        profile.configPath,
        profile.workDir,
        bytes,
      );
      _assertValid(snapshot);
      final password = await _webDavPassword(account);
      final etag = await webDav.upload(
        account,
        password,
        remotePath,
        bytes,
        ifMatch: check.remote.exists ? check.remote.etag : null,
        createOnly: !check.remote.exists,
      );
      state = state.copyWith(
        sync: <String, SyncMetadata>{
          ...state.sync,
          profile.id: SyncMetadata(
            resourceKey: ProfileSyncService.resourceKey(account, profile),
            localHash: snapshot.sha256,
            remoteEtag: etag ?? check.remote.etag,
            lastSyncAt: DateTime.now(),
          ),
        },
      );
      await _save();
      syncStatuses[profile.id] = SyncStatus.unchanged;
      operationMessage = '已上传配置到 WebDAV。';
    }, label: '正在上传到 WebDAV');
  }

  Future<void> saveWebDav({
    required String baseUrl,
    required String remoteRoot,
    required String username,
    required String password,
  }) async {
    await _run(() async {
      final id = state.webdav?.id ?? 'default';
      final passwordRef = state.webdav?.passwordRef.isNotEmpty == true
          ? state.webdav!.passwordRef
          : 'mihomo-manager/webdav/$id';
      final account = WebDavAccount(
        id: id,
        baseUrl: baseUrl.trim(),
        remoteRoot: _normalizeRemotePath(remoteRoot),
        username: username.trim(),
        passwordRef: passwordRef,
      );
      if (password.isNotEmpty) await credentials.write(passwordRef, password);
      state = state.copyWith(
        webdav: account,
        sync: const <String, SyncMetadata>{},
      );
      syncStatuses.clear();
      syncErrors.clear();
      remoteBrowsePath = '';
      remoteFiles = const <RemoteFile>[];
      await _save();
      operationMessage = 'WebDAV 设置已保存。密码只写入系统安全存储。';
    }, label: '正在保存 WebDAV 设置');
  }

  Future<void> testWebDav() async {
    final account = state.webdav;
    if (account == null) {
      throw const AppException('webdav_missing', '请先保存 WebDAV 设置。');
    }
    await _run(() async {
      final password = await _webDavPassword(account);
      await webDav.list(account, password);
      operationMessage = 'WebDAV 连接成功。';
    }, label: '正在测试 WebDAV');
  }

  Future<void> browseWebDav({String? path}) async {
    final account = state.webdav;
    if (account == null) {
      throw const AppException('webdav_missing', '请先保存 WebDAV 设置。');
    }
    final requestedPath = _normalizeRemotePath(path ?? remoteBrowsePath);
    await _run(() async {
      final password = await _webDavPassword(account);
      remoteFiles = await webDav.list(
        account,
        password,
        remotePath: requestedPath,
      );
      remoteBrowsePath = requestedPath;
      operationMessage = '已读取 WebDAV 目录（${remoteFiles.length} 项）。';
      notifyListeners();
    }, label: '正在读取 WebDAV 目录');
  }

  Future<void> browseWebDavParent() async {
    final segments = _normalizeRemotePath(
      remoteBrowsePath,
    ).split('/').where((segment) => segment.isNotEmpty).toList();
    if (segments.isNotEmpty) segments.removeLast();
    await browseWebDav(path: segments.join('/'));
  }

  Future<void> downloadRemoteProfile(String remotePath) async {
    final account = state.webdav;
    if (account == null) {
      throw const AppException('webdav_missing', '请先保存 WebDAV 设置。');
    }
    final normalizedPath = _normalizeRemotePath(remotePath);
    _assertYamlRemotePath(normalizedPath);
    await _run(() async {
      if (isRemoteProfileDownloaded(normalizedPath)) {
        throw const AppException(
          'webdav_profile_exists',
          '此 WebDAV 配置已经添加到配置列表。',
        );
      }
      final password = await _webDavPassword(account);
      final remote = await webDav.downloadVersion(
        account,
        password,
        normalizedPath,
      );
      final bytes = remote.bytes!;
      final candidate = configService.inspectBytes(
        normalizedPath,
        paths.workspaceDirectory.path,
        bytes,
      );
      _assertValid(candidate);
      final imported = await configService.importBytes(
        normalizedPath,
        bytes,
        paths.workspaceDirectory,
        displayName: p.basenameWithoutExtension(normalizedPath),
      );
      final existing = profiles.where((profile) => profile.id == imported.id);
      final profile = imported.copyWith(remotePath: normalizedPath);
      final merged = existing.isEmpty
          ? <Profile>[...profiles, profile]
          : profiles
                .map((item) => item.id == imported.id ? profile : item)
                .toList(growable: false);
      state = state.copyWith(
        profiles: merged,
        activeProfileId: state.activeProfileId ?? profile.id,
        configDirectory: paths.workspaceDirectory.path,
        sync: <String, SyncMetadata>{
          ...state.sync,
          profile.id: SyncMetadata(
            resourceKey: ProfileSyncService.resourceKey(account, profile),
            localHash: candidate.sha256,
            remoteEtag: remote.etag,
            remoteModifiedAt: remote.modifiedAt,
            lastSyncAt: DateTime.now(),
          ),
        },
      );
      await _refreshProfilesInternal();
      await _save();
      syncStatuses[profile.id] = SyncStatus.unchanged;
      operationMessage = '已下载并添加配置：${profile.displayName}。';
    }, label: '正在下载并添加 WebDAV 配置');
  }

  bool isRemoteProfileDownloaded(String remotePath) {
    final normalizedPath = _normalizeRemotePath(remotePath);
    return profiles.any(
      (profile) =>
          profile.remotePath != null &&
          _normalizeRemotePath(profile.remotePath!) == normalizedPath,
    );
  }

  Future<void> setRemotePath(String profileId, String remotePath) async {
    await _run(() async {
      final profile = _profileById(profileId);
      if (profile == null) {
        throw const AppException('profile_missing', '配置不存在。');
      }
      final updated = profiles
          .map((item) {
            if (item.id != profileId) return item;
            return remotePath.trim().isEmpty
                ? item.copyWith(clearRemotePath: true)
                : item.copyWith(remotePath: remotePath.trim());
          })
          .toList(growable: false);
      final sync = Map<String, SyncMetadata>.from(state.sync);
      if (profile.remotePath?.trim() != remotePath.trim()) {
        sync.remove(profileId);
        syncStatuses.remove(profileId);
        syncErrors.remove(profileId);
      }
      state = state.copyWith(profiles: updated, sync: sync);
      await _save();
      operationMessage = 'WebDAV 远端映射已保存。';
    }, label: '正在保存 WebDAV 映射');
  }

  Future<void> chooseCorePath() async {
    final file = await openFile(
      acceptedTypeGroups: const <XTypeGroup>[
        XTypeGroup(label: 'Mihomo Windows Core', extensions: <String>['exe']),
      ],
    );
    if (file == null) return;
    await setCorePath(file.path);
  }

  Future<void> setCorePath(String corePath) async {
    if (Platform.isAndroid) {
      throw const AppException(
        'android_core_bundled',
        'Android 核心随 APK 安装和更新。',
      );
    }
    await _run(() async {
      if (p.basename(corePath).toLowerCase() != 'mihomo.exe') {
        throw const AppException(
          'core_name_invalid',
          'Windows 核心文件名必须是 mihomo.exe。',
        );
      }
      final normalizedPath = p.normalize(corePath);
      final version = await coreService.localCoreVersion(normalizedPath);
      state = state.copyWith(corePath: normalizedPath, coreVersion: version);
      await _save();
      operationMessage = '核心路径已保存。';
    }, label: '正在读取核心版本');
  }

  Future<void> checkCoreUpdates({bool silent = false}) async {
    if (Platform.isAndroid) return;
    if (checkingCore) return;
    checkingCore = true;
    if (!silent) errorMessage = null;
    notifyListeners();
    try {
      final corePath = state.corePath;
      if (corePath != null && corePath.isNotEmpty) {
        final detectedVersion = await coreService.localCoreVersion(corePath);
        if (_shouldPersistDetectedCoreVersion(detectedVersion)) {
          state = state.copyWith(coreVersion: detectedVersion);
          await _save();
        }
      }
      final releases = await coreService.findReleases();
      latestRelease = releases.firstOrNull;
      if (!silent) {
        operationMessage = latestRelease == null
            ? '没有找到当前平台的 Mihomo Release。'
            : isLatestCoreInstalled
            ? '当前核心已是最新版本。'
            : '发现核心更新：${latestRelease!.tag}。';
      }
    } catch (error) {
      if (!silent) errorMessage = userMessage(error);
      logger.error('检查核心更新失败', error);
      rethrow;
    } finally {
      checkingCore = false;
      notifyListeners();
    }
  }

  Future<void> _checkCoreUpdatesInBackground() async {
    if (_operation != null || checkingCore || updatingCore) return;
    try {
      await checkCoreUpdates(silent: true);
    } catch (error) {
      logger.warning('启动后后台检查核心更新失败：$error');
    }
  }

  Future<void> installLatestCore() async {
    _assertRuntimeConfirmed();
    if (Platform.isAndroid) {
      throw const AppException(
        'android_core_bundled',
        'Android 核心随 APK 安装和更新。',
      );
    }
    final release = latestRelease;
    if (release == null) {
      throw const AppException('core_release_missing', '请先检查核心更新。');
    }
    if (isLatestCoreInstalled) {
      throw const AppException('core_already_current', '当前核心已经是此版本。');
    }
    await _run(() async {
      updatingCore = true;
      errorMessage = null;
      notifyListeners();
      final staged = await coreService.downloadAndStage(release);
      final wasRunning = isRunning;
      final runningProfile = _profileById(runtimeSnapshot.profileId);
      if (wasRunning) await runtime.stop();
      CoreReplacement? replacement;
      try {
        replacement = await coreService.replaceCore(
          stagedBinary: staged.binary,
          corePath: state.corePath!,
        );
        if (wasRunning && runningProfile != null) {
          await _startProfileInternal(runningProfile);
        }
        state = state.copyWith(coreVersion: release.tag);
        await _save();
        operationMessage = '核心 ${release.tag} 已安装并通过启动检查。';
      } catch (error) {
        if (replacement != null) await coreService.rollback(replacement);
        if (wasRunning && runningProfile != null) {
          try {
            await _startProfileInternal(runningProfile);
          } catch (restoreError) {
            logger.error('核心回滚后恢复 Mihomo 配置失败', restoreError);
          }
        }
        rethrow;
      } finally {
        updatingCore = false;
        notifyListeners();
      }
    }, label: '正在下载并安装核心');
  }

  Future<void> _migrateProfilesToWorkspace() async {
    if (profiles.isEmpty) return;
    final groups = <String, List<Profile>>{};
    for (final profile in profiles) {
      final sourceWorkDir = profile.workDir.trim().isEmpty
          ? p.dirname(profile.configPath)
          : profile.workDir;
      if (_isWorkspacePath(profile.configPath) &&
          _isWorkspacePath(sourceWorkDir)) {
        continue;
      }
      groups
          .putIfAbsent(_pathKey(sourceWorkDir), () => <Profile>[])
          .add(profile.copyWith(workDir: sourceWorkDir));
    }
    if (groups.isEmpty) return;

    final migrated = <String, Profile>{
      for (final profile in profiles) profile.id: profile,
    };
    var changed = false;
    for (final group in groups.values) {
      try {
        List<Profile> imported;
        final sourceDirectory = Directory(group.first.workDir);
        if (await sourceDirectory.exists()) {
          imported = await configService.importDirectory(
            sourceDirectory.path,
            paths.workspaceDirectory,
          );
        } else {
          imported = <Profile>[];
          for (final profile in group) {
            if (await File(profile.configPath).exists()) {
              imported.add(
                await configService.importFile(
                  profile.configPath,
                  paths.workspaceDirectory,
                  displayName: profile.displayName,
                ),
              );
            }
          }
        }
        final importedById = <String, Profile>{
          for (final profile in imported) profile.id: profile,
        };
        for (final profile in group) {
          var privateProfile = importedById[profile.id];
          if (privateProfile == null &&
              await File(profile.configPath).exists()) {
            privateProfile = await configService.importFile(
              profile.configPath,
              paths.workspaceDirectory,
              displayName: profile.displayName,
            );
          }
          if (privateProfile == null) continue;
          migrated[profile.id] = profile.copyWith(
            configPath: privateProfile.configPath,
            workDir: privateProfile.workDir,
          );
          changed = true;
        }
      } catch (error) {
        logger.warning('迁移配置到私有工作目录失败：${group.first.workDir} | $error');
      }
    }
    if (!changed) return;
    state = state.copyWith(
      profiles: profiles
          .map((profile) => migrated[profile.id] ?? profile)
          .toList(growable: false),
      configDirectory: paths.workspaceDirectory.path,
    );
    await _save();
  }

  Future<void> _refreshProfilesInternal() async {
    for (final profile in profiles) {
      snapshots[profile.id] = await _inspect(
        profile,
        includeGeoFiles: true,
        geoDirectory: _geoDirectoryFor(profile),
      );
    }
    _syncGeoTimestamp();
    notifyListeners();
  }

  Future<ConfigSnapshot> _inspect(
    Profile profile, {
    bool includeGeoFiles = false,
    String? geoDirectory,
  }) async {
    var snapshot = await configService.inspect(profile);
    if (includeGeoFiles) {
      snapshot = await configService.withGeoFiles(
        snapshot,
        directory: geoDirectory,
      );
    }
    snapshots[profile.id] = snapshot;
    return snapshot;
  }

  Future<void> _startProfileInternal(Profile profile) async {
    _assertRuntimeConfirmed();
    // Keep the Geo inventory in the snapshot before starting as well. If the
    // runtime fails, there is no successful post-start inspection to restore
    // it, and an empty snapshot would make the Geo page look uninstalled.
    final snapshot = await _inspect(
      profile,
      includeGeoFiles: true,
      geoDirectory: _geoDirectoryFor(profile),
    );
    _assertValid(snapshot);
    await runtime.start(
      profile: profile,
      corePath: state.corePath ?? paths.defaultCoreFile.path,
      requiresElevation: snapshot.tunEnabled,
    );
    runtimeSnapshot = runtime.snapshot;
    final used = profile.copyWith(
      lastUsedAt: DateTime.now(),
      lastKnownHash: snapshot.sha256,
    );
    state = state.copyWith(
      activeProfileId: profile.id,
      profiles: profiles
          .map((item) => item.id == profile.id ? used : item)
          .toList(growable: false),
    );
    await _inspect(
      profile,
      includeGeoFiles: true,
      geoDirectory: runtimeSnapshot.workDir ?? profile.workDir,
    );
    _syncGeoTimestamp();
    await _save();
    notifyListeners();
  }

  void _assertValid(ConfigSnapshot snapshot) {
    if (!snapshot.isValid) {
      throw AppException('config_invalid', snapshot.error ?? '配置无效。');
    }
  }

  Future<String> _webDavPassword(WebDavAccount account) async {
    final password = await credentials.read(account.passwordRef);
    if (password == null) {
      throw const AppException(
        'webdav_password_missing',
        '找不到 WebDAV 密码，请重新保存设置。',
      );
    }
    return password;
  }

  Future<void> _save() {
    final snapshot = state;
    final save = _saveQueue.then((_) => stateStore.save(snapshot));
    _saveQueue = save.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        logger.error('保存应用状态失败', error);
      },
    );
    return save;
  }

  void _assertRuntimeConfirmed() {
    if (runtimeSnapshot.status == RuntimeStatus.unknown || _restoringRuntime) {
      throw const AppException('runtime_unknown', '尚未确认之前的 Mihomo 状态，请先重新识别。');
    }
  }

  Future<void> retryRuntimeDetection() async {
    if (!Platform.isWindows || !initialized || busy || _disposed) return;
    _restoreRetry?.cancel();
    _restoreRetryIndex = 0;
    await _retryRestoreSafely();
  }

  Future<void> _restoreManagedRuntime() async {
    final managed = state.managedRuntime;
    if (_restoringRuntime || _disposed) return;
    if (busy) {
      _scheduleRuntimeRetry();
      return;
    }
    if (managed == null && runtime is! WindowsRuntime) return;
    _restoringRuntime = true;
    try {
      final result = managed != null
          ? await runtime.restoreManagedProcess(managed)
          : await (runtime as WindowsRuntime).discoverManagedProcess(
              profiles,
              state.corePath ?? paths.defaultCoreFile.path,
            );
      if (_disposed) return;
      if (result.status == RuntimeRestoreStatus.unknown) {
        runtimeSnapshot = RuntimeSnapshot(
          status: RuntimeStatus.unknown,
          pid: managed?.pid,
          profileId: managed?.profileId,
          corePath: managed?.corePath,
          workDir: managed?.workDir,
          configPath: managed?.configPath,
          startedAt: managed?.startedAt,
          creationTime: managed?.creationTime,
          message: '暂时无法核验之前的进程，管理记录已保留。',
        );
        _scheduleRuntimeRetry();
      } else if (result.status == RuntimeRestoreStatus.absent) {
        logger.info('确认原受管进程已退出或身份不符，清理旧记录，pid=${managed?.pid}');
        state = state.copyWith(clearManagedRuntime: true);
        runtimeSnapshot = const RuntimeSnapshot(message: '之前的 Mihomo 进程已退出。');
        await _save();
      } else {
        _restoreRetry?.cancel();
        runtimeSnapshot = result.snapshot!;
        final profile = _profileById(runtimeSnapshot.profileId);
        if (profile != null) {
          state = state.copyWith(activeProfileId: profile.id);
        }
        await _save();
      }
      notifyListeners();
    } catch (error) {
      runtimeSnapshot = const RuntimeSnapshot(
        status: RuntimeStatus.unknown,
        message: '暂时无法识别之前的核心，请重新识别。',
      );
      logger.warning('恢复进程查询失败，保留管理记录：$error');
      _scheduleRuntimeRetry();
    } finally {
      _restoringRuntime = false;
      notifyListeners();
    }
  }

  void _scheduleRuntimeRetry() {
    if (!Platform.isWindows || _disposed || _restoreRetryIndex >= 3) return;
    final seconds = <int>[1, 3, 10][_restoreRetryIndex++];
    _restoreRetry?.cancel();
    _restoreRetry = Timer(Duration(seconds: seconds), () {
      if (!_disposed) unawaited(_retryRestoreSafely());
    });
  }

  Future<void> _retryRestoreSafely() async {
    try {
      await _restoreManagedRuntime();
    } catch (error) {
      logger.warning('重新识别 Mihomo 失败，保留记录：$error');
    }
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _restoreRetry?.cancel();
    runtime.onState = null;
    runtime.onLog = null;
    super.dispose();
  }

  Future<void> _run(
    Future<void> Function() action, {
    required String label,
    bool reportError = true,
  }) async {
    if (_operation != null) {
      throw const AppException('operation_busy', '另一个操作正在进行，请稍候。');
    }
    busy = true;
    _operationLabel = label;
    if (reportError) {
      operationMessage = null;
      errorMessage = null;
    }
    notifyListeners();
    final future = action();
    _operation = future;
    try {
      await future;
    } catch (error) {
      if (reportError) errorMessage = userMessage(error);
      logger.error('应用操作失败', error);
      rethrow;
    } finally {
      _operation = null;
      _operationLabel = null;
      busy = false;
      notifyListeners();
    }
  }

  void _onRuntimeState(RuntimeSnapshot value) {
    runtimeSnapshot = value;
    if (value.status == RuntimeStatus.running &&
        value.pid != null &&
        value.profileId != null &&
        value.corePath != null &&
        value.workDir != null &&
        value.configPath != null &&
        value.startedAt != null) {
      state = state.copyWith(
        managedRuntime: ManagedRuntimeState(
          pid: value.pid!,
          profileId: value.profileId!,
          corePath: value.corePath!,
          workDir: value.workDir!,
          configPath: value.configPath!,
          startedAt: value.startedAt!,
          creationTime: value.creationTime,
        ),
      );
      unawaited(_save());
    } else if (value.status == RuntimeStatus.stopped ||
        value.status == RuntimeStatus.failed) {
      if (state.managedRuntime != null) {
        state = state.copyWith(clearManagedRuntime: true);
        unawaited(_save());
      }
    }
    notifyListeners();
  }

  void _onRuntimeLog(String line, {required bool error}) {
    final prefix = error ? '[stderr]' : '[stdout]';
    recentLogs.insert(0, '$prefix $line');
    if (recentLogs.length > 120) {
      recentLogs.removeRange(120, recentLogs.length);
    }
    notifyListeners();
  }

  void clearError() {
    errorMessage = null;
    notifyListeners();
  }

  bool get isLatestCoreInstalled {
    final current = _versionKey(state.coreVersion);
    final latest = _versionKey(latestRelease?.tag);
    return current != null && latest != null && current == latest;
  }

  bool get isCoreUpdateAvailable =>
      latestRelease != null && !isLatestCoreInstalled;

  Profile? _profileById(String? id) {
    if (id == null) return null;
    for (final profile in profiles) {
      if (profile.id == id) return profile;
    }
    return null;
  }

  ConfigSnapshot? _snapshotById(String? id) =>
      id == null ? null : snapshots[id];

  static String? _versionKey(String? value) {
    if (value == null) return null;
    final match = RegExp(
      r'v?(\d+\.\d+\.\d+(?:[-+][\w.-]+)?)',
      caseSensitive: false,
    ).firstMatch(value.trim());
    return match?.group(1)?.toLowerCase();
  }

  bool _shouldPersistDetectedCoreVersion(String detectedVersion) {
    if (detectedVersion != '已安装（版本未知）') return true;
    return state.coreVersion == null || state.coreVersion == '未安装';
  }

  void _syncGeoTimestamp() {
    final latest = _latestGeoModifiedAt(activeSnapshot);
    if (latest == state.lastGeoUpdateAt) return;
    state = state.copyWith(
      lastGeoUpdateAt: latest,
      clearLastGeoUpdateAt: latest == null,
    );
  }

  static DateTime? _latestGeoModifiedAt(ConfigSnapshot? snapshot) {
    DateTime? latest;
    for (final file in snapshot?.geoFiles ?? const <GeoFileInfo>[]) {
      final modifiedAt = file.exists ? file.modifiedAt : null;
      if (modifiedAt != null &&
          (latest == null || modifiedAt.isAfter(latest))) {
        latest = modifiedAt;
      }
    }
    return latest;
  }

  String _geoDirectoryFor(Profile profile) {
    if (runtimeSnapshot.profileId == profile.id &&
        runtimeSnapshot.workDir != null &&
        (runtimeSnapshot.status == RuntimeStatus.running ||
            runtimeSnapshot.status == RuntimeStatus.starting)) {
      return runtimeSnapshot.workDir!;
    }
    return profile.workDir;
  }

  bool _isWorkspacePath(String path) =>
      _isUnderDirectory(path, paths.workspaceDirectory.path) ||
      _pathKey(path) == _pathKey(paths.workspaceDirectory.path);

  static String _pathKey(String value) => p.normalize(value).toLowerCase();

  static bool _isUnderDirectory(String filePath, String directoryPath) {
    final file = _pathKey(filePath);
    final directory = _pathKey(
      directoryPath,
    ).replaceAll(RegExp(r'[/\\]+$'), '');
    return file == directory ||
        file.startsWith('$directory${Platform.pathSeparator}') ||
        file.startsWith('$directory/');
  }

  static List<Profile> _uniqueProfiles(List<Profile> values) {
    final result = <Profile>[];
    final seen = <String>{};
    for (final profile in values) {
      if (seen.add(_pathKey(profile.configPath))) result.add(profile);
    }
    return result;
  }

  static void _assertYamlRemotePath(String value) {
    final normalized = value.trim().toLowerCase();
    if (!normalized.endsWith('.yaml') && !normalized.endsWith('.yml')) {
      throw const AppException(
        'webdav_extension_invalid',
        'WebDAV 映射只能指向 .yaml 或 .yml 文件。',
      );
    }
  }

  static String _normalizeRemotePath(String value) => value
      .trim()
      .replaceAll('\\', '/')
      .split('/')
      .where((segment) => segment.isNotEmpty)
      .join('/');
}

extension _IterableFirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

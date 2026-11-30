import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mihomo_manager/app/app_controller.dart';
import 'package:mihomo_manager/core/logging/app_logger.dart';
import 'package:mihomo_manager/core/paths/app_paths.dart';
import 'package:mihomo_manager/data/config/config_service.dart';
import 'package:mihomo_manager/data/mihomo_api/geo_service.dart';
import 'package:mihomo_manager/data/release_catalog/core_update_service.dart';
import 'package:mihomo_manager/data/settings_transfer/settings_bundle_service.dart';
import 'package:mihomo_manager/data/state_store/state_store.dart';
import 'package:mihomo_manager/data/webdav/profile_sync_service.dart';
import 'package:mihomo_manager/data/webdav/webdav_service.dart';
import 'package:mihomo_manager/domain/models/models.dart';
import 'package:mihomo_manager/platform/runtime/mihomo_runtime.dart';
import 'package:mihomo_manager/platform/runtime/windows_process_identity.dart';
import 'package:mihomo_manager/platform/secure/secret_store.dart';

const account = WebDavAccount(
  id: 'test',
  baseUrl: 'https://dav.invalid',
  remoteRoot: '',
  username: 'user',
  passwordRef: 'test',
);

class TestSecrets implements SecretStore {
  @override
  Future<String?> read(String key) async => 'password';
  @override
  Future<void> write(String key, String value) async {}
  @override
  Future<void> delete(String key) async {}
}

class GatedConfig extends ConfigService {
  GatedConfig(super.logger);
  final entered = Completer<void>();
  final release = Completer<void>();
  bool waiting = true;
  @override
  Future<ConfigSnapshot> inspect(Profile profile) async {
    if (waiting) {
      waiting = false;
      entered.complete();
      await release.future;
    }
    return super.inspect(profile);
  }
}

class TestRuntime implements MihomoRuntime {
  @override
  RuntimeLogCallback? onLog;
  @override
  RuntimeStateCallback? onState;
  RuntimeRestoreStatus result = RuntimeRestoreStatus.unknown;
  int starts = 0;
  int stops = 0;
  @override
  RuntimeSnapshot snapshot = const RuntimeSnapshot();
  @override
  bool get isOwnedProcessRunning => snapshot.status == RuntimeStatus.running;
  @override
  Future<RuntimeSnapshot> start({
    required Profile profile,
    required String corePath,
    bool requiresElevation = false,
  }) async {
    starts++;
    return snapshot;
  }

  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  Future<RuntimeRestoreResult> restoreManagedProcess(
    ManagedRuntimeState managed,
  ) async {
    if (result == RuntimeRestoreStatus.restored) {
      snapshot = RuntimeSnapshot(
        status: RuntimeStatus.running,
        pid: managed.pid,
        profileId: managed.profileId,
        corePath: managed.corePath,
        workDir: managed.workDir,
        configPath: managed.configPath,
        startedAt: managed.startedAt,
        creationTime: '123',
      );
      onState?.call(snapshot);
      return RuntimeRestoreResult(result, snapshot: snapshot);
    }
    return RuntimeRestoreResult(result);
  }
}

void main() {
  late Directory root;
  late AppPaths paths;
  late AppLogger logger;
  late ConfigService config;
  late Profile profile;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('mihomo-sync-test-');
    paths = AppPaths.fromRoot(root);
    await paths.ensureDirectories();
    logger = AppLogger(paths.logs);
    config = ConfigService(logger);
    profile = Profile(
      id: 'home',
      displayName: 'Home',
      workDir: paths.workspaceDirectory.path,
      configPath:
          '${paths.workspaceDirectory.path}${Platform.pathSeparator}home.yaml',
      remotePath: 'home.yaml',
    );
    await File(profile.configPath).writeAsString('port: 7890\n');
  });
  tearDown(() async {
    // AppLogger serializes writes independently of the controller.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await root.delete(recursive: true);
  });

  AppController controller(WebDavService dav, TestRuntime runtime) {
    final result = AppController(
      paths: paths,
      logger: logger,
      stateStore: StateStore(paths, logger),
      configService: config,
      geoService: GeoService(logger),
      webDav: dav,
      coreService: CoreUpdateService(paths, logger),
      settingsBundleService: SettingsBundleService(paths, config, logger),
      credentials: TestSecrets(),
      runtime: runtime,
    );
    addTearDown(result.dispose);
    result.state = AppState(
      profiles: [profile],
      activeProfileId: profile.id,
      webdav: account,
    );
    result.initialized = true;
    return result;
  }

  test(
    'PID and PowerShell dates are parsed without variable or timezone mistakes',
    () {
      expect(
        tasklistContainsPid('"mihomo.exe","1234","Console","1","20 K"', 1234),
        isTrue,
      );
      expect(
        tasklistContainsPid(
          'INFO: No tasks are running which match the specified criteria.',
          1234,
        ),
        isFalse,
      );
      expect(tasklistContainsPid('信息: 没有运行的任务匹配指定标准。', 1234), isFalse);
      expect(tasklistContainsPid('', 1234), isNull);
      expect(tasklistContainsPid('bad output', 1234), isNull);
      expect(
        tasklistContainsPid('"mihomo.exe","1234"', 1234, exitCode: 1),
        isNull,
      );
      expect(
        parseWindowsProcessDate('/Date(1700000000000+0800)/'),
        DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true),
      );
      expect(
        parseWindowsProcessDate('2026-10-15T01:00:00Z'),
        DateTime.utc(2026, 10, 15, 1),
      );
    },
  );

  test('command identity checks exact arguments rather than path substrings', () {
    final managed = ManagedRuntimeState(
      pid: 1,
      profileId: 'p',
      corePath: r'C:\core\my-core.exe',
      workDir: r'C:\private dir',
      configPath: r'C:\private dir\home.yaml',
      startedAt: DateTime.now(),
    );
    expect(
      commandMatchesProfile(
        r'"C:\core\my-core.exe" -d "C:\private dir" -f "C:\private dir\home.yaml"',
        managed,
      ),
      isTrue,
    );
    expect(
      commandMatchesProfile(
        r'"C:\core\my-core.exe" -d "C:\private dir-other" -f "C:\private dir\home.yaml.old"',
        managed,
      ),
      isFalse,
    );
    final restored = ManagedRuntimeState.fromJson({
      ...managed.toJson(),
      'creationTime': '133223344556677889',
    });
    expect(restored.creationTime, '133223344556677889');
    expect(ManagedRuntimeState.fromJson(managed.toJson()).creationTime, isNull);
  });

  test(
    'startup adopts remote content including local edits, backs up and runs once',
    () async {
      var requests = 0;
      final dav = WebDavService(
        logger,
        client: MockClient((request) async {
          requests++;
          expect(request.method, 'GET');
          return http.Response('port: 7891\n', 200, headers: {'etag': '"new"'});
        }),
      );
      final runtime = TestRuntime();
      final app = controller(dav, runtime);
      app.runtimeSnapshot = const RuntimeSnapshot(
        status: RuntimeStatus.running,
        pid: 99,
      );
      await app.syncMappedProfilesOnStartup();
      await app.syncMappedProfilesOnStartup();
      expect(requests, 1);
      expect(await File(profile.configPath).readAsString(), 'port: 7891\n');
      final backups = await paths.profileBackups
          .list()
          .where((f) => f is File)
          .cast<File>()
          .toList();
      expect(backups, hasLength(1));
      expect(await backups.single.readAsString(), 'port: 7890\n');
      expect(app.state.sync[profile.id]?.remoteEtag, '"new"');
      expect(app.startupSyncMessage, contains('更新 1 个'));
      expect(app.startupSyncMessage, contains('待重新加载'));
      expect(runtime.starts + runtime.stops, 0);
    },
  );

  test('unchanged content does not rewrite file or create backups', () async {
    final target = File(profile.configPath);
    final before = (await target.stat()).modified;
    final app = controller(
      WebDavService(
        logger,
        client: MockClient(
          (_) async => http.Response(
            'port: 7890\n',
            200,
            headers: {'etag': '"different-version"'},
          ),
        ),
      ),
      TestRuntime(),
    );
    await app.syncMappedProfilesOnStartup();
    expect((await target.stat()).modified, before);
    expect(await paths.profileBackups.list().length, 0);
    expect(app.state.sync[profile.id]?.remoteEtag, '"different-version"');
  });

  test(
    'conditional download only when local hash still matches baseline',
    () async {
      final hash = await config.hashFile(File(profile.configPath));
      var use304 = true;
      final dav = WebDavService(
        logger,
        client: MockClient((request) async {
          expect(request.headers['If-None-Match'], use304 ? '"old"' : isNull);
          return use304
              ? http.Response('', 304)
              : http.Response('port: 7890\n', 200);
        }),
      );
      final service = ProfileSyncService(dav, config, paths.profileBackups);
      final baseline = SyncMetadata(
        localHash: hash,
        remoteEtag: '"old"',
        resourceKey: ProfileSyncService.resourceKey(account, profile),
      );
      final same = await service.prepare(account, 'pw', profile, baseline);
      expect(await service.commit(same), isFalse);
      await File(profile.configPath).writeAsString('port: 8888\n');
      use304 = false;
      expect(
        await service.commit(
          await service.prepare(account, 'pw', profile, baseline),
        ),
        isTrue,
      );
    },
  );

  test(
    'absent ETag still compares content and GET metadata describes the bytes',
    () async {
      final app = controller(
        WebDavService(
          logger,
          client: MockClient((_) async => http.Response('port: 9000\n', 200)),
        ),
        TestRuntime(),
      );
      await app.syncMappedProfilesOnStartup();
      expect(await File(profile.configPath).readAsString(), 'port: 9000\n');
      expect(app.state.sync[profile.id]?.remoteEtag, isNull);
    },
  );

  test(
    'invalid or missing remote keeps local, continues with the next profile',
    () async {
      final second = profile.copyWith(
        id: 'other',
        remotePath: 'other.yaml',
        configPath: '${profile.configPath}.other.yaml',
      );
      await File(second.configPath).writeAsString('port: 7880\n');
      final app = controller(
        WebDavService(
          logger,
          client: MockClient(
            (request) async => request.url.path.endsWith('other.yaml')
                ? http.Response('port: 9000\n', 200)
                : http.Response('port: [broken', 200),
          ),
        ),
        TestRuntime(),
      );
      app.state = app.state.copyWith(profiles: [profile, second]);
      await app.syncMappedProfilesOnStartup();
      expect(await File(profile.configPath).readAsString(), 'port: 7890\n');
      expect(await File(second.configPath).readAsString(), 'port: 9000\n');
      expect(app.syncErrors[profile.id], isNotEmpty);
      expect(app.errorMessage, isNull);
      expect(app.startupSyncMessage, contains('失败 1 个'));
      expect(app.state.sync.containsKey(profile.id), isFalse);
    },
  );

  for (final status in [401, 404, 500]) {
    test('HTTP $status preserves local content and baseline', () async {
      final app = controller(
        WebDavService(
          logger,
          client: MockClient((_) async => http.Response('error', status)),
        ),
        TestRuntime(),
      );
      await app.syncMappedProfilesOnStartup();
      expect(await File(profile.configPath).readAsString(), 'port: 7890\n');
      expect(app.state.sync, isEmpty);
      expect(app.syncStatuses[profile.id], SyncStatus.failed);
    });
  }

  test('oversize response is rejected without replacing local file', () async {
    final dav = WebDavService(
      logger,
      client: MockClient((_) async => http.Response('123456789', 200)),
    );
    await expectLater(
      dav.downloadVersion(account, 'pw', 'home.yaml', maxBytes: 8),
      throwsA(isA<Exception>()),
    );
    expect(await File(profile.configPath).readAsString(), 'port: 7890\n');
  });

  test('local changes during download prevent replacement', () async {
    final dav = WebDavService(
      logger,
      client: MockClient((_) async {
        await File(profile.configPath).writeAsString('port: 8888\n');
        return http.Response('port: 9000\n', 200);
      }),
    );
    final app = controller(dav, TestRuntime());
    await app.syncMappedProfilesOnStartup();
    expect(await File(profile.configPath).readAsString(), 'port: 8888\n');
    expect(app.syncStatuses[profile.id], SyncStatus.failed);
    expect(await paths.profileBackups.list().length, 0);
  });

  test(
    'old validators are never sent to another account or remote path',
    () async {
      final hash = await config.hashFile(File(profile.configPath));
      final baseline = SyncMetadata(
        localHash: hash,
        remoteEtag: '"same-etag"',
        resourceKey: ProfileSyncService.resourceKey(account, profile),
      );
      var requests = 0;
      final dav = WebDavService(
        logger,
        client: MockClient((request) async {
          requests++;
          expect(request.headers['If-None-Match'], isNull);
          return http.Response(
            'port: 9000\n',
            200,
            headers: {'etag': '"same-etag"'},
          );
        }),
      );
      final service = ProfileSyncService(dav, config, paths.profileBackups);
      await service.prepare(
        account.copyWith(baseUrl: 'https://other.invalid'),
        'pw',
        profile,
        baseline,
      );
      await service.prepare(
        account,
        'pw',
        profile.copyWith(remotePath: 'other.yaml'),
        baseline,
      );
      await service.prepare(
        account,
        'pw',
        profile,
        SyncMetadata(localHash: hash, remoteEtag: '"same-etag"'),
      );
      expect(requests, 3);
    },
  );

  test('mapping changed during download rejects stale result', () async {
    late AppController app;
    final dav = WebDavService(
      logger,
      client: MockClient((_) async {
        app.state = app.state.copyWith(
          profiles: [profile.copyWith(remotePath: 'new.yaml')],
        );
        return http.Response('port: 9000\n', 200);
      }),
    );
    app = controller(dav, TestRuntime());
    await app.syncMappedProfilesOnStartup();
    expect(await File(profile.configPath).readAsString(), 'port: 7890\n');
    expect(app.state.sync, isEmpty);
  });

  test('missing local file is restored without inventing a backup', () async {
    await File(profile.configPath).delete();
    final app = controller(
      WebDavService(
        logger,
        client: MockClient((_) async => http.Response('port: 9000\n', 200)),
      ),
      TestRuntime(),
    );
    await app.syncMappedProfilesOnStartup();
    expect(await File(profile.configPath).readAsString(), 'port: 9000\n');
    expect(await paths.profileBackups.list().length, 0);
  });

  test('no account or mapped file produces no startup requests', () async {
    var requests = 0;
    final dav = WebDavService(
      logger,
      client: MockClient((_) async {
        requests++;
        return http.Response('', 500);
      }),
    );
    final noAccount = controller(dav, TestRuntime());
    noAccount.state = noAccount.state.copyWith(clearWebdav: true);
    await noAccount.syncMappedProfilesOnStartup();
    final noMapping = controller(dav, TestRuntime());
    noMapping.state = noMapping.state.copyWith(
      profiles: [profile.copyWith(clearRemotePath: true)],
    );
    await noMapping.syncMappedProfilesOnStartup();
    expect(requests, 0);
    expect(noAccount.startupSyncMessage, isNull);
    expect(noMapping.startupSyncMessage, isNull);
  });

  test(
    'account changed while downloading cancels the old account result',
    () async {
      late AppController app;
      final dav = WebDavService(
        logger,
        client: MockClient((_) async {
          app.state = app.state.copyWith(
            webdav: account.copyWith(baseUrl: 'https://other.invalid'),
          );
          return http.Response('port: 9000\n', 200);
        }),
      );
      app = controller(dav, TestRuntime());
      await app.syncMappedProfilesOnStartup();
      expect(await File(profile.configPath).readAsString(), 'port: 7890\n');
      expect(app.state.sync, isEmpty);
    },
  );

  test('manual download still refuses a local and remote conflict', () async {
    final app = controller(
      WebDavService(
        logger,
        client: MockClient((request) async {
          expect(request.method, 'HEAD');
          return http.Response('', 200, headers: {'etag': '"new"'});
        }),
      ),
      TestRuntime(),
    );
    app.state = app.state.copyWith(
      sync: {
        profile.id: const SyncMetadata(
          localHash: 'older-local',
          remoteEtag: '"old"',
        ),
      },
    );
    await expectLater(
      app.downloadProfile(profile.id),
      throwsA(isA<Exception>()),
    );
    expect(await File(profile.configPath).readAsString(), 'port: 7890\n');
    expect(await paths.profileBackups.list().length, 0);
  });

  test(
    'download timeout leaves local content and success metadata untouched',
    () async {
      final dav = WebDavService(
        logger,
        downloadTimeout: const Duration(milliseconds: 20),
        client: MockClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          return http.Response('port: 9000\n', 200);
        }),
      );
      final app = controller(dav, TestRuntime());
      await app.syncMappedProfilesOnStartup();
      expect(await File(profile.configPath).readAsString(), 'port: 7890\n');
      expect(app.state.sync, isEmpty);
      expect(app.syncErrors[profile.id], contains('超时'));
    },
  );

  test('automatic commit waits for the active user operation', () async {
    final gated = GatedConfig(logger);
    config = gated;
    final downloaded = Completer<void>();
    final app = controller(
      WebDavService(
        logger,
        client: MockClient((_) async {
          downloaded.complete();
          return http.Response('port: 9000\n', 200);
        }),
      ),
      TestRuntime(),
    );
    final refreshing = app.refreshProfiles();
    await gated.entered.future;
    final syncing = app.syncMappedProfilesOnStartup();
    await downloaded.future;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(app.busy, isTrue);
    expect(await File(profile.configPath).readAsString(), 'port: 7890\n');
    gated.release.complete();
    await refreshing;
    await syncing;
    expect(await File(profile.configPath).readAsString(), 'port: 9000\n');
    expect(app.startupSyncMessage, contains('更新 1 个'));
  });

  test(
    'unknown process keeps saved record and can be recognized later',
    () async {
      final runtime = TestRuntime();
      final app = controller(WebDavService(logger), runtime);
      final managed = ManagedRuntimeState(
        pid: 1234,
        profileId: profile.id,
        corePath: r'C:\core\mihomo.exe',
        workDir: profile.workDir,
        configPath: profile.configPath,
        startedAt: DateTime.now(),
      );
      app.state = app.state.copyWith(managedRuntime: managed);
      await app.retryRuntimeDetection();
      expect(app.runtimeSnapshot.status, RuntimeStatus.unknown);
      expect(app.state.managedRuntime?.pid, 1234);
      await expectLater(app.startActive(), throwsA(isA<Exception>()));
      await expectLater(app.stopMihomo(), throwsA(isA<Exception>()));
      expect(runtime.starts + runtime.stops, 0);
      runtime.result = RuntimeRestoreStatus.restored;
      await app.retryRuntimeDetection();
      expect(app.runtimeSnapshot.status, RuntimeStatus.running);
      expect(
        (await StateStore(paths, logger).load()).managedRuntime?.creationTime,
        '123',
      );
      runtime.result = RuntimeRestoreStatus.absent;
      await app.retryRuntimeDetection();
      expect(app.state.managedRuntime, isNull);
      expect((await StateStore(paths, logger).load()).managedRuntime, isNull);
    },
    skip: !Platform.isWindows,
  );
}

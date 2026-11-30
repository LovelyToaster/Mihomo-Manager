import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:mihomo_manager/core/logging/app_logger.dart';
import 'package:mihomo_manager/core/paths/app_paths.dart';
import 'package:mihomo_manager/data/config/config_service.dart';
import 'package:mihomo_manager/data/settings_transfer/settings_bundle_service.dart';
import 'package:mihomo_manager/domain/models/models.dart';
import 'package:mihomo_manager/platform/files/atomic_file.dart';

void main() {
  final service = ConfigService(AppLogger(Directory.systemTemp));

  test('reads required Mihomo fields without serializing configuration', () {
    final snapshot = service.inspectBytes(
      r'C:\mihomo\home.yaml',
      r'C:\mihomo',
      utf8.encode('''# keep this comment
geodata-mode: true
tun:
  enable: true
geo-auto-update: false
geo-update-interval: 24
geox-url:
  geoip: https://example.invalid/geoip.dat
'''),
    );

    expect(snapshot.status, ConfigStatus.valid);
    expect(snapshot.tunEnabled, isTrue);
    expect(snapshot.geoAutoUpdate, isFalse);
    expect(snapshot.geoxUrls['geoip'], 'https://example.invalid/geoip.dat');
  });

  test('rejects malformed YAML', () {
    final snapshot = service.inspectBytes(
      'bad.yaml',
      '.',
      utf8.encode('geodata-mode: [broken'),
    );
    expect(snapshot.status, ConfigStatus.invalidYaml);
    expect(snapshot.error, isNotEmpty);
  });

  test('state JSON does not contain a WebDAV password', () {
    const state = AppState(
      webdav: WebDavAccount(
        id: 'default',
        baseUrl: 'https://dav.example.invalid',
        remoteRoot: 'mihomo',
        username: 'user',
        passwordRef: 'mihomo-manager/webdav/default',
      ),
    );
    final encoded = state.encode();
    expect(encoded, contains('passwordRef'));
    expect(encoded, isNot(contains('"password":')));
  });

  test('persists the theme mode and defaults old state to system', () {
    const state = AppState(themeMode: AppThemeMode.dark);
    final restored = AppState.fromJson(
      jsonDecode(state.encode()) as Map<String, dynamic>,
    );
    final oldState = AppState.fromJson(<String, dynamic>{'schemaVersion': 1});

    expect(restored.themeMode, AppThemeMode.dark);
    expect(oldState.themeMode, AppThemeMode.system);
  });

  test('exports and imports a portable settings bundle', () async {
    final root = await Directory.systemTemp.createTemp('mihomo-settings-');
    addTearDown(() => root.delete(recursive: true));
    final paths = AppPaths.fromRoot(Directory(p.join(root.path, 'app')));
    await paths.ensureDirectories();
    final source = Directory(p.join(root.path, 'source'));
    await source.create(recursive: true);
    final config = File(p.join(source.path, 'home.yaml'));
    await config.writeAsString('''
mode: rule
proxies: []
''');
    await File(p.join(source.path, 'relative.dat')).writeAsString('resource');

    final logger = AppLogger(paths.logs);
    final configService = ConfigService(logger);
    final service = SettingsBundleService(paths, configService, logger);
    final state = AppState(
      themeMode: AppThemeMode.dark,
      coreChannel: 'beta',
      profiles: <Profile>[
        Profile(
          id: 'source-profile',
          displayName: '家庭配置',
          configPath: config.path,
          workDir: source.path,
          remotePath: 'profiles/home.yaml',
        ),
      ],
      webdav: const WebDavAccount(
        id: 'default',
        baseUrl: 'https://dav.example.invalid',
        remoteRoot: 'mihomo',
        username: 'user',
        passwordRef: 'mihomo-manager/webdav/default',
      ),
    );

    final bundle = await service.exportBundle(state);
    addTearDown(() async {
      if (await bundle.exists()) await bundle.delete();
    });
    final imported = await service.importBundle(bundle, const AppState());

    expect(imported.importedProfiles, 1);
    expect(imported.state.themeMode, AppThemeMode.dark);
    expect(imported.state.coreChannel, 'beta');
    expect(imported.state.webdav?.baseUrl, state.webdav?.baseUrl);
    expect(imported.state.webdav?.passwordRef, state.webdav?.passwordRef);
    expect(imported.state.profiles, hasLength(1));
    expect(
      await File(imported.state.profiles.single.configPath).readAsString(),
      contains('mode: rule'),
    );
    expect(
      await File(
        p.join(imported.state.profiles.single.workDir, 'relative.dat'),
      ).readAsString(),
      'resource',
    );

    final repeated = await service.importBundle(bundle, imported.state);
    expect(repeated.importedProfiles, 0);
    expect(repeated.mergedProfiles, 1);
    expect(repeated.state.profiles, hasLength(1));
  });

  test('persists managed runtime metadata without configuration content', () {
    final startedAt = DateTime.utc(2026, 8, 12);
    final state = AppState(
      managedRuntime: ManagedRuntimeState(
        pid: 1234,
        profileId: 'home',
        corePath: r'C:\MihomoManager\core\mihomo.exe',
        workDir: r'C:\MihomoManager\runtime\home',
        configPath: r'C:\MihomoManager\runtime\home\home.yaml',
        startedAt: startedAt,
      ),
    );
    final restored = AppState.fromJson(
      jsonDecode(state.encode()) as Map<String, dynamic>,
    );

    expect(restored.managedRuntime?.pid, 1234);
    expect(restored.managedRuntime?.configPath, contains('home.yaml'));
    expect(restored.managedRuntime?.startedAt, startedAt);
  });

  test('maps Geo sources to Mihomo resource names', () async {
    final directory = await Directory.systemTemp.createTemp('mihomo-geo-');
    addTearDown(() => directory.delete(recursive: true));
    final snapshot = service.inspectBytes(
      'home.yaml',
      directory.path,
      utf8.encode('''geodata-mode: false
geox-url:
  mmdb: https://example.invalid/country.mmdb
  asn: https://example.invalid/GeoLite2-ASN.mmdb
'''),
    );

    final withFiles = await service.withGeoFiles(
      snapshot,
      directory: directory.path,
    );
    final names = withFiles.geoFiles.map((file) => file.name).toSet();

    expect(
      names,
      containsAll(<String>['country.mmdb', 'GeoLite2-ASN.mmdb', 'geosite.dat']),
    );
    expect(
      withFiles.geoFiles
          .firstWhere((file) => file.name == 'country.mmdb')
          .sourceUrl,
      'https://example.invalid/country.mmdb',
    );
  });

  test(
    'reports the actual modification time of an existing Geo file',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'mihomo-geo-time-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final geoFile = File(
        '${directory.path}${Platform.pathSeparator}geosite.dat',
      );
      await geoFile.writeAsString('geo');
      final expectedModifiedAt = (await geoFile.stat()).modified;
      final snapshot = service.inspectBytes(
        'home.yaml',
        directory.path,
        utf8.encode('geodata-mode: false\n'),
      );

      final withFiles = await service.withGeoFiles(
        snapshot,
        directory: directory.path,
      );

      expect(
        withFiles.geoFiles
            .firstWhere((file) => file.name == 'geosite.dat')
            .modifiedAt,
        expectedModifiedAt,
      );
    },
  );

  test(
    'imports configuration and relative files once into the private workspace',
    () async {
      final source = await Directory.systemTemp.createTemp(
        'mihomo-import-source-',
      );
      final workspace = await Directory.systemTemp.createTemp(
        'mihomo-import-workspace-',
      );
      addTearDown(() => source.delete(recursive: true));
      addTearDown(() => workspace.delete(recursive: true));
      final config = File('${source.path}${Platform.pathSeparator}home.yaml');
      await config.writeAsString('# keep\nport: 7890\n');
      final dependency = File(
        '${source.path}${Platform.pathSeparator}providers${Platform.pathSeparator}list.yaml',
      );
      await dependency.parent.create(recursive: true);
      await dependency.writeAsString('payload: true');

      final imported = await service.importDirectory(source.path, workspace);

      expect(imported, hasLength(1));
      expect(imported.single.workDir, workspace.path);
      expect(
        imported.single.configPath,
        '${workspace.path}${Platform.pathSeparator}home.yaml',
      );
      expect(
        await File(imported.single.configPath).readAsString(),
        '# keep\nport: 7890\n',
      );
      expect(
        await File(
          '${workspace.path}${Platform.pathSeparator}providers${Platform.pathSeparator}list.yaml',
        ).exists(),
        isTrue,
      );
      expect(await config.readAsString(), '# keep\nport: 7890\n');
    },
  );

  test(
    'replaces a target from a temporary file without changing the source content',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'mihomo-manager-atomic-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final target = File(
        '${directory.path}${Platform.pathSeparator}config.yaml',
      );
      final temporary = File('${target.path}.download.tmp');
      await target.writeAsString('old: true');
      await temporary.writeAsString('new: true');

      await AtomicFile.replace(temporary: temporary, target: target);

      expect(await target.readAsString(), 'new: true');
      expect(await temporary.exists(), isFalse);
    },
  );
}

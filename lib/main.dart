import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import 'app/app.dart';
import 'app/app_controller.dart';
import 'app/app_updates.dart';
import 'core/logging/app_logger.dart';
import 'core/paths/app_paths.dart';
import 'data/config/config_service.dart';
import 'data/mihomo_api/geo_service.dart';
import 'data/release_catalog/core_update_service.dart';
import 'data/release_catalog/app_update_service.dart';
import 'data/settings_transfer/settings_bundle_service.dart';
import 'data/state_store/state_store.dart';
import 'data/webdav/webdav_service.dart';
import 'platform/runtime/windows_runtime.dart';
import 'platform/runtime/android_runtime.dart';
import 'platform/documents/android_document_access.dart';
import 'platform/secure/android_secret_store.dart';
import 'platform/secure/credential_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final paths = await AppPaths.create();
  final logger = AppLogger(paths.logs);
  final configService = ConfigService(logger);
  final updates = AppUpdates(
    AppUpdateService(
      repository: const String.fromEnvironment('APP_RELEASE_REPOSITORY'),
      currentVersion: const String.fromEnvironment('APP_RELEASE_VERSION'),
      currentBuild: const int.fromEnvironment('APP_RELEASE_BUILD'),
      nativeVersion: const String.fromEnvironment('APP_RELEASE_NATIVE_VERSION'),
      target: Platform.isAndroid
          ? AppUpdateTarget.android
          : AppUpdateTarget.windows,
      staging: Directory(p.join(paths.staging.path, 'app-updates')),
    ),
  );
  final controller = AppController(
    paths: paths,
    logger: logger,
    stateStore: StateStore(paths, logger),
    configService: configService,
    geoService: GeoService(logger),
    webDav: WebDavService(logger),
    coreService: CoreUpdateService(paths, logger),
    settingsBundleService: SettingsBundleService(paths, configService, logger),
    credentials: Platform.isWindows
        ? CredentialStore()
        : const AndroidSecretStore(),
    runtime: Platform.isWindows
        ? WindowsRuntime(logger)
        : AndroidRuntime(logger),
    documentAccess: Platform.isAndroid ? const AndroidDocumentAccess() : null,
  );
  runApp(
    ProviderScope(
      overrides: <Override>[
        appControllerProvider.overrideWith((ref) => controller),
        appUpdatesProvider.overrideWith((ref) => updates),
      ],
      child: const MihomoManagerApp(),
    ),
  );
  unawaited(
    controller.initialize().then((_) => updates.check(automatic: true)),
  );
}

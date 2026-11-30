import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app/app.dart';
import 'app/app_controller.dart';
import 'core/logging/app_logger.dart';
import 'core/paths/app_paths.dart';
import 'data/config/config_service.dart';
import 'data/mihomo_api/geo_service.dart';
import 'data/release_catalog/core_update_service.dart';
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
      ],
      child: const MihomoManagerApp(),
    ),
  );
  unawaited(controller.initialize());
}

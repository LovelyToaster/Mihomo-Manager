import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mihomo_manager/app/app.dart';
import 'package:mihomo_manager/app/app_controller.dart';
import 'package:mihomo_manager/app/pages/settings_page.dart';
import 'package:mihomo_manager/app/pages/webdav_page.dart';
import 'package:mihomo_manager/core/logging/app_logger.dart';
import 'package:mihomo_manager/core/paths/app_paths.dart';
import 'package:mihomo_manager/data/config/config_service.dart';
import 'package:mihomo_manager/data/mihomo_api/geo_service.dart';
import 'package:mihomo_manager/data/release_catalog/core_update_service.dart';
import 'package:mihomo_manager/data/settings_transfer/settings_bundle_service.dart';
import 'package:mihomo_manager/data/state_store/state_store.dart';
import 'package:mihomo_manager/data/webdav/webdav_service.dart';
import 'package:mihomo_manager/domain/models/models.dart';

import 'sync_runtime_test.dart' show TestRuntime, TestSecrets;

final _profile = Profile(
  id: 'home',
  displayName: '家庭配置',
  workDir: 'workspace/profiles/home',
  configPath: 'workspace/profiles/home/${'很长的路径'.padRight(180, 'a')}.yaml',
  remotePath: 'home.yaml',
);

class _UiController extends AppController {
  _UiController(
    AppPaths paths,
    AppLogger logger,
    ConfigService config,
    http.Client client,
  ) : super(
        paths: paths,
        logger: logger,
        stateStore: StateStore(paths, logger),
        configService: config,
        geoService: GeoService(logger, client: client),
        webDav: WebDavService(logger, client: client),
        coreService: CoreUpdateService(paths, logger, client: client),
        settingsBundleService: SettingsBundleService(paths, config, logger),
        credentials: TestSecrets(),
        runtime: TestRuntime(),
      );

  int pulls = 0;
  int coreChecks = 0;

  @override
  Future<void> startActive() async {
    runtimeSnapshot = const RuntimeSnapshot(status: RuntimeStatus.running);
    notifyListeners();
  }

  @override
  Future<void> stopMihomo() async {
    runtimeSnapshot = const RuntimeSnapshot(status: RuntimeStatus.stopped);
    notifyListeners();
  }

  @override
  Future<void> checkCoreUpdates({bool silent = false}) async {
    coreChecks++;
  }

  @override
  Future<void> downloadProfile(String profileId) async {
    pulls++;
    syncStatuses[profileId] = SyncStatus.conflict;
    errorMessage = '检测到 WebDAV 冲突';
    notifyListeners();
  }

  @override
  Future<void> setThemeMode(AppThemeMode value) async {
    state = state.copyWith(themeMode: value);
    notifyListeners();
  }
}

Future<_UiController> _pumpManager(
  WidgetTester tester, {
  required double width,
  double scale = 1,
  String? startupSyncMessage,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 800);
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(() {
    tester.view.resetDevicePixelRatio();
    tester.view.resetPhysicalSize();
    tester.platformDispatcher.clearTextScaleFactorTestValue();
  });

  final paths = AppPaths.fromRoot(Directory('test-fixture'));
  final logger = AppLogger(paths.logs);
  final client = MockClient((_) async => http.Response('', 404));
  addTearDown(client.close);
  final controller = _UiController(paths, logger, ConfigService(logger), client)
    ..state = AppState(activeProfileId: _profile.id, profiles: [_profile])
    ..startupSyncMessage = startupSyncMessage
    ..initialized = true;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appControllerProvider.overrideWith((_) => controller)],
      child: const MihomoManagerApp(),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = FontLoader('Noto Sans SC')
      ..addFont(rootBundle.load('assets/fonts/NotoSansSC-Variable.ttf'));
    await font.load();
  });

  testWidgets(
    'Android 窄屏管理子页支持返回，跨断点保留 WebDAV 草稿与页面',
    (tester) async {
      await _pumpManager(tester, width: 360);
      final bottom = find.byType(NavigationBar);
      expect(bottom, findsOneWidget);
      await tester.tap(find.descendant(of: bottom, matching: find.text('管理')));
      await tester.pumpAndSettle();
      expect(find.text('内核'), findsNothing);
      await tester.tap(find.widgetWithText(ListTile, 'WebDAV'));
      await tester.pumpAndSettle();

      final fields = find.descendant(
        of: find.byType(WebDavPage),
        matching: find.byType(TextField),
      );
      final server = fields.first;
      await tester.enterText(server, 'https://draft.invalid');
      for (final width in [599.0, 600.0, 999.0, 1000.0, 360.0]) {
        tester.view.physicalSize = Size(width, 800);
        await tester.pumpAndSettle();
        expect(
          find.byType(NavigationBar),
          width < 600 ? findsOneWidget : findsNothing,
        );
        if (width >= 600) {
          expect(
            tester.widget<NavigationRail>(find.byType(NavigationRail)).extended,
            width >= 1000,
          );
        }
        expect(find.text('WebDAV 同步'), findsOneWidget);
        expect(
          tester.widget<TextField>(server).controller?.text,
          'https://draft.invalid',
        );
        expect(tester.takeException(), isNull);
      }

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.widgetWithText(ListTile, 'WebDAV'), findsOneWidget);
      await tester.tap(find.widgetWithText(ListTile, 'WebDAV'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(server).controller?.text,
        'https://draft.invalid',
      );
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'Windows 概览启停回调和独立内核入口可用',
    (tester) async {
      final controller = await _pumpManager(tester, width: 1280);
      expect(find.text('家庭配置'), findsOneWidget);
      await tester.tap(find.text('启动'));
      await tester.pumpAndSettle();
      expect(controller.runtimeSnapshot.status, RuntimeStatus.running);
      await tester.tap(find.text('停止'));
      await tester.pumpAndSettle();
      expect(controller.runtimeSnapshot.status, RuntimeStatus.stopped);
      await tester.tap(find.text('内核'));
      await tester.pumpAndSettle();
      expect(find.text('Mihomo 内核'), findsOneWidget);
      expect(controller.coreChecks, 1);
    },
    variant: TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets(
    '360dp 和双倍文字下拉取会确认，冲突留在原配置卡',
    (tester) async {
      const syncMessage = '启动同步：更新 0 个，无变化 12 个，失败 0 个。';
      final controller = await _pumpManager(
        tester,
        width: 360,
        scale: 2,
        startupSyncMessage: syncMessage,
      );
      expect(find.text(syncMessage), findsOneWidget);
      expect(tester.takeException(), isNull);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await controller.setThemeMode(AppThemeMode.dark);
      for (final size in const [Size(375, 800), Size(800, 375)]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        final sync = find.text(syncMessage);
        expect(sync, findsOneWidget);
        final context = tester.element(sync);
        expect(Theme.of(context).brightness, Brightness.dark);
        expect(tester.widget<Text>(sync).style?.fontFamily, 'Noto Sans SC');
        expect(tester.takeException(), isNull);
      }
      tester.view.physicalSize = const Size(360, 800);
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.text('配置'),
        ),
      );
      await tester.pumpAndSettle();
      final action = find.text('从 WebDAV 拉取');
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(controller.pulls, 0);

      await tester.tap(action);
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认拉取'));
      await tester.pumpAndSettle();
      expect(controller.pulls, 1);
      expect(find.text('检测到 WebDAV 冲突'), findsOneWidget);
      expect(find.text('存在冲突'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'Windows 设置同步标题栏主题，键盘焦点留在可见页面',
    (tester) async {
      const channel = MethodChannel('mihomo_manager/window');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final titleBarThemes = <List<Object?>>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'setTheme');
        titleBarThemes.add((call.arguments as List).cast<Object?>());
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await _pumpManager(tester, width: 1280);
      await tester.tap(find.text('设置').first);
      await tester.pumpAndSettle();
      final settings = find.byType(SettingsPage);
      await tester.tap(
        find.descendant(of: settings, matching: find.text('深色')),
      );
      await tester.pumpAndSettle();
      expect(Theme.of(tester.element(settings)).brightness, Brightness.dark);
      await tester.tap(
        find.descendant(of: settings, matching: find.text('浅色')),
      );
      await tester.pumpAndSettle();
      expect(Theme.of(tester.element(settings)).brightness, Brightness.light);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.tap(
        find.descendant(of: settings, matching: find.text('跟随系统')),
      );
      await tester.pumpAndSettle();
      expect(Theme.of(tester.element(settings)).brightness, Brightness.dark);
      expect(titleBarThemes.map((args) => args.first), [
        false,
        true,
        false,
        true,
      ]);
      final theme = Theme.of(tester.element(settings));
      expect(titleBarThemes.last, [
        true,
        theme.navigationRailTheme.backgroundColor!.toARGB32() & 0xffffff,
        theme.colorScheme.onSurface.toARGB32() & 0xffffff,
      ]);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      final focusedContext = FocusManager.instance.primaryFocus?.context;
      expect(focusedContext, isNotNull);
      expect(
        focusedContext!.findAncestorWidgetOfExactType<WebDavPage>(),
        isNull,
      );
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant({TargetPlatform.windows}),
  );
}

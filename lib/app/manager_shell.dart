import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/models.dart';
import 'app_controller.dart';
import 'app_theme.dart';
import 'app_updates.dart';
import 'pages/core_page.dart';
import 'pages/dashboard_page.dart';
import 'pages/geo_page.dart';
import 'pages/profiles_page.dart';
import 'pages/settings_page.dart';
import 'pages/webdav_page.dart';
import 'widgets/manager_components.dart';

enum _Destination {
  overview('概览', Icons.dashboard_outlined, Icons.dashboard),
  profiles('配置', Icons.description_outlined, Icons.description),
  management(
    '管理',
    Icons.dashboard_customize_outlined,
    Icons.dashboard_customize,
  ),
  geo('Geo', Icons.public_outlined, Icons.public),
  webdav('WebDAV', Icons.cloud_sync_outlined, Icons.cloud_sync),
  core('内核', Icons.memory_outlined, Icons.memory),
  settings('设置', Icons.settings_outlined, Icons.settings);

  const _Destination(this.label, this.icon, this.selectedIcon);
  final String label;
  final IconData icon;
  final IconData selectedIcon;

  bool get isManaged => this == geo || this == webdav || this == core;
}

class ManagerShell extends ConsumerStatefulWidget {
  const ManagerShell({super.key});

  @override
  ConsumerState<ManagerShell> createState() => _ManagerShellState();
}

class _ManagerShellState extends ConsumerState<ManagerShell>
    with WidgetsBindingObserver {
  _Destination destination = _Destination.overview;

  final _scrollControllers = {
    for (final item in _Destination.values) item: ScrollController(),
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final controller in _scrollControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(ref.read(appControllerProvider).retryRuntimeDetection());
    }
  }

  void _navigate(_Destination value) {
    if (value == destination) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => destination = value);
    if (value == _Destination.core) {
      final controller = ref.read(appControllerProvider);
      if (!controller.busy) unawaited(_checkCore(controller));
    }
  }

  Future<void> _checkCore(AppController controller) async {
    try {
      await controller.checkCoreUpdates();
    } catch (_) {
      // 控制器已将检查失败发布给界面。
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    ref.listen(
      appControllerProvider.select((value) => value.operationMessage),
      (previous, message) {
        if (message != null) showManagerMessage(context, message);
      },
    );
    ref.listen(
      appUpdatesProvider.select((value) => value?.available?.version),
      (_, version) {
        if (version == null ||
            !controller.initialized ||
            destination == _Destination.settings) {
          return;
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('发现应用新版本 $version'),
            action: SnackBarAction(
              label: '查看',
              onPressed: () => _navigate(_Destination.settings),
            ),
          ),
        );
      },
    );
    if (!controller.initialized) {
      return const Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(semanticsLabel: '正在加载'),
              SizedBox(height: 20),
              Text('正在加载'),
            ],
          ),
        ),
      );
    }

    final includeCore = defaultTargetPlatform != TargetPlatform.android;
    final managed = [
      _Destination.geo,
      _Destination.webdav,
      if (includeCore) _Destination.core,
    ];
    const bottom = [
      _Destination.overview,
      _Destination.profiles,
      _Destination.management,
      _Destination.settings,
    ];
    final rail = [
      _Destination.overview,
      _Destination.profiles,
      ...managed,
      _Destination.settings,
    ];
    final pages = <_Destination, Widget>{
      _Destination.overview: DashboardPage(
        onProfiles: () => _navigate(_Destination.profiles),
      ),
      _Destination.profiles: const ProfilesPage(),
      _Destination.management: _ManagementPage(
        destinations: managed,
        onSelect: _navigate,
      ),
      _Destination.geo: const GeoPage(),
      _Destination.webdav: const WebDavPage(),
      if (includeCore) _Destination.core: const CorePage(),
      _Destination.settings: const SettingsPage(),
    };

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 600;
        final extended = constraints.maxWidth >= 1000;
        final showManageBack = compact && destination.isManaged;
        final showAppBar =
            compact &&
            (showManageBack || defaultTargetPlatform != TargetPlatform.windows);
        final visible = !compact && destination == _Destination.management
            ? managed.first
            : destination;
        return PopScope(
          canPop: !showManageBack,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && showManageBack) _navigate(_Destination.management);
          },
          child: Scaffold(
            appBar: showAppBar
                ? AppBar(
                    leading: showManageBack
                        ? BackButton(
                            onPressed: () => _navigate(_Destination.management),
                          )
                        : null,
                    title: Text(
                      showManageBack ? '管理' : 'Mihomo Manager',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    actions: [
                      _RuntimeIndicator(controller: controller, compact: true),
                    ],
                  )
                : null,
            bottomNavigationBar: compact
                ? NavigationBar(
                    selectedIndex: bottom.indexOf(
                      destination.isManaged
                          ? _Destination.management
                          : destination,
                    ),
                    labelBehavior:
                        NavigationDestinationLabelBehavior.alwaysShow,
                    onDestinationSelected: (index) => _navigate(bottom[index]),
                    destinations: [
                      for (final item in bottom)
                        NavigationDestination(
                          icon: Icon(item.icon),
                          selectedIcon: Icon(item.selectedIcon),
                          label: item.label,
                        ),
                    ],
                  )
                : null,
            body: SafeArea(
              bottom: !compact,
              child: Row(
                children: [
                  if (!compact)
                    NavigationRail(
                      extended: extended,
                      minExtendedWidth: 188,
                      scrollable: true,
                      leading: constraints.maxHeight >= 350
                          ? _RailBrand(extended: extended)
                          : null,
                      selectedIndex: rail.indexOf(visible),
                      labelType: extended
                          ? null
                          : NavigationRailLabelType.selected,
                      onDestinationSelected: (index) => _navigate(rail[index]),
                      destinations: [
                        for (final item in rail)
                          NavigationRailDestination(
                            icon: Tooltip(
                              message: item.label,
                              child: Icon(item.icon),
                            ),
                            selectedIcon: Icon(item.selectedIcon),
                            label: Text(item.label),
                          ),
                      ],
                    ),
                  // 固定页面树位置，使尺寸切换保留滚动与表单编辑状态。
                  Expanded(
                    key: const ValueKey('manager-content'),
                    child: Column(
                      children: [
                        if (controller.statusIsBusy ||
                            controller.syncingOnStartup)
                          const LinearProgressIndicator(semanticsLabel: '正在处理'),
                        if (controller.errorMessage case final String message)
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: constraints.maxHeight / 3,
                            ),
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                              child: ClipRRect(
                                borderRadius: managerCornerRadius,
                                child: MaterialBanner(
                                  content: Text(message),
                                  leading: Icon(
                                    Icons.error_outline,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.onErrorContainer,
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: controller.clearError,
                                      child: const Text('关闭'),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        Expanded(
                          child: ManagerPageHeader(
                            status: showAppBar
                                ? null
                                : _RuntimeIndicator(
                                    controller: controller,
                                    compact: false,
                                  ),
                            child: IndexedStack(
                              index: pages.keys.toList().indexOf(visible),
                              sizing: StackFit.expand,
                              children: [
                                for (final MapEntry(:key, :value)
                                    in pages.entries)
                                  ExcludeFocus(
                                    key: ValueKey(key),
                                    excluding: key != visible,
                                    child: PrimaryScrollController(
                                      controller: _scrollControllers[key]!,
                                      child: value,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _RailBrand extends StatelessWidget {
  const _RailBrand({required this.extended});

  final bool extended;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 22),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: managerCornerRadius,
          child: Image.asset('assets/app_icon.png', width: 34, height: 34),
        ),
        if (extended) ...[
          const SizedBox(width: 10),
          Text(
            'Mihomo',
            maxLines: 1,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ],
      ],
    ),
  );
}

class _ManagementPage extends StatelessWidget {
  const _ManagementPage({required this.destinations, required this.onSelect});

  final List<_Destination> destinations;
  final ValueChanged<_Destination> onSelect;

  @override
  Widget build(BuildContext context) => ManagerPage(
    title: '管理',
    children: [
      Card(
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            for (final (index, item) in destinations.indexed) ...[
              if (index > 0)
                const Divider(height: 1, indent: 16, endIndent: 16),
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                leading: SectionIcon(icon: item.icon),
                title: Text(item.label),
                subtitle: switch (item) {
                  _Destination.geo => const Text('查看和下载地理数据'),
                  _Destination.webdav => const Text('连接服务器并同步 YAML 配置'),
                  _Destination.core => const Text('查看版本和可用更新'),
                  _ => null,
                },
                trailing: const Icon(Icons.chevron_right),
                onTap: () => onSelect(item),
              ),
            ],
          ],
        ),
      ),
    ],
  );
}

class _RuntimeIndicator extends StatelessWidget {
  const _RuntimeIndicator({required this.controller, required this.compact});

  final AppController controller;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (icon, color) = switch ((
      controller.errorMessage != null,
      controller.runtimeSnapshot.status,
      controller.isCoreUpdateAvailable,
    )) {
      (true, _, _) ||
      (_, RuntimeStatus.failed, _) => (Icons.error_outline, colors.error),
      (_, _, true) => (Icons.system_update_outlined, colors.primary),
      (_, RuntimeStatus.running, _) => (
        Icons.check_circle_outline,
        colors.tertiary,
      ),
      _ => (Icons.info_outline, colors.onSurfaceVariant),
    };
    return Tooltip(
      message: controller.statusText,
      child: compact
          ? Padding(
              padding: const EdgeInsetsDirectional.only(end: 16),
              child: Icon(icon, color: color),
            )
          : DecoratedBox(
              decoration: ShapeDecoration(
                color: colors.surfaceContainerLow,
                shape: managerShape.copyWith(
                  side: BorderSide(color: colors.outlineVariant),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 17, color: color),
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 220),
                      child: Text(
                        controller.statusText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(
                          context,
                        ).textTheme.labelMedium?.copyWith(color: color),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

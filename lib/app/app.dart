import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/models/models.dart';
import 'app_controller.dart';
import 'app_theme.dart';
import 'manager_shell.dart';

class MihomoManagerApp extends ConsumerWidget {
  const MihomoManagerApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    final light = buildManagerTheme(Brightness.light);
    final dark = buildManagerTheme(Brightness.dark);
    return MaterialApp(
      title: 'Mihomo Manager',
      debugShowCheckedModeBanner: false,
      theme: light,
      darkTheme: dark,
      themeMode: switch (controller.state.themeMode) {
        AppThemeMode.system => ThemeMode.system,
        AppThemeMode.light => ThemeMode.light,
        AppThemeMode.dark => ThemeMode.dark,
      },
      builder: defaultTargetPlatform == TargetPlatform.windows
          ? (context, child) => _WindowsFrameTheme(
              colors: Theme.of(context).brightness == Brightness.dark
                  ? dark.colorScheme
                  : light.colorScheme,
              child: child!,
            )
          : null,
      home: const ManagerShell(),
    );
  }
}

class _WindowsFrameTheme extends StatefulWidget {
  const _WindowsFrameTheme({required this.colors, required this.child});

  final ColorScheme colors;
  final Widget child;

  @override
  State<_WindowsFrameTheme> createState() => _WindowsFrameThemeState();
}

class _WindowsFrameThemeState extends State<_WindowsFrameTheme> {
  static const _channel = MethodChannel('mihomo_manager/window');

  @override
  void initState() {
    super.initState();
    unawaited(_applyTheme());
  }

  @override
  void didUpdateWidget(_WindowsFrameTheme oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.colors != widget.colors) unawaited(_applyTheme());
  }

  Future<void> _applyTheme() async {
    final colors = widget.colors;
    try {
      await _channel.invokeMethod<void>('setTheme', [
        colors.brightness == Brightness.dark,
        colors.surfaceContainerHigh.toARGB32() & 0xffffff,
        colors.onSurface.toARGB32() & 0xffffff,
      ]);
    } on MissingPluginException {
      // 未注册 Windows runner 的环境仍可正常使用 Flutter 主题。
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

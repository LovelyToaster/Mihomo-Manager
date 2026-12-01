import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models/models.dart';
import '../app_controller.dart';
import '../widgets/manager_components.dart';
import 'app_update_card.dart';

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    return ManagerPage(
      title: '设置',
      children: <Widget>[
        if (defaultTargetPlatform != TargetPlatform.android)
          SectionCard(
            title: '核心路径',
            icon: Icons.folder_special_outlined,
            children: <Widget>[
              DetailRow(
                label: '当前路径',
                value: controller.state.corePath ?? '未设置',
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  onPressed: controller.busy
                      ? null
                      : () => runManagerAction(
                          context,
                          controller.chooseCorePath,
                        ),
                  icon: const Icon(Icons.folder_open),
                  label: const Text('选择 mihomo.exe'),
                ),
              ),
            ],
          ),
        if (defaultTargetPlatform != TargetPlatform.android)
          const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, constraints) {
            final wide =
                constraints.maxWidth >= 740 &&
                MediaQuery.textScalerOf(context).scale(14) < 21;
            return Flex(
              direction: wide ? Axis.horizontal : Axis.vertical,
              crossAxisAlignment: wide
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.stretch,
              spacing: 16,
              children: [
                Flexible(
                  flex: wide ? 1 : 0,
                  child: SectionCard(
                    title: '外观',
                    icon: Icons.brightness_6_outlined,
                    children: <Widget>[
                      RadioGroup<AppThemeMode>(
                        groupValue: controller.state.themeMode,
                        onChanged: (value) {
                          if (value != null && !controller.busy) {
                            unawaited(
                              runManagerAction(
                                context,
                                () => controller.setThemeMode(value),
                              ),
                            );
                          }
                        },
                        child: Column(
                          children: [
                            for (final mode in AppThemeMode.values)
                              RadioListTile<AppThemeMode>(
                                value: mode,
                                enabled: !controller.busy,
                                title: Text(mode.label),
                                contentPadding: EdgeInsets.zero,
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  flex: wide ? 1 : 0,
                  child: SectionCard(
                    title: '设置迁移',
                    icon: Icons.import_export_outlined,
                    children: <Widget>[
                      const Text(
                        '导出配置、相对资源和可迁移设置，方便在另一台设备快速恢复。'
                        'WebDAV 密码、运行状态和核心文件不会包含在备份中。'
                        'YAML 可能包含节点凭据，请妥善保管导出文件。',
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: <Widget>[
                          FilledButton.icon(
                            onPressed: controller.statusIsBusy
                                ? null
                                : () => runManagerAction(
                                    context,
                                    controller.exportSettings,
                                  ),
                            icon: const Icon(Icons.file_upload_outlined),
                            label: const Text('导出全部设置'),
                          ),
                          OutlinedButton.icon(
                            onPressed: controller.statusIsBusy
                                ? null
                                : () => _confirmSettingsImport(
                                    context,
                                    controller,
                                  ),
                            icon: const Icon(Icons.file_download_outlined),
                            label: const Text('导入设置备份'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 14),
        SectionCard(
          title: '应用数据目录',
          icon: Icons.folder_outlined,
          children: <Widget>[SelectableText(controller.paths.root.path)],
        ),
        const SizedBox(height: 16),
        const AppUpdateCard(),
      ],
    );
  }
}

Future<void> _confirmSettingsImport(
  BuildContext context,
  AppController controller,
) async {
  final needsStop = controller.isRunning;
  if (needsStop) {
    final confirmed = await confirmManagerAction(
      context,
      title: '停止 Mihomo 后导入？',
      message: '当前 Mihomo 正在运行。导入设置前需要先停止 Mihomo。',
      confirmLabel: '停止并继续',
    );
    if (!confirmed || !context.mounted) return;
  }
  await runManagerAction(context, () async {
    if (needsStop) await controller.stopMihomo();
    if (context.mounted) await controller.importSettings();
  });
}

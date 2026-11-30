import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_controller.dart';
import '../widgets/manager_components.dart';

class CorePage extends ConsumerWidget {
  const CorePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    final release = controller.latestRelease;
    return ManagerPage(
      title: 'Mihomo 内核',
      actions: <Widget>[
        OutlinedButton.icon(
          onPressed: controller.busy || controller.checkingCore
              ? null
              : () => runManagerAction(context, controller.checkCoreUpdates),
          icon: const Icon(Icons.search),
          label: const Text('检查更新'),
        ),
        FilledButton.icon(
          onPressed:
              release == null ||
                  controller.busy ||
                  controller.checkingCore ||
                  controller.isLatestCoreInstalled
              ? null
              : () => _confirmCoreInstall(context, controller),
          icon: const Icon(Icons.system_update_alt),
          label: Text(controller.isLatestCoreInstalled ? '已是当前版本' : '下载并安装'),
        ),
      ],
      children: <Widget>[
        SectionCard(
          title: '当前核心',
          icon: Icons.memory_outlined,
          children: <Widget>[
            DetailRow(label: '路径', value: controller.state.corePath ?? '未设置'),
            DetailRow(
              label: '运行版本',
              value: controller.state.coreVersion ?? '未安装',
            ),
          ],
        ),
        const SizedBox(height: 14),
        SectionCard(
          title: '官方发布版本',
          icon: Icons.cloud_download_outlined,
          children: release == null
              ? <Widget>[
                  if (controller.checkingCore)
                    const LinearProgressIndicator(semanticsLabel: '正在检查核心更新'),
                  Text(controller.checkingCore ? '正在检查更新…' : '尚无可显示的版本。'),
                ]
              : <Widget>[
                  DetailRow(label: '版本', value: release.tag),
                  if (controller.isLatestCoreInstalled)
                    const DetailRow(label: '状态', value: '当前已是此版本'),
                  DetailRow(label: '资源', value: release.archiveName),
                  DetailRow(
                    label: '大小',
                    value:
                        '${(release.size / 1024 / 1024).toStringAsFixed(1)} MB',
                  ),
                  DetailRow(
                    label: '校验',
                    value: release.hasChecksum
                        ? '已找到 SHA-256 来源'
                        : '没有校验摘要，禁止安装',
                  ),
                ],
        ),
      ],
    );
  }
}

Future<void> _confirmCoreInstall(
  BuildContext context,
  AppController controller,
) async {
  final release = controller.latestRelease;
  if (release == null) return;
  final confirmed = await confirmManagerAction(
    context,
    title: '安装 Mihomo ${release.tag}？',
    message: '安装前会下载并校验核心，运行中的 Mihomo 会被停止。启动失败时会恢复旧核心。',
    confirmLabel: '确认安装',
  );
  if (confirmed && context.mounted) {
    await runManagerAction(context, controller.installLatestCore);
  }
}

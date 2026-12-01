import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_controller.dart';
import '../app_updates.dart';
import '../widgets/manager_components.dart';

class AppUpdateCard extends ConsumerWidget {
  const AppUpdateCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final updates = ref.watch(appUpdatesProvider);
    final operations = ref.watch(appControllerProvider);
    final release = updates?.available;
    if (updates == null) return const SizedBox.shrink();
    return SectionCard(
      title: '关于与更新',
      icon: Icons.system_update_alt,
      children: [
        DetailRow(
          label: '应用版本',
          value: updates.service.installedVersion.isEmpty
              ? '本地开发构建'
              : updates.service.installedVersion,
        ),
        if (!updates.service.configured)
          const Text('此构建未配置正式应用更新源。')
        else ...[
          if (release != null) DetailRow(label: '可用版本', value: release.version),
          if (release != null && release.notes.trim().isNotEmpty)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('更新说明'),
              children: [
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: SelectableText(release.notes),
                ),
              ],
            ),
          if (updates.downloading && release != null)
            LinearProgressIndicator(
              semanticsLabel: '正在下载新版本',
              value: updates.receivedBytes / release.size,
            )
          else if (updates.busy)
            const LinearProgressIndicator(semanticsLabel: '正在处理应用更新'),
          if (updates.message case final String message)
            Semantics(liveRegion: true, child: Text(message)),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: updates.busy ? null : () => updates.check(),
                icon: const Icon(Icons.refresh),
                label: const Text('检查应用更新'),
              ),
              if (updates.downloading)
                TextButton(
                  onPressed: updates.cancelDownload,
                  child: const Text('取消下载'),
                )
              else if (release != null && updates.downloaded == null)
                FilledButton.icon(
                  onPressed: updates.busy ? null : updates.download,
                  icon: const Icon(Icons.download),
                  label: const Text('下载更新'),
                )
              else if (updates.downloaded != null)
                FilledButton.icon(
                  onPressed:
                      updates.busy ||
                          operations.statusIsBusy ||
                          operations.syncingOnStartup
                      ? null
                      : () async {
                          final accepted = await confirmManagerAction(
                            context,
                            title: '安装新版本？',
                            message:
                                '将打开系统安装器。安装时应用会关闭，正在运行的 Android VPN 可能中断。',
                            confirmLabel: '打开安装器',
                          );
                          if (accepted &&
                              context.mounted &&
                              !operations.statusIsBusy &&
                              !operations.syncingOnStartup) {
                            await updates.install();
                          }
                        },
                  icon: const Icon(Icons.install_desktop),
                  label: const Text('安装更新'),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

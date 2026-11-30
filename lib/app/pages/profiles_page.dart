import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../domain/models/models.dart';
import '../app_controller.dart';
import '../widgets/manager_components.dart';

class ProfilesPage extends ConsumerWidget {
  const ProfilesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    return ManagerPage(
      title: '配置档案',
      actions: <Widget>[
        OutlinedButton.icon(
          onPressed: controller.busy
              ? null
              : () =>
                    runManagerAction(context, controller.chooseConfigDirectory),
          icon: const Icon(Icons.folder_open),
          label: const Text('读取目录'),
        ),
        FilledButton.icon(
          onPressed: controller.busy
              ? null
              : () => runManagerAction(context, controller.chooseConfigFile),
          icon: const Icon(Icons.add),
          label: const Text('添加文件'),
        ),
      ],
      children: controller.profiles.isEmpty
          ? <Widget>[
              EmptyCard(
                icon: Icons.description_outlined,
                title: '还没有配置档案',
                message: '选择一个包含 .yaml 或 .yml 的目录，或直接添加配置文件。',
              ),
            ]
          : controller.profiles
                .map(
                  (profile) => Padding(
                    key: ValueKey(profile.id),
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _ProfileCard(profile: profile),
                  ),
                )
                .toList(),
    );
  }
}

class _ProfileCard extends ConsumerStatefulWidget {
  const _ProfileCard({required this.profile});

  final Profile profile;

  @override
  ConsumerState<_ProfileCard> createState() => _ProfileCardState();
}

class _ProfileCardState extends ConsumerState<_ProfileCard> {
  late final TextEditingController remotePath;

  @override
  void initState() {
    super.initState();
    remotePath = TextEditingController(text: widget.profile.remotePath ?? '');
  }

  @override
  void dispose() {
    remotePath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final snapshot = controller.snapshots[widget.profile.id];
    final isActive = controller.state.activeProfileId == widget.profile.id;
    final running =
        controller.runtimeSnapshot.profileId == widget.profile.id &&
        controller.isRunning;
    final sync = controller.syncStatuses[widget.profile.id];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text(
                  widget.profile.displayName,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                if (isActive)
                  StatusLabel(
                    label: running ? '运行中' : '当前配置',
                    icon: running
                        ? Icons.play_circle_outline
                        : Icons.check_circle_outline,
                  ),
                StatusLabel(
                  label: snapshot?.status.label ?? '未读取',
                  icon: snapshot?.isValid == true
                      ? Icons.check
                      : Icons.info_outline,
                  error: snapshot != null && !snapshot.isValid,
                ),
              ],
            ),
            const SizedBox(height: 10),
            SelectableText(
              widget.profile.configPath,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            DetailRow(label: '工作目录', value: widget.profile.workDir),
            DetailRow(label: 'Geo 模式', value: snapshot?.geodataMode ?? '未设置'),
            DetailRow(
              label: 'TUN',
              value: snapshot?.tunEnabled == true ? '已启用' : '未启用',
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                if (running)
                  StopMihomoButton(
                    onPressed: controller.busy
                        ? null
                        : () =>
                              runManagerAction(context, controller.stopMihomo),
                  )
                else
                  FilledButton.icon(
                    onPressed: controller.busy
                        ? null
                        : () => runManagerAction(
                            context,
                            () => controller.switchProfile(widget.profile.id),
                          ),
                    icon: const Icon(Icons.play_arrow),
                    label: Text(isActive ? '启动' : '切换并启动'),
                  ),
                TextButton.icon(
                  onPressed: controller.busy
                      ? null
                      : () => runManagerAction(
                          context,
                          () => controller.removeProfile(widget.profile.id),
                        ),
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('移除'),
                ),
              ],
            ),
            const Divider(height: 28),
            Text('WebDAV 同步', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            TextField(
              controller: remotePath,
              decoration: const InputDecoration(
                labelText: '远端 YAML 路径',
                hintText: '例如 profiles/home.yaml',
              ),
            ),
            if (sync != null) ...[
              const SizedBox(height: 10),
              StatusLabel(
                label: sync.label,
                icon: sync == SyncStatus.conflict
                    ? Icons.warning_amber
                    : Icons.sync,
                error: sync == SyncStatus.conflict,
              ),
            ],
            if (sync == SyncStatus.conflict)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('本地和远端均有变更，上传与覆盖均已暂停。请先在本地或 WebDAV 核对版本。'),
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: controller.busy
                      ? null
                      : () => runManagerAction(
                          context,
                          () => controller.setRemotePath(
                            widget.profile.id,
                            remotePath.text,
                          ),
                        ),
                  icon: const Icon(Icons.save_outlined),
                  label: const Text('保存映射'),
                ),
                OutlinedButton.icon(
                  onPressed: controller.busy
                      ? null
                      : () => runManagerAction(context, () async {
                          final result = await controller.checkSync(
                            widget.profile.id,
                          );
                          if (context.mounted) {
                            showManagerMessage(context, result.status.label);
                          }
                        }),
                  icon: const Icon(Icons.compare_arrows),
                  label: const Text('检查同步'),
                ),
                OutlinedButton.icon(
                  onPressed: controller.busy
                      ? null
                      : () => _confirmProfileDownload(
                          context,
                          controller,
                          widget.profile,
                        ),
                  icon: const Icon(Icons.download_outlined),
                  label: const Text('从 WebDAV 拉取'),
                ),
                OutlinedButton.icon(
                  onPressed: controller.busy
                      ? null
                      : () => runManagerAction(
                          context,
                          () => controller.uploadProfile(widget.profile.id),
                        ),
                  icon: const Icon(Icons.upload_outlined),
                  label: const Text('上传到 WebDAV'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> _confirmProfileDownload(
  BuildContext context,
  AppController controller,
  Profile profile,
) async {
  final confirmed = await confirmManagerAction(
    context,
    title: '从 WebDAV 覆盖“${profile.displayName}”？',
    message: '远端 YAML 会先下载并校验，再备份和替换本地文件。正在运行的 Mihomo 不会自动重启。',
    confirmLabel: '确认拉取',
  );
  if (confirmed && context.mounted) {
    await runManagerAction(
      context,
      () => controller.downloadProfile(profile.id),
    );
  }
}

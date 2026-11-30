import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../domain/models/models.dart';
import '../app_controller.dart';
import '../widgets/manager_components.dart';

class WebDavPage extends ConsumerStatefulWidget {
  const WebDavPage({super.key});

  @override
  ConsumerState<WebDavPage> createState() => _WebDavPageState();
}

class _WebDavPageState extends ConsumerState<WebDavPage> {
  late final TextEditingController baseUrl;
  late final TextEditingController remoteRoot;
  late final TextEditingController username;
  late final TextEditingController password;

  @override
  void initState() {
    super.initState();
    final account = ref.read(appControllerProvider).state.webdav;
    baseUrl = TextEditingController(text: account?.baseUrl ?? '');
    remoteRoot = TextEditingController(text: account?.remoteRoot ?? '');
    username = TextEditingController(text: account?.username ?? '');
    password = TextEditingController();
  }

  @override
  void dispose() {
    baseUrl.dispose();
    remoteRoot.dispose();
    username.dispose();
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final account = controller.state.webdav;
    return ManagerPage(
      title: 'WebDAV 同步',
      children: <Widget>[
        const Text('每次启动自动从 WebDAV 更新已绑定的配置；内容不同时先备份本地再替换，不自动重启运行中的核心。'),
        if (controller.startupSyncMessage != null ||
            controller.syncErrors.isNotEmpty) ...[
          const SizedBox(height: 12),
          SectionCard(
            title: '启动同步结果',
            icon: Icons.cloud_sync_outlined,
            children: [
              if (controller.startupSyncMessage case final String message)
                Text(message),
              for (final entry in controller.syncErrors.entries)
                DetailRow(
                  label:
                      controller.profiles
                          .where((profile) => profile.id == entry.key)
                          .firstOrNull
                          ?.displayName ??
                      entry.key,
                  value: entry.value,
                ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        SectionCard(
          title: '服务器设置',
          icon: Icons.cloud_outlined,
          children: <Widget>[
            TextField(
              controller: baseUrl,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: '服务器地址',
                hintText: 'https://dav.example.com/remote.php/dav/files/user',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: remoteRoot,
              decoration: const InputDecoration(
                labelText: '远端根目录',
                hintText: '留空使用服务器地址目录',
              ),
            ),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, constraints) {
                final compact =
                    constraints.maxWidth < 560 ||
                    MediaQuery.textScalerOf(context).scale(14) >= 21;
                final fields = <Widget>[
                  TextField(
                    controller: username,
                    decoration: const InputDecoration(labelText: '用户名'),
                  ),
                  TextField(
                    controller: password,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: '密码',
                      helperText: '留空保留现有密码',
                      helperMaxLines: 2,
                    ),
                  ),
                ];
                if (compact) {
                  return Column(
                    children: <Widget>[
                      fields[0],
                      const SizedBox(height: 12),
                      fields[1],
                    ],
                  );
                }
                return Row(
                  children: <Widget>[
                    Expanded(child: fields[0]),
                    const SizedBox(width: 12),
                    Expanded(child: fields[1]),
                  ],
                );
              },
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                FilledButton.icon(
                  onPressed: controller.busy
                      ? null
                      : () => runManagerAction(context, () async {
                          final submittedPassword = password.text;
                          await controller.saveWebDav(
                            baseUrl: baseUrl.text,
                            remoteRoot: remoteRoot.text,
                            username: username.text,
                            password: submittedPassword,
                          );
                          if (mounted && password.text == submittedPassword) {
                            password.clear();
                          }
                        }),
                  icon: const Icon(Icons.save_outlined),
                  label: const Text('保存设置'),
                ),
                OutlinedButton.icon(
                  onPressed: account == null || controller.busy
                      ? null
                      : () => runManagerAction(context, controller.testWebDav),
                  icon: const Icon(Icons.network_check),
                  label: const Text('测试连接'),
                ),
                OutlinedButton.icon(
                  onPressed: account == null || controller.busy
                      ? null
                      : () =>
                            runManagerAction(context, controller.browseWebDav),
                  icon: const Icon(Icons.list_alt_outlined),
                  label: const Text('浏览目录'),
                ),
              ],
            ),
          ],
        ),
        if (controller.remoteBrowsePath.isNotEmpty ||
            controller.remoteFiles.isNotEmpty) ...<Widget>[
          const SizedBox(height: 14),
          SectionCard(
            title: controller.remoteBrowsePath.isEmpty
                ? '远端目录'
                : '远端目录 / ${controller.remoteBrowsePath}',
            icon: Icons.folder_open_outlined,
            children: <Widget>[
              if (controller.remoteBrowsePath.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: controller.busy
                        ? null
                        : () => runManagerAction(
                            context,
                            controller.browseWebDavParent,
                          ),
                    icon: const Icon(Icons.arrow_upward),
                    label: const Text('返回上级目录'),
                  ),
                ),
              if (controller.remoteFiles.isEmpty)
                const Text('当前目录没有可显示的文件。')
              else
                ...controller.remoteFiles.map(
                  (file) => _RemoteFileRow(
                    file: file,
                    busy: controller.busy,
                    downloaded: controller.isRemoteProfileDownloaded(file.path),
                    onOpenDirectory: () => runManagerAction(
                      context,
                      () => controller.browseWebDav(path: file.path),
                    ),
                    onDownload: () => runManagerAction(
                      context,
                      () => controller.downloadRemoteProfile(file.path),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

class _RemoteFileRow extends StatelessWidget {
  const _RemoteFileRow({
    required this.file,
    required this.busy,
    required this.downloaded,
    required this.onOpenDirectory,
    required this.onDownload,
  });

  final RemoteFile file;
  final bool busy;
  final bool downloaded;
  final VoidCallback onOpenDirectory;
  final VoidCallback onDownload;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final action = file.isCollection
          ? OutlinedButton.icon(
              onPressed: busy ? null : onOpenDirectory,
              icon: const Icon(Icons.folder_open_outlined),
              label: const Text('打开'),
            )
          : _isYamlPath(file.path)
          ? OutlinedButton.icon(
              onPressed: busy || downloaded ? null : onDownload,
              icon: Icon(
                downloaded
                    ? Icons.check_circle_outline
                    : Icons.download_outlined,
              ),
              label: Text(downloaded ? '已下载' : '下载并添加'),
            )
          : null;
      final details = <String>[
        file.path,
        if (file.size != null) '${file.size} bytes',
        if (file.modifiedAt != null) formatLocalDateTime(file.modifiedAt),
      ].join(' · ');
      final info = Row(
        children: <Widget>[
          Icon(
            file.isCollection
                ? Icons.folder_outlined
                : Icons.description_outlined,
            color: Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(width: 10),
          Expanded(child: SelectableText(details)),
        ],
      );
      if (action == null) return info;
      if (constraints.maxWidth < 560) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[info, const SizedBox(height: 8), action],
        );
      }
      return Row(
        children: <Widget>[
          Expanded(child: info),
          const SizedBox(width: 10),
          action,
        ],
      );
    },
  );
}

bool _isYamlPath(String value) {
  final normalized = value.toLowerCase();
  return normalized.endsWith('.yaml') || normalized.endsWith('.yml');
}

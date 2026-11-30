import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../domain/models/models.dart';
import '../app_controller.dart';
import '../widgets/manager_components.dart';

class GeoPage extends ConsumerWidget {
  const GeoPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    final profile = controller.activeProfile;
    final snapshot = controller.activeSnapshot;
    final missingGeo =
        snapshot?.geoFiles
            .where((file) => !file.exists && file.sourceUrl != null)
            .toList(growable: false) ??
        const <GeoFileInfo>[];
    return ManagerPage(
      title: 'Geo 管理',
      actions: <Widget>[
        if (profile != null && missingGeo.isNotEmpty)
          FilledButton.icon(
            onPressed: controller.busy
                ? null
                : () => runManagerAction(
                    context,
                    () => controller.downloadMissingGeo(profile.id),
                  ),
            icon: const Icon(Icons.download_outlined),
            label: const Text('下载缺失 Geo'),
          ),
      ],
      children: <Widget>[
        if (profile == null || snapshot == null)
          EmptyCard(
            icon: Icons.public_outlined,
            title: '没有活动配置',
            message: '先在配置页面添加并选择配置。',
          )
        else ...<Widget>[
          SectionCard(
            title: '当前配置',
            icon: Icons.settings_input_component_outlined,
            children: <Widget>[
              DetailRow(label: '档案', value: profile.displayName),
              DetailRow(label: '模式', value: snapshot.geodataMode ?? '未设置'),
            ],
          ),
          const SizedBox(height: 14),
          SectionCard(
            title: 'geox-url',
            icon: Icons.link,
            children: snapshot.geoxUrls.isEmpty
                ? const <Widget>[Text('配置未设置 geox-url。')]
                : snapshot.geoxUrls.entries
                      .map(
                        (entry) =>
                            DetailRow(label: entry.key, value: entry.value),
                      )
                      .toList(),
          ),
          const SizedBox(height: 14),
          SectionCard(
            title: '检测到的 Geo 资源',
            icon: Icons.folder_copy_outlined,
            children: snapshot.geoFiles.isEmpty
                ? const [Text('当前配置没有可检查的 Geo 资源。')]
                : [for (final file in snapshot.geoFiles) _GeoRow(file: file)],
          ),
        ],
      ],
    );
  }
}

class _GeoRow extends StatelessWidget {
  const _GeoRow({required this.file});

  final GeoFileInfo file;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: Icon(
      file.exists ? Icons.check_circle_outline : Icons.radio_button_unchecked,
      color: file.exists
          ? Theme.of(context).colorScheme.tertiary
          : Theme.of(context).colorScheme.outline,
      size: 19,
    ),
    title: Text(file.name),
    subtitle: Text(
      file.exists
          ? '${(file.size / 1024 / 1024).toStringAsFixed(2)} MB'
          : '不存在',
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}

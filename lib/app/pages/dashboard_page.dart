import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../../domain/models/models.dart';
import '../app_controller.dart';
import '../widgets/manager_components.dart';

class DashboardPage extends ConsumerWidget {
  const DashboardPage({required this.onProfiles, super.key});

  final VoidCallback onProfiles;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    final runtime = controller.runtimeSnapshot;
    final profile = controller.activeProfile;
    final snapshot = controller.activeSnapshot;
    final theme = Theme.of(context);
    return ManagerPage(
      title: '概览',
      children: <Widget>[
        _StatusCard(
          runtime: runtime,
          profile: profile,
          snapshot: snapshot,
          onStart:
              profile == null ||
                  controller.busy ||
                  runtime.status == RuntimeStatus.unknown
              ? null
              : () => runManagerAction(context, controller.startActive),
          onStop: controller.busy || runtime.status == RuntimeStatus.unknown
              ? null
              : () => runManagerAction(context, controller.stopMihomo),
          onProfiles: onProfiles,
        ),
        if (runtime.status == RuntimeStatus.unknown) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: controller.busy
                ? null
                : () => runManagerAction(
                    context,
                    controller.retryRuntimeDetection,
                  ),
            icon: const Icon(Icons.refresh),
            label: const Text('重新识别 Mihomo'),
          ),
        ],
        if (controller.startupSyncMessage case final String message) ...[
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(4, 2, 4, 2),
            child: Semantics(
              liveRegion: true,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.cloud_sync_outlined,
                    color: theme.colorScheme.onSurfaceVariant,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      message,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 24),
        _DashboardSummaryGrid(controller: controller),
        const SizedBox(height: 24),
        SectionCard(
          title: '最近运行日志',
          icon: Icons.receipt_long_outlined,
          children: controller.recentLogs.isEmpty
              ? const <Widget>[Text('尚无本次运行日志。')]
              : controller.recentLogs
                    .take(12)
                    .map(
                      (line) => SelectableText(
                        line,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    )
                    .toList(),
        ),
      ],
    );
  }
}

class _DashboardSummaryGrid extends StatelessWidget {
  const _DashboardSummaryGrid({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      const gap = 12.0;
      final wide =
          constraints.maxWidth >= 720 &&
          MediaQuery.textScalerOf(context).scale(14) < 21;
      final width = wide
          ? (constraints.maxWidth - gap * 2) / 3
          : constraints.maxWidth;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: <Widget>[
          SizedBox(
            width: width,
            child: _SummaryCard(
              title: '配置档案',
              value: '${controller.profiles.length}',
              caption: '.yaml / .yml',
              icon: Icons.description_outlined,
            ),
          ),
          SizedBox(
            width: width,
            child: _SummaryCard(
              title: 'Geo',
              value: formatLocalDateTime(controller.state.lastGeoUpdateAt),
              caption: controller.state.lastGeoUpdateAt == null
                  ? '尚无更新记录'
                  : '最后更新时间',
              icon: Icons.public_outlined,
            ),
          ),
          SizedBox(
            width: width,
            child: _SummaryCard(
              title: '内核版本',
              value: controller.state.coreVersion ?? '未安装',
              caption: defaultTargetPlatform == TargetPlatform.android
                  ? 'APK 内置'
                  : p.basename(controller.state.corePath ?? ''),
              icon: Icons.memory_outlined,
            ),
          ),
        ],
      );
    },
  );
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({
    required this.runtime,
    required this.profile,
    required this.snapshot,
    required this.onStart,
    required this.onStop,
    required this.onProfiles,
  });

  final RuntimeSnapshot runtime;
  final Profile? profile;
  final ConfigSnapshot? snapshot;
  final VoidCallback? onStart;
  final VoidCallback? onStop;
  final VoidCallback onProfiles;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final running =
        runtime.status == RuntimeStatus.running ||
        runtime.status == RuntimeStatus.starting;
    final statusIcon = switch (runtime.status) {
      RuntimeStatus.running => Icons.check_circle_outline,
      RuntimeStatus.starting || RuntimeStatus.stopping => Icons.timelapse,
      RuntimeStatus.failed => Icons.error_outline,
      RuntimeStatus.unknown => Icons.help_outline,
      _ => Icons.pause_circle_outline,
    };
    final details = <Widget>[
      if (profile case final Profile current)
        DetailRow(label: '配置文件', value: current.configPath),
      if (snapshot case final ConfigSnapshot current)
        DetailRow(label: '配置状态', value: current.status.label),
      if (runtime.pid case final int pid)
        DetailRow(label: '进程信息', value: 'PID $pid'),
      if (runtime.message case final String message when message.isNotEmpty)
        DetailRow(label: '状态信息', value: message),
      if (runtime.workDir case final String directory)
        DetailRow(label: '运行目录', value: directory),
    ];
    return Card(
      color: Color.alphaBlend(
        colors.primary.withValues(alpha: 0.12),
        theme.cardTheme.color ?? colors.surface,
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide =
              constraints.maxWidth >= 760 &&
              MediaQuery.textScalerOf(context).scale(14) < 21;
          final overview = Padding(
            padding: EdgeInsets.all(wide ? 26 : 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('Mihomo 运行状态', style: theme.textTheme.titleMedium),
                    StatusLabel(
                      label: runtime.status.label,
                      icon: statusIcon,
                      error: runtime.status == RuntimeStatus.failed,
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  '当前配置',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  profile?.displayName ?? '未选择配置',
                  style: theme.textTheme.titleLarge,
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (running)
                      StopMihomoButton(onPressed: onStop)
                    else if (profile != null)
                      FilledButton.icon(
                        onPressed: onStart,
                        icon: const Icon(Icons.play_arrow),
                        label: const Text('启动'),
                      ),
                    if (profile == null && !running)
                      FilledButton.icon(
                        onPressed: onProfiles,
                        icon: const Icon(Icons.add),
                        label: const Text('前往配置'),
                      )
                    else
                      TextButton.icon(
                        onPressed: onProfiles,
                        icon: const Icon(Icons.tune),
                        label: const Text('管理配置档案'),
                      ),
                  ],
                ),
                if (wide && details.isEmpty) const SizedBox(height: 8),
              ],
            ),
          );
          if (details.isEmpty) return overview;
          final detailContent = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: details,
          );
          if (wide) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 5, child: overview),
                Expanded(
                  flex: 6,
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 12,
                      children: [
                        Text('运行详情', style: theme.textTheme.titleSmall),
                        detailContent,
                      ],
                    ),
                  ),
                ),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              overview,
              const Divider(height: 1),
              ExpansionTile(
                title: const Text('运行详情'),
                tilePadding: const EdgeInsets.symmetric(horizontal: 18),
                childrenPadding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
                shape: const Border(),
                collapsedShape: const Border(),
                children: [detailContent],
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.title,
    required this.value,
    required this.caption,
    required this.icon,
  });

  final String title;
  final String value;
  final String caption;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: <Widget>[
          SectionIcon(icon: icon),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                Text(value, style: Theme.of(context).textTheme.titleMedium),
                Text(
                  caption,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

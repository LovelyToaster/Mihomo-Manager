import 'package:flutter/material.dart';

import '../../core/errors/app_exception.dart';
import '../app_theme.dart';

class ManagerPageHeader extends InheritedWidget {
  const ManagerPageHeader({
    required this.status,
    required super.child,
    super.key,
  });

  final Widget? status;

  static Widget? statusOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ManagerPageHeader>()?.status;

  @override
  bool updateShouldNotify(ManagerPageHeader oldWidget) =>
      status != oldWidget.status;
}

class ManagerPage extends StatelessWidget {
  const ManagerPage({
    required this.title,
    required this.children,
    this.actions = const [],
    super.key,
  });

  final String title;
  final List<Widget> actions;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final compact = constraints.maxWidth < 640;
      final inset = compact ? 16.0 : 32.0;
      final theme = Theme.of(context);
      final status = ManagerPageHeader.statusOf(context);
      final heading = Semantics(
        header: true,
        child: Text(
          title,
          style: compact
              ? theme.textTheme.headlineSmall
              : theme.textTheme.headlineMedium,
        ),
      );
      final inline =
          constraints.maxWidth >= 760 &&
          MediaQuery.textScalerOf(context).scale(14) < 21;
      return Scrollbar(
        child: SingleChildScrollView(
          primary: true,
          padding: EdgeInsets.fromLTRB(inset, compact ? 16 : 32, inset, 32),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (inline)
                    Row(
                      children: [
                        Expanded(child: heading),
                        if (status != null) ...[
                          const SizedBox(width: 16),
                          status,
                        ],
                      ],
                    )
                  else ...[
                    heading,
                    if (status != null) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: status,
                      ),
                    ],
                  ],
                  if (actions.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    Wrap(spacing: 8, runSpacing: 8, children: actions),
                  ],
                  const SizedBox(height: 24),
                  ...children,
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

class SectionCard extends StatelessWidget {
  const SectionCard({
    required this.title,
    required this.icon,
    required this.children,
    super.key,
  });

  final String title;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            Row(
              children: [
                SectionIcon(icon: icon),
                const SizedBox(width: 12),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(title, style: theme.textTheme.titleMedium),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            ...children,
          ],
        ),
      ),
    );
  }
}

class DetailRow extends StatelessWidget {
  const DetailRow({required this.label, required this.value, super.key});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final caption = Text(
      label,
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    final detail = SelectableText(value, style: theme.textTheme.bodyMedium);
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 390 ||
            MediaQuery.textScalerOf(context).scale(14) >= 21) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [caption, detail],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: 128, child: caption),
            const SizedBox(width: 12),
            Expanded(child: detail),
          ],
        );
      },
    );
  }
}

class StopMihomoButton extends StatelessWidget {
  const StopMihomoButton({required this.onPressed, super.key});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FilledButton.icon(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: colors.error,
        foregroundColor: colors.onError,
      ),
      icon: const Icon(Icons.stop),
      label: const Text('停止'),
    );
  }
}

class StatusLabel extends StatelessWidget {
  const StatusLabel({
    required this.label,
    required this.icon,
    this.error = false,
    super.key,
  });

  final String label;
  final IconData icon;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = error
        ? colors.onErrorContainer
        : colors.onSecondaryContainer;
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: managerShape,
        color: error ? colors.errorContainer : colors.secondaryContainer,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: foreground, size: 16),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                style: theme.textTheme.labelLarge?.copyWith(color: foreground),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class SectionIcon extends StatelessWidget {
  const SectionIcon({required this.icon, super.key});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.secondaryContainer,
        borderRadius: managerCornerRadius,
      ),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Icon(icon, size: 20, color: colors.onSecondaryContainer),
      ),
    );
  }
}

class EmptyCard extends StatelessWidget {
  const EmptyCard({
    required this.icon,
    required this.title,
    required this.message,
    super.key,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: 8,
          children: [
            Icon(icon, size: 32, color: theme.colorScheme.primary),
            Text(
              title,
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            Text(message, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}

String formatLocalDateTime(DateTime? value) {
  if (value == null) return '未更新';
  final local = value.toLocal();
  String twoDigits(int number) => number.toString().padLeft(2, '0');
  return '${local.year}-${twoDigits(local.month)}-${twoDigits(local.day)} '
      '${twoDigits(local.hour)}:${twoDigits(local.minute)}';
}

Future<void> runManagerAction(
  BuildContext context,
  Future<void> Function() action,
) async {
  try {
    await action();
  } catch (error) {
    if (context.mounted) {
      showManagerMessage(context, userMessage(error), error: true);
    }
  }
}

void showManagerMessage(
  BuildContext context,
  String message, {
  bool error = false,
}) {
  final colors = Theme.of(context).colorScheme;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(
        message,
        style: error ? TextStyle(color: colors.onError) : null,
      ),
      backgroundColor: error ? colors.error : null,
    ),
  );
}

Future<bool> confirmManagerAction(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    ) ??
    false;

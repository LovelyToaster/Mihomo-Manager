import 'dart:async';

import 'package:flutter/services.dart';

import '../../core/errors/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../domain/models/models.dart';
import 'mihomo_runtime.dart';

class AndroidRuntime implements MihomoRuntime {
  AndroidRuntime(this.logger) {
    const EventChannel(
      'mihomo_manager/runtime_events',
    ).receiveBroadcastStream().listen(
      _onEvent,
      onError: (Object error) {
        logger.warning('Android 核心运行事件通道异常：$error');
      },
    );
    unawaited(_refreshStatus());
  }

  static const MethodChannel _channel = MethodChannel('mihomo_manager/runtime');

  final AppLogger logger;
  RuntimeLogCallback? _onLog;
  RuntimeStateCallback? _onState;
  RuntimeSnapshot _snapshot = const RuntimeSnapshot();

  @override
  RuntimeLogCallback? get onLog => _onLog;

  @override
  set onLog(RuntimeLogCallback? value) => _onLog = value;

  @override
  RuntimeStateCallback? get onState => _onState;

  @override
  set onState(RuntimeStateCallback? value) => _onState = value;

  @override
  RuntimeSnapshot get snapshot => _snapshot;

  @override
  bool get isOwnedProcessRunning =>
      _snapshot.status == RuntimeStatus.running ||
      _snapshot.status == RuntimeStatus.starting;

  Future<void> _refreshStatus() async {
    try {
      final value = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'status',
      );
      if (value != null) _setSnapshot(_snapshotFromMap(value));
    } on PlatformException catch (error) {
      logger.warning('读取 Android 核心状态失败：${error.message}');
    }
  }

  @override
  Future<RuntimeSnapshot> start({
    required Profile profile,
    required String corePath,
    bool requiresElevation = false,
  }) async {
    final notificationGranted = await _channel.invokeMethod<bool>(
      'requestNotificationPermission',
    );
    if (notificationGranted != true) {
      throw const AppException(
        'notification_permission_denied',
        '未获得通知权限，无法在后台可靠托管 Mihomo。',
      );
    }
    if (requiresElevation) {
      final granted = await _channel.invokeMethod<bool>('requestVpnPermission');
      if (granted != true) {
        throw const AppException(
          'vpn_permission_denied',
          '未获得 Android VPN 权限。',
        );
      }
    }
    try {
      final value = await _channel
          .invokeMethod<Map<dynamic, dynamic>>('start', {
            'profileId': profile.id,
            'configPath': profile.configPath,
            'workDir': profile.workDir,
            'tunEnabled': requiresElevation,
          });
      if (value == null) {
        throw const AppException(
          'android_runtime_start_failed',
          'Android 核心未返回启动状态。',
        );
      }
      final returned = _snapshotFromMap(value);
      _setSnapshot(
        returned.status == RuntimeStatus.stopped
            ? RuntimeSnapshot(
                status: RuntimeStatus.starting,
                profileId: profile.id,
                corePath: corePath,
                workDir: profile.workDir,
                configPath: profile.configPath,
                message: '正在启动 Android 前台服务',
              )
            : returned,
      );
      return await _waitForStartup();
    } on PlatformException catch (error) {
      throw AppException(
        'android_runtime_start_failed',
        error.message ?? 'Android 核心启动失败。',
        cause: error,
      );
    }
  }

  Future<RuntimeSnapshot> _waitForStartup() async {
    final deadline = DateTime.now().add(const Duration(seconds: 8));
    while (DateTime.now().isBefore(deadline)) {
      if (_snapshot.status == RuntimeStatus.running) return _snapshot;
      if (_snapshot.status == RuntimeStatus.failed) {
        throw AppException(
          'android_runtime_start_failed',
          _snapshot.message ?? 'Android 核心启动失败。',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    return _snapshot;
  }

  @override
  Future<RuntimeRestoreResult> restoreManagedProcess(
    ManagedRuntimeState managed,
  ) async {
    await _refreshStatus();
    if (_snapshot.status != RuntimeStatus.running &&
        _snapshot.status != RuntimeStatus.starting) {
      return const RuntimeRestoreResult(RuntimeRestoreStatus.absent);
    }
    if (_snapshot.profileId != managed.profileId) {
      return const RuntimeRestoreResult(RuntimeRestoreStatus.absent);
    }
    return RuntimeRestoreResult(
      RuntimeRestoreStatus.restored,
      snapshot: _snapshot,
    );
  }

  @override
  Future<void> stop() async {
    if (!isOwnedProcessRunning) return;
    try {
      final value = await _channel.invokeMethod<Map<dynamic, dynamic>>('stop');
      if (value != null) _setSnapshot(_snapshotFromMap(value));
    } on PlatformException catch (error) {
      throw AppException(
        'android_runtime_stop_failed',
        error.message ?? 'Android 核心停止失败。',
        cause: error,
      );
    }
  }

  void _onEvent(dynamic event) {
    if (event is! Map) return;
    final type = event['type']?.toString();
    if (type == 'log') {
      final line = event['line']?.toString();
      if (line != null && line.isNotEmpty) {
        _onLog?.call(line, error: event['error'] == true);
      }
      return;
    }
    if (type == 'state') _setSnapshot(_snapshotFromMap(event));
  }

  void _setSnapshot(RuntimeSnapshot value) {
    _snapshot = value;
    _onState?.call(value);
  }

  static RuntimeSnapshot _snapshotFromMap(Map<dynamic, dynamic> value) {
    final rawStatus = value['status']?.toString() ?? 'stopped';
    final status = RuntimeStatus.values.firstWhere(
      (item) => item.name == rawStatus,
      orElse: () => RuntimeStatus.stopped,
    );
    return RuntimeSnapshot(
      status: status,
      pid: (value['pid'] as num?)?.toInt(),
      profileId: value['profileId']?.toString(),
      corePath: value['corePath']?.toString(),
      workDir: value['workDir']?.toString(),
      configPath: value['configPath']?.toString(),
      startedAt: DateTime.tryParse(value['startedAt']?.toString() ?? ''),
      message: value['message']?.toString(),
    );
  }
}

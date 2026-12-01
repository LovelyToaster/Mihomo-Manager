import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/errors/app_exception.dart';
import '../data/release_catalog/app_update_service.dart';

final appUpdatesProvider = ChangeNotifierProvider<AppUpdates?>((ref) => null);

class AppUpdates extends ChangeNotifier {
  AppUpdates(this.service);

  static const _android = MethodChannel('mihomo_manager/app_update');
  static const _windowsSigner = String.fromEnvironment('APP_WINDOWS_SIGNER');
  final AppUpdateService service;

  AppRelease? available;
  String? message;
  File? downloaded;
  bool checking = false;
  bool downloading = false;
  bool installing = false;
  bool _cancelled = false;
  bool _startupChecked = false;
  bool _disposed = false;
  int receivedBytes = 0;

  bool get busy => checking || downloading || installing;

  Future<void> check({bool automatic = false}) async {
    if (busy || !service.configured || (automatic && _startupChecked)) return;
    if (automatic) _startupChecked = true;
    checking = true;
    if (!automatic) message = null;
    _notify();
    try {
      if (automatic) {
        final stamp = File(
          '${service.staging.path}${Platform.pathSeparator}.last-check',
        );
        if (await stamp.exists()) {
          final elapsed = DateTime.now().difference(await stamp.lastModified());
          if (!elapsed.isNegative && elapsed < const Duration(days: 1)) return;
        }
        await service.staging.create(recursive: true);
        await stamp.writeAsString('');
      }
      final release = await service.check();
      if (release?.version != available?.version ||
          release?.digest != available?.digest) {
        await _forgetDownload();
      }
      available = release;
      if (!automatic && release == null) message = '当前已是最新正式版。';
    } catch (error) {
      if (!automatic) message = userMessage(error);
    } finally {
      checking = false;
      _notify();
    }
  }

  Future<void> download() async {
    final release = available;
    if (release == null || busy || downloaded != null) return;
    _cancelled = false;
    receivedBytes = 0;
    message = null;
    downloading = true;
    _notify();
    try {
      downloaded = await service.download(
        release,
        cancelled: () => _cancelled,
        onProgress: (bytes) {
          final changed =
              receivedBytes * 100 ~/ release.size !=
              bytes * 100 ~/ release.size;
          receivedBytes = bytes;
          if (changed) _notify();
        },
      );
      message = '安装包已下载并校验。';
    } catch (error) {
      message = userMessage(error);
    } finally {
      downloading = false;
      _notify();
    }
  }

  void cancelDownload() => _cancelled = true;

  Future<void> install() async {
    final file = downloaded;
    final release = available;
    if (file == null || release == null || busy) return;
    installing = true;
    message = null;
    _notify();
    try {
      try {
        await service.verify(file, release);
      } catch (_) {
        await _forgetDownload();
        rethrow;
      }
      if (Platform.isAndroid) {
        final result = await _android.invokeMethod<String>('install', {
          'path': file.path,
          'version': release.version,
          'buildNumber': release.buildNumber,
        });
        message = result == 'permission'
            ? '请授权安装来自此应用的更新，返回后再次点击安装。'
            : '请在 Android 安装器中确认。';
      } else if (Platform.isWindows) {
        await _verifyPublisher(file);
        await Process.start(
          file.path,
          const [],
          mode: ProcessStartMode.detached,
        );
        message = '请在安装器中完成覆盖安装。';
      }
    } on PlatformException catch (error) {
      message = error.message ?? '无法启动系统安装器。';
    } catch (error) {
      message = userMessage(error);
    } finally {
      installing = false;
      _notify();
    }
  }

  Future<void> _verifyPublisher(File file) async {
    if (_windowsSigner.isEmpty) return;
    final result = await Process.run(
      'powershell.exe',
      const [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r'$signature = Get-AuthenticodeSignature -LiteralPath $env:MIHOMO_UPDATE_INSTALLER; '
            r'if ($signature.Status -ne "Valid") { exit 1 }; '
            r'$signature.SignerCertificate.Thumbprint',
      ],
      environment: {'MIHOMO_UPDATE_INSTALLER': file.path},
    ).timeout(const Duration(seconds: 30));
    if (result.exitCode != 0 ||
        result.stdout.toString().trim().toUpperCase() !=
            _windowsSigner.toUpperCase()) {
      throw const AppException('update_publisher', '安装包的 Windows 发布者签名无效。');
    }
  }

  Future<void> _forgetDownload() async {
    final previous = downloaded;
    downloaded = null;
    if (previous != null && await previous.parent.exists()) {
      await previous.parent.delete(recursive: true);
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelled = true;
    service.close();
    super.dispose();
  }
}

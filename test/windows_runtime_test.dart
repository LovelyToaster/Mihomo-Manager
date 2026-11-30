import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mihomo_manager/core/logging/app_logger.dart';
import 'package:mihomo_manager/domain/models/models.dart';
import 'package:mihomo_manager/platform/runtime/mihomo_runtime.dart';
import 'package:mihomo_manager/platform/runtime/windows_runtime.dart';
import 'package:win32/win32.dart';

void main() {
  test(
    'native handle restores the same instance, rejects a reused PID and stops only its helper',
    () async {
      final root = await Directory.systemTemp.createTemp('mihomo-native-test-');
      final helper = await Process.start('powershell.exe', [
        '-NoLogo',
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        'Start-Sleep -Seconds 30',
      ]);
      final handle = OpenProcess(
        PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE,
        0,
        helper.pid,
      );
      final times = calloc<FILETIME>(4);
      final image = calloc<Uint16>(32768);
      final length = calloc<Uint32>()..value = 32768;
      try {
        expect(handle, isNot(0));
        expect(
          GetProcessTimes(handle, times, times + 1, times + 2, times + 3),
          isNot(0),
        );
        expect(
          QueryFullProcessImageName(handle, 0, image.cast(), length),
          isNot(0),
        );
        final token =
            ((times.ref.dwHighDateTime << 32) | times.ref.dwLowDateTime)
                .toString();
        final corePath = image.cast<Utf16>().toDartString(length: length.value);
        ManagedRuntimeState managed(String creation) => ManagedRuntimeState(
          pid: helper.pid,
          profileId: 'native-test',
          corePath: corePath,
          workDir: root.path,
          configPath: '${root.path}\\test.yaml',
          startedAt: DateTime.now(),
          creationTime: creation,
        );
        final runtime = WindowsRuntime(AppLogger(root));
        expect(
          (await runtime.restoreManagedProcess(managed('0'))).status,
          RuntimeRestoreStatus.absent,
        );
        expect(
          (await runtime.restoreManagedProcess(managed(token))).status,
          RuntimeRestoreStatus.restored,
        );
        await Future<void>.delayed(const Duration(milliseconds: 2200));
        expect(runtime.snapshot.status, RuntimeStatus.running);
        expect(runtime.snapshot.pid, helper.pid);
        await runtime.stop();
        await helper.exitCode.timeout(const Duration(seconds: 5));
        expect(runtime.snapshot.status, RuntimeStatus.stopped);
        // Allow the monitor's existing one-second delay to observe cancellation.
        await Future<void>.delayed(const Duration(milliseconds: 1100));
      } finally {
        helper.kill();
        await helper.exitCode;
        if (handle != 0) CloseHandle(handle);
        calloc.free(times);
        calloc.free(image);
        calloc.free(length);
        await root.delete(recursive: true);
      }
    },
    skip: !Platform.isWindows,
  );
}

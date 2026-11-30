import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart';

import '../../core/errors/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../domain/models/models.dart';
import 'mihomo_runtime.dart';
import 'windows_process_identity.dart';

class WindowsRuntime implements MihomoRuntime {
  WindowsRuntime(this.logger, {this.onLog, this.onState});

  final AppLogger logger;
  @override
  RuntimeLogCallback? onLog;
  @override
  RuntimeStateCallback? onState;
  int? _elevatedProcessHandle;
  int? _pid;
  int _generation = 0;
  bool _attached = false;
  RuntimeSnapshot _snapshot = const RuntimeSnapshot();

  @override
  RuntimeSnapshot get snapshot => _snapshot;
  @override
  bool get isOwnedProcessRunning =>
      _pid != null && _snapshot.status != RuntimeStatus.stopped;

  @override
  Future<RuntimeSnapshot> start({
    required Profile profile,
    required String corePath,
    bool requiresElevation = false,
  }) async {
    if (!Platform.isWindows) {
      throw const AppException('windows_only', '当前实现只支持 Windows。');
    }
    if (_pid != null) {
      throw const AppException('runtime_busy', 'Mihomo 已由本应用运行。');
    }
    final externalPid = await _findExternalMihomoPid(corePath);
    if (externalPid != null) {
      _setSnapshot(
        RuntimeSnapshot(
          status: RuntimeStatus.externalProcessDetected,
          message: '检测到未由本应用启动的 mihomo.exe（PID $externalPid），未执行任何结束操作。',
        ),
      );
      throw AppException(
        'external_process_detected',
        '检测到外部 mihomo.exe（PID $externalPid），请先由原启动程序处理。',
      );
    }

    final core = File(corePath);
    final config = File(profile.configPath);
    if (!await core.exists()) {
      throw AppException('core_missing', '找不到 Mihomo 核心：$corePath');
    }
    if (!await config.exists()) {
      throw AppException('config_missing', '找不到配置文件：${profile.configPath}');
    }

    final runtimeDirectory = Directory(profile.workDir);
    final runtimeConfig = File(profile.configPath);
    if (!await runtimeDirectory.exists()) {
      throw AppException(
        'config_directory_missing',
        '找不到配置工作目录：${profile.workDir}',
      );
    }
    _setSnapshot(
      RuntimeSnapshot(
        status: RuntimeStatus.starting,
        profileId: profile.id,
        corePath: corePath,
        workDir: runtimeDirectory.path,
        configPath: runtimeConfig.path,
        startedAt: DateTime.now(),
        message: '启动中…',
      ),
    );
    try {
      final process = requiresElevation
          ? null
          : await Process.start(
              corePath,
              <String>['-d', runtimeDirectory.path, '-f', runtimeConfig.path],
              workingDirectory: runtimeDirectory.path,
              runInShell: false,
            );
      final elevated = requiresElevation
          ? await _startElevated(
              corePath: corePath,
              runtimeDirectory: runtimeDirectory.path,
              configPath: runtimeConfig.path,
            )
          : null;
      _elevatedProcessHandle = elevated?.handle;
      _attached = process != null;
      _pid = process?.pid ?? elevated!.pid;
      _generation++;
      _elevatedProcessHandle ??= _openQueryHandle(_pid!);
      final creationTime = _elevatedProcessHandle == null
          ? null
          : _readCreationTime(_elevatedProcessHandle!);
      _setSnapshot(
        _snapshot.copyWith(
          status: RuntimeStatus.running,
          pid: _pid,
          creationTime: creationTime,
          message: 'Mihomo 已启动。',
        ),
      );
      if (process != null) {
        _listenOutput(process.stdout, error: false);
        _listenOutput(process.stderr, error: true);
        unawaited(_watchExit(process));
      } else {
        unawaited(_watchAttachedProcess(elevated!.pid, _generation));
      }
      logger.info(
        '已启动 Mihomo，pid=$_pid，配置=${p.basename(runtimeConfig.path)}，运行目录=${runtimeDirectory.path}，提权=$requiresElevation',
      );
      return _snapshot;
    } catch (error) {
      _closeElevatedHandle();
      _pid = null;
      _setSnapshot(
        _snapshot.copyWith(
          status: RuntimeStatus.failed,
          message: '启动 Mihomo 失败：$error',
        ),
      );
      if (error is AppException) rethrow;
      throw AppException(
        'runtime_start_failed',
        '启动 Mihomo 失败：$error',
        cause: error,
      );
    }
  }

  @override
  Future<RuntimeRestoreResult> restoreManagedProcess(
    ManagedRuntimeState managed,
  ) async {
    if (_pid != null) {
      return RuntimeRestoreResult(
        _snapshot.status == RuntimeStatus.unknown
            ? RuntimeRestoreStatus.unknown
            : RuntimeRestoreStatus.restored,
        snapshot: _snapshot,
      );
    }
    var handle = _openQueryHandle(managed.pid);
    final openError = handle == null ? GetLastError() : 0;
    try {
      if (handle == null && openError == ERROR_INVALID_PARAMETER) {
        return const RuntimeRestoreResult(RuntimeRestoreStatus.absent);
      }
      if (handle != null && WaitForSingleObject(handle, 0) == WAIT_OBJECT_0) {
        return const RuntimeRestoreResult(RuntimeRestoreStatus.absent);
      }
      final creationTime = handle == null ? null : _readCreationTime(handle);
      final imagePath = handle == null ? null : _readImagePath(handle);
      if (imagePath != null &&
          windowsPathKey(imagePath) != windowsPathKey(managed.corePath)) {
        return const RuntimeRestoreResult(RuntimeRestoreStatus.absent);
      }
      var verified = false;
      if (managed.creationTime != null && creationTime != null) {
        if (managed.creationTime != creationTime) {
          return const RuntimeRestoreResult(RuntimeRestoreStatus.absent);
        }
        verified = true;
      } else {
        final details = await _readProcessDetails(managed.pid);
        if (details != null) {
          if (details.pid != managed.pid ||
              details.name?.toLowerCase() !=
                  p.windows.basename(managed.corePath).toLowerCase()) {
            return const RuntimeRestoreResult(RuntimeRestoreStatus.absent);
          }
          final executable = details.executablePath;
          if (executable != null &&
              executable.isNotEmpty &&
              windowsPathKey(executable) != windowsPathKey(managed.corePath)) {
            return const RuntimeRestoreResult(RuntimeRestoreStatus.absent);
          }
          final command = details.commandLine;
          if (command != null &&
              command.isNotEmpty &&
              !commandMatchesProfile(command, managed)) {
            return const RuntimeRestoreResult(RuntimeRestoreStatus.absent);
          }
          final date = details.startedAt;
          // Old records precede the UAC prompt. Require full metadata and a
          // bounded launch window; unreadable metadata remains unknown.
          verified =
              (imagePath != null || executable?.isNotEmpty == true) &&
              command != null &&
              commandMatchesProfile(command, managed) &&
              date != null &&
              date.difference(managed.startedAt).inMilliseconds >= -2000 &&
              date.difference(managed.startedAt).inMilliseconds < 300000;
        }
      }
      if (!verified ||
          handle == null ||
          WaitForSingleObject(handle, 0) != WAIT_TIMEOUT) {
        logger.warning(
          'Mihomo 身份暂无法确认，保留管理记录，pid=${managed.pid}，error=$openError',
        );
        return const RuntimeRestoreResult(RuntimeRestoreStatus.unknown);
      }
      _attached = true;
      _pid = managed.pid;
      _generation++;
      _elevatedProcessHandle = handle;
      handle = null;
      _setSnapshot(
        RuntimeSnapshot(
          status: RuntimeStatus.running,
          pid: managed.pid,
          profileId: managed.profileId,
          corePath: managed.corePath,
          workDir: managed.workDir,
          configPath: managed.configPath,
          startedAt: managed.startedAt,
          creationTime: creationTime,
          message: '已恢复上次由本应用管理的 Mihomo 进程。',
        ),
      );
      unawaited(_watchAttachedProcess(managed.pid, _generation));
      return RuntimeRestoreResult(
        RuntimeRestoreStatus.restored,
        snapshot: _snapshot,
      );
    } finally {
      if (handle != null) CloseHandle(handle);
    }
  }

  /// Recover records lost by older versions only from an exact, unique
  /// command line pointing into an already imported private profile.
  Future<RuntimeRestoreResult> discoverManagedProcess(
    List<Profile> profiles,
    String corePath,
  ) async {
    if (profiles.isEmpty) {
      return const RuntimeRestoreResult(RuntimeRestoreStatus.absent);
    }
    if (_pid != null) {
      return RuntimeRestoreResult(
        _snapshot.status == RuntimeStatus.unknown
            ? RuntimeRestoreStatus.unknown
            : RuntimeRestoreStatus.restored,
        snapshot: _snapshot,
      );
    }
    final result = await Process.run('tasklist', <String>[
      '/FI',
      'IMAGENAME eq ${p.windows.basename(corePath)}',
      '/FO',
      'CSV',
      '/NH',
    ]).timeout(const Duration(seconds: 3));
    if (result.exitCode != 0) {
      return const RuntimeRestoreResult(RuntimeRestoreStatus.unknown);
    }
    final output = result.stdout.toString();
    final pids = RegExp(
      r'^"[^"]+"\s*,\s*"(\d+)"',
      multiLine: true,
    ).allMatches(output).map((m) => int.parse(m.group(1)!)).toList();
    if (pids.isEmpty) {
      return RuntimeRestoreResult(
        tasklistContainsPid(output, -1) == false
            ? RuntimeRestoreStatus.absent
            : RuntimeRestoreStatus.unknown,
      );
    }
    final candidates = <ManagedRuntimeState>[];
    var unreadableCandidate = false;
    for (final pid in pids) {
      final details = await _readProcessDetails(pid);
      if (details?.commandLine == null ||
          details?.executablePath == null ||
          details?.startedAt == null) {
        unreadableCandidate = true;
        continue;
      }
      if (windowsPathKey(details!.executablePath!) !=
          windowsPathKey(corePath)) {
        continue;
      }
      for (final profile in profiles) {
        final managed = ManagedRuntimeState(
          pid: pid,
          profileId: profile.id,
          corePath: corePath,
          workDir: profile.workDir,
          configPath: profile.configPath,
          startedAt: details.startedAt!,
        );
        if (commandMatchesProfile(details.commandLine!, managed)) {
          candidates.add(managed);
        }
      }
    }
    if (candidates.length != 1 || unreadableCandidate) {
      return const RuntimeRestoreResult(RuntimeRestoreStatus.unknown);
    }
    return restoreManagedProcess(candidates.single);
  }

  int? _openQueryHandle(int pid) {
    final handle = OpenProcess(
      PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE,
      0,
      pid,
    );
    return handle == 0 ? null : handle;
  }

  String? _readCreationTime(int handle) {
    final times = calloc<FILETIME>(4);
    try {
      if (GetProcessTimes(handle, times, times + 1, times + 2, times + 3) ==
          0) {
        return null;
      }
      return ((times.ref.dwHighDateTime << 32) | times.ref.dwLowDateTime)
          .toString();
    } finally {
      calloc.free(times);
    }
  }

  String? _readImagePath(int handle) {
    final buffer = calloc<Uint16>(32768);
    final length = calloc<Uint32>()..value = 32768;
    try {
      if (QueryFullProcessImageName(handle, 0, buffer.cast(), length) == 0) {
        return null;
      }
      return buffer.cast<Utf16>().toDartString(length: length.value);
    } finally {
      calloc.free(length);
      calloc.free(buffer);
    }
  }

  @override
  Future<void> stop() async {
    final pid = _pid;
    if (pid == null) return;
    final generation = _generation;
    final previous = _snapshot;
    final monitor = _elevatedProcessHandle;
    if (monitor == null ||
        previous.creationTime == null ||
        _readCreationTime(monitor) != previous.creationTime) {
      throw const AppException('runtime_identity_unknown', '无法确认进程身份，请先重新识别。');
    }
    if (WaitForSingleObject(monitor, 0) == WAIT_OBJECT_0) {
      _markElevatedProcessExited(pid, generation);
      return;
    }
    // A restored query handle does not include terminate permission.
    final duplicate = calloc<IntPtr>();
    var terminate = 0;
    try {
      if (DuplicateHandle(
            GetCurrentProcess(),
            monitor,
            GetCurrentProcess(),
            duplicate,
            0,
            0,
            DUPLICATE_SAME_ACCESS,
          ) !=
          0) {
        terminate = duplicate.value;
      }
    } finally {
      calloc.free(duplicate);
    }
    if (terminate == 0) {
      throw const AppException('runtime_stop_failed', '无法获取进程句柄，请重新识别后重试。');
    }
    // Prefer the original runas handle, which may retain terminate access.
    if (_attached) {
      CloseHandle(terminate);
      terminate = OpenProcess(
        PROCESS_TERMINATE | PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE,
        0,
        pid,
      );
    }
    if (terminate == 0) {
      throw AppException(
        'runtime_stop_denied',
        '无法停止 Mihomo（错误码 ${GetLastError()}），请使用与核心相同的权限运行管理器后重试。',
      );
    }
    try {
      if (_readCreationTime(terminate) != previous.creationTime) {
        throw const AppException('runtime_identity_changed', '进程身份已变化，已取消停止。');
      }
      _setSnapshot(
        previous.copyWith(
          status: RuntimeStatus.stopping,
          message: '正在停止 Mihomo…',
        ),
      );
      if (TerminateProcess(terminate, 0) == 0) {
        throw AppException(
          'runtime_stop_failed',
          '无法停止 Mihomo（错误码 ${GetLastError()}）。',
        );
      }
      final deadline = DateTime.now().add(const Duration(seconds: 8));
      while (WaitForSingleObject(terminate, 0) != WAIT_OBJECT_0) {
        if (DateTime.now().isAfter(deadline)) {
          throw const AppException('runtime_stop_timeout', 'Mihomo 未能在超时内退出。');
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (_generation == generation && _pid == pid) {
        _markElevatedProcessExited(pid, generation);
      }
    } catch (_) {
      if (_generation == generation && _pid == pid) _setSnapshot(previous);
      rethrow;
    } finally {
      CloseHandle(terminate);
    }
  }

  Future<void> _watchExit(Process process) async {
    final generation = _generation;
    final code = await process.exitCode;
    if (_pid != process.pid || generation != _generation) return;
    final expectedStop = _snapshot.status == RuntimeStatus.stopping;
    _closeElevatedHandle();
    _pid = null;
    _setSnapshot(
      RuntimeSnapshot(
        status: expectedStop ? RuntimeStatus.stopped : RuntimeStatus.failed,
        message: expectedStop ? 'Mihomo 已停止。' : 'Mihomo 已退出，退出码：$code。',
      ),
    );
    logger.info('Mihomo 进程退出，pid=${process.pid}，code=$code');
  }

  int? _readExitCode(int handle) {
    final exitCode = calloc<Uint32>();
    try {
      if (GetExitCodeProcess(handle, exitCode) == 0) return null;
      return exitCode.value;
    } finally {
      calloc.free(exitCode);
    }
  }

  void _markElevatedProcessExited(int pid, int generation, [int? exitCode]) {
    if (_pid != pid || _generation != generation) return;
    final expectedStop = _snapshot.status == RuntimeStatus.stopping;
    _closeElevatedHandle();
    _pid = null;
    _setSnapshot(
      RuntimeSnapshot(
        status: expectedStop ? RuntimeStatus.stopped : RuntimeStatus.failed,
        message: expectedStop
            ? 'Mihomo 已停止。'
            : 'Mihomo 已退出${exitCode == null ? '' : '，退出码：$exitCode'}。',
      ),
    );
    logger.info(
      'Mihomo 进程退出，pid=$pid${exitCode == null ? '' : '，code=$exitCode'}',
    );
  }

  Future<void> _watchAttachedProcess(int pid, int generation) async {
    var queryFailureReported = false;
    while (_pid == pid && _generation == generation) {
      await Future<void>.delayed(const Duration(seconds: 1));
      if (_pid != pid || _generation != generation) return;
      final handle = _elevatedProcessHandle;
      if (handle != null) {
        final state = WaitForSingleObject(handle, 0);
        if (state == WAIT_TIMEOUT) {
          if (_snapshot.status == RuntimeStatus.unknown) {
            _setSnapshot(
              _snapshot.copyWith(
                status: RuntimeStatus.running,
                message: '已重新确认 Mihomo 进程运行中。',
              ),
            );
          }
          queryFailureReported = false;
          continue;
        }
        if (state == WAIT_OBJECT_0) {
          _markElevatedProcessExited(pid, generation, _readExitCode(handle));
          return;
        }
      }
      if (!queryFailureReported) {
        logger.warning('Mihomo 句柄查询失败，保留管理状态，pid=$pid');
        if (_snapshot.status != RuntimeStatus.stopping) {
          _setSnapshot(
            _snapshot.copyWith(
              status: RuntimeStatus.unknown,
              message: '进程状态暂时无法查询，管理记录已保留。',
            ),
          );
        }
        queryFailureReported = true;
      }
      final replacement = _openQueryHandle(pid);
      if (replacement != null) {
        final creation = _readCreationTime(replacement);
        if (creation != null && creation == _snapshot.creationTime) {
          _closeElevatedHandle();
          _elevatedProcessHandle = replacement;
          _attached = true;
        } else {
          CloseHandle(replacement);
          if (creation != null && _snapshot.creationTime != null) {
            _markElevatedProcessExited(pid, generation);
            return;
          }
        }
      }
    }
  }

  Future<_ElevatedProcess> _startElevated({
    required String corePath,
    required String runtimeDirectory,
    required String configPath,
  }) async {
    final verb = 'runas'.toNativeUtf16();
    final file = corePath.toNativeUtf16();
    final parameters =
        '-d ${_quoteArgument(runtimeDirectory)} -f ${_quoteArgument(configPath)}'
            .toNativeUtf16();
    final directory = runtimeDirectory.toNativeUtf16();
    final executeInfo = calloc<SHELLEXECUTEINFO>();
    try {
      executeInfo.ref
        ..cbSize = sizeOf<SHELLEXECUTEINFO>()
        ..fMask = _seeMaskNoCloseProcess
        ..hwnd = 0
        ..lpVerb = verb
        ..lpFile = file
        ..lpParameters = parameters
        ..lpDirectory = directory
        ..nShow = SW_HIDE;
      if (ShellExecuteEx(executeInfo) == 0) {
        final errorCode = GetLastError();
        if (errorCode == _errorCancelled) {
          throw const AppException('elevation_cancelled', '已取消启动 Mihomo。');
        }
        throw AppException(
          'elevation_failed',
          '无法以管理员权限启动 Mihomo（错误码 $errorCode）。',
        );
      }
      final handle = executeInfo.ref.hProcess;
      final pid = GetProcessId(handle);
      if (handle == 0 || pid == 0) {
        if (handle != 0) CloseHandle(handle);
        throw const AppException('elevation_failed', '无法获取 Mihomo 进程。');
      }
      return _ElevatedProcess(pid: pid, handle: handle);
    } finally {
      calloc.free(executeInfo);
      calloc.free(directory);
      calloc.free(parameters);
      calloc.free(file);
      calloc.free(verb);
    }
  }

  void _closeElevatedHandle() {
    final handle = _elevatedProcessHandle;
    _elevatedProcessHandle = null;
    if (handle != null && handle != 0) CloseHandle(handle);
  }

  void _listenOutput(Stream<List<int>> stream, {required bool error}) {
    stream.transform(utf8.decoder).transform(const LineSplitter()).listen((
      line,
    ) {
      final trimmed = line.trimRight();
      if (trimmed.isEmpty) return;
      if (error) {
        logger.error('mihomo stderr: $trimmed');
      } else {
        logger.info('mihomo: $trimmed');
      }
      onLog?.call(trimmed, error: error);
    });
  }

  void _setSnapshot(RuntimeSnapshot value) {
    _snapshot = value;
    onState?.call(value);
  }

  Future<int?> _findExternalMihomoPid(String corePath) async {
    try {
      final result = await Process.run('tasklist', <String>[
        '/FI',
        'IMAGENAME eq ${p.windows.basename(corePath)}',
        '/FO',
        'CSV',
        '/NH',
      ]).timeout(const Duration(seconds: 3));
      if (result.exitCode != 0) {
        throw const AppException('process_query_failed', '无法检查已有核心进程，请稍后重试。');
      }
      final output = result.stdout.toString();
      if (tasklistContainsPid(output, -1) == null &&
          !output.trimLeft().startsWith('"')) {
        throw const AppException('process_query_failed', '无法解析已有核心进程状态，请稍后重试。');
      }
      for (final line in result.stdout.toString().split(RegExp(r'\r?\n'))) {
        final match = RegExp(
          r'^"[^"]+"\s*,\s*"(\d+)"',
          caseSensitive: false,
        ).firstMatch(line.trim());
        if (match != null) return int.tryParse(match.group(1)!);
      }
    } catch (error) {
      logger.warning('检查外部核心进程失败：$error');
      rethrow;
    }
    return null;
  }

  Future<_ProcessDetails?> _readProcessDetails(int pid) async {
    try {
      final command =
          r'$p = Get-CimInstance Win32_Process -Filter "ProcessId = ' +
          pid.toString() +
          r'" -ErrorAction Stop; if ($null -ne $p) { $p | Select-Object Name,ProcessId,@{n="CreationDate";e={$_.CreationDate.ToUniversalTime().ToString("o")}},ExecutablePath,CommandLine | ConvertTo-Json -Compress }';
      final result = await Process.run('powershell.exe', <String>[
        '-NoLogo',
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        command,
      ]).timeout(const Duration(seconds: 5));
      if (result.exitCode != 0) return null;
      final output = result.stdout.toString().trim();
      if (output.isEmpty) return null;
      final value = jsonDecode(output);
      if (value is! Map) return null;
      return _ProcessDetails(
        name: value['Name'] as String?,
        pid: (value['ProcessId'] as num?)?.toInt(),
        startedAt: parseWindowsProcessDate(value['CreationDate']),
        executablePath: value['ExecutablePath'] as String?,
        commandLine: value['CommandLine'] as String?,
      );
    } catch (error) {
      logger.warning('读取 Mihomo 进程信息失败：$error');
      return null;
    }
  }

  static String _quoteArgument(String value) =>
      '"${value.replaceAll('"', r'\"')}"';
}

class _ElevatedProcess {
  const _ElevatedProcess({required this.pid, required this.handle});

  final int pid;
  final int handle;
}

const _seeMaskNoCloseProcess = 0x00000040;
const _errorCancelled = 1223;

class _ProcessDetails {
  const _ProcessDetails({
    required this.name,
    required this.pid,
    required this.startedAt,
    required this.executablePath,
    required this.commandLine,
  });

  final String? name;
  final int? pid;
  final DateTime? startedAt;
  final String? executablePath;
  final String? commandLine;
}

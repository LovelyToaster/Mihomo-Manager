import 'package:path/path.dart' as p;

import '../../domain/models/models.dart';

/// null means the command did not provide reliable evidence of absence.
bool? tasklistContainsPid(String output, int pid, {int exitCode = 0}) {
  if (exitCode != 0) return null;
  final rows = output.split(RegExp(r'\r?\n'));
  for (final row in rows) {
    final match = RegExp(r'^"[^"]+"\s*,\s*"(\d+)"').firstMatch(row.trim());
    if (match != null && int.tryParse(match.group(1)!) == pid) return true;
  }
  // tasklist localizes its informational no-match response. A successful
  // nonempty response with no CSV rows is its explicit no-match result.
  if (output.trim().isEmpty) return null;
  if (rows.any((row) => row.trimLeft().startsWith('"'))) return null;
  if (RegExp(
    r'^(INFO:|信息:|信息：|情報:)',
    caseSensitive: false,
  ).hasMatch(output.trim())) {
    return false;
  }
  return null;
}

DateTime? parseWindowsProcessDate(Object? value) {
  if (value is! String) return null;
  final match = RegExp(r'^/Date\((-?\d+)(?:[+-]\d{4})?\)/$').firstMatch(value);
  if (match != null) {
    return DateTime.fromMillisecondsSinceEpoch(
      int.parse(match.group(1)!),
      isUtc: true,
    );
  }
  return DateTime.tryParse(value)?.toUtc();
}

String windowsPathKey(String value) => p.windows.normalize(value).toLowerCase();

bool commandMatchesProfile(String command, ManagedRuntimeState managed) {
  final args = RegExp(
    r'"([^"]*)"|(\S+)',
  ).allMatches(command).map((m) => m.group(1) ?? m.group(2)!).toList();
  bool hasArgument(String flag, String expected) {
    for (var i = 1; i + 1 < args.length; i++) {
      if (args[i] == flag &&
          windowsPathKey(args[i + 1]) == windowsPathKey(expected)) {
        return true;
      }
    }
    return false;
  }

  return args.isNotEmpty &&
      windowsPathKey(args.first) == windowsPathKey(managed.corePath) &&
      hasArgument('-d', managed.workDir) &&
      hasArgument('-f', managed.configPath);
}

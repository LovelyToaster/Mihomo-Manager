import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

class AppLogger {
  AppLogger(this.directory);

  final Directory directory;
  Future<void> _tail = Future<void>.value();

  void info(String message) => _write('INFO', message);
  void warning(String message) => _write('WARN', message);
  void error(String message, [Object? error]) {
    final suffix = error == null ? '' : ' | ${_redact(error.toString())}';
    _write('ERROR', '$message$suffix');
  }

  void _write(String level, String message) {
    final line =
        '${DateTime.now().toIso8601String()} [$level] ${_redact(message)}\n';
    _tail = _tail.then((_) async {
      try {
        await directory.create(recursive: true);
        final file = File(p.join(directory.path, 'app.log'));
        await file.writeAsString(line, mode: FileMode.append, flush: true);
      } catch (_) {
        // Logging must never break a user operation.
      }
    });
  }

  String _redact(String input) {
    var value = input;
    value = value.replaceAll(
      RegExp(r'(authorization\s*:\s*bearer\s+)[^\s]+', caseSensitive: false),
      r'\1[REDACTED]',
    );
    value = value.replaceAll(
      RegExp(r'(secret\s*[:=]\s*)[^\s,]+', caseSensitive: false),
      r'\1[REDACTED]',
    );
    value = value.replaceAll(
      RegExp(r'(password\s*[:=]\s*)[^\s,]+', caseSensitive: false),
      r'\1[REDACTED]',
    );
    return value;
  }
}

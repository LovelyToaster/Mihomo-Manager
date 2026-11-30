import 'package:flutter/services.dart';

class AndroidDocumentAccess {
  const AndroidDocumentAccess();

  static const MethodChannel _channel = MethodChannel(
    'mihomo_manager/platform',
  );

  Future<String?> importFile(String workspacePath) async {
    return _channel.invokeMethod<String>('pickAndCopyFile', <String, Object?>{
      'workspace': workspacePath,
    });
  }

  Future<String?> importBundle(String stagingPath) async {
    return _channel.invokeMethod<String>('pickAndCopyBundle', <String, Object?>{
      'workspace': stagingPath,
    });
  }

  Future<bool> exportFile(
    String sourcePath, {
    required String suggestedName,
  }) async {
    final result = await _channel.invokeMethod<bool>(
      'exportFile',
      <String, Object?>{
        'sourcePath': sourcePath,
        'suggestedName': suggestedName,
      },
    );
    return result == true;
  }

  Future<List<String>> importDirectory(String workspacePath) async {
    final result = await _channel.invokeMethod<List<dynamic>>(
      'pickAndCopyDirectory',
      <String, Object?>{'workspace': workspacePath},
    );
    return (result ?? const <dynamic>[]).whereType<String>().toList();
  }
}

import 'package:flutter/services.dart';

import '../../core/errors/app_exception.dart';
import 'secret_store.dart';

class AndroidSecretStore implements SecretStore {
  const AndroidSecretStore();

  static const MethodChannel _channel = MethodChannel(
    'mihomo_manager/platform',
  );

  @override
  Future<void> write(String key, String value) async {
    try {
      await _channel.invokeMethod<void>('secretWrite', {
        'key': key,
        'value': value,
      });
    } on PlatformException catch (error) {
      throw AppException(
        'android_secret_store_failed',
        error.message ?? 'Android 安全存储写入失败。',
        cause: error,
      );
    }
  }

  @override
  Future<String?> read(String key) async {
    try {
      return await _channel.invokeMethod<String>('secretRead', {'key': key});
    } on PlatformException catch (error) {
      throw AppException(
        'android_secret_store_failed',
        error.message ?? 'Android 安全存储读取失败。',
        cause: error,
      );
    }
  }

  @override
  Future<void> delete(String key) async {
    try {
      await _channel.invokeMethod<void>('secretDelete', {'key': key});
    } on PlatformException catch (error) {
      throw AppException(
        'android_secret_store_failed',
        error.message ?? 'Android 安全存储删除失败。',
        cause: error,
      );
    }
  }
}

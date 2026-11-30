import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

import '../../core/errors/app_exception.dart';
import 'secret_store.dart';

class CredentialStore implements SecretStore {
  @override
  Future<void> write(String key, String value) async {
    _ensureWindows();
    final target = key.toNativeUtf16();
    final username = 'Mihomo Manager'.toNativeUtf16();
    final bytes = utf8.encode(value);
    final blob = calloc<Uint8>(bytes.length);
    final credential = calloc<CREDENTIAL>();
    try {
      blob.asTypedList(bytes.length).setAll(0, bytes);
      credential.ref
        ..Flags = 0
        ..Type = CRED_TYPE_GENERIC
        ..TargetName = target
        ..Comment = nullptr.cast<Utf16>()
        ..CredentialBlobSize = bytes.length
        ..CredentialBlob = blob
        ..Persist = CRED_PERSIST_LOCAL_MACHINE
        ..AttributeCount = 0
        ..Attributes = nullptr.cast<CREDENTIAL_ATTRIBUTE>()
        ..TargetAlias = nullptr.cast<Utf16>()
        ..UserName = username;
      if (CredWrite(credential, 0) == 0) {
        throw AppException(
          'credential_write_failed',
          '写入 Windows 凭据存储失败（错误码 ${GetLastError()}）。',
        );
      }
    } finally {
      calloc.free(credential);
      calloc.free(blob);
      calloc.free(username);
      calloc.free(target);
    }
  }

  @override
  Future<String?> read(String key) async {
    _ensureWindows();
    final target = key.toNativeUtf16();
    final result = calloc<Pointer<CREDENTIAL>>();
    try {
      if (CredRead(target, CRED_TYPE_GENERIC, 0, result) == 0) {
        final errorCode = GetLastError();
        if (errorCode == ERROR_NOT_FOUND) return null;
        throw AppException(
          'credential_read_failed',
          '读取 Windows 凭据存储失败（错误码 $errorCode）。',
        );
      }
      final credential = result.value;
      try {
        final bytes = credential.ref.CredentialBlob.asTypedList(
          credential.ref.CredentialBlobSize,
        );
        return utf8.decode(bytes, allowMalformed: false);
      } finally {
        CredFree(credential);
      }
    } finally {
      calloc.free(result);
      calloc.free(target);
    }
  }

  @override
  Future<void> delete(String key) async {
    _ensureWindows();
    final target = key.toNativeUtf16();
    try {
      final result = CredDelete(target, CRED_TYPE_GENERIC, 0);
      if (result == 0 && GetLastError() != ERROR_NOT_FOUND) {
        throw AppException(
          'credential_delete_failed',
          '删除 Windows 凭据存储失败（错误码 ${GetLastError()}）。',
        );
      }
    } finally {
      calloc.free(target);
    }
  }

  static void _ensureWindows() {
    if (!Platform.isWindows) {
      throw const AppException(
        'windows_only',
        'Windows Credential Manager 只在 Windows 平台可用。',
      );
    }
  }
}

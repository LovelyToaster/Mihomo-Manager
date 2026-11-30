import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

import '../../core/errors/app_exception.dart';

class AtomicFile {
  const AtomicFile._();

  static Future<void> replace({
    required File temporary,
    required File target,
  }) async {
    if (!await temporary.exists()) {
      throw AppException('atomic_source_missing', '临时文件不存在：${temporary.path}');
    }
    await target.parent.create(recursive: true);
    if (Platform.isWindows) {
      final source = temporary.path.toNativeUtf16();
      final destination = target.path.toNativeUtf16();
      try {
        final flags =
            MOVEFILE_REPLACE_EXISTING |
            MOVEFILE_WRITE_THROUGH |
            MOVEFILE_COPY_ALLOWED;
        final result = MoveFileEx(source, destination, flags);
        if (result == 0) {
          // MoveFileEx can report FALSE with ERROR_SUCCESS after the move has
          // already completed on some Windows file-system/filter stacks. Do
          // not roll back a replacement whose postconditions are satisfied.
          final errorCode = GetLastError();
          final sourceStillExists = await temporary.exists();
          final targetExists = await target.exists();
          if (errorCode == 0 && !sourceStillExists && targetExists) return;
          throw AppException(
            'atomic_replace_failed',
            '原子替换文件失败（错误码 $errorCode）。',
          );
        }
      } finally {
        calloc.free(source);
        calloc.free(destination);
      }
      return;
    }

    // Android uses POSIX rename to replace files on the same filesystem.
    // Do not unlink the destination first: a failed rename must keep it.
    await temporary.rename(target.path);
  }
}

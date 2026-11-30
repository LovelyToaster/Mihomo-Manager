import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/errors/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../domain/models/models.dart';
import '../../platform/files/atomic_file.dart';

class GeoService {
  GeoService(this.logger, {http.Client? client})
    : client = client ?? http.Client();

  final AppLogger logger;
  final http.Client client;

  static const int maxDownloadBytes = 512 * 1024 * 1024;

  Future<GeoStatus> downloadFromSources(
    ConfigSnapshot config,
    String directory,
  ) async {
    if (!config.isValid) {
      throw const AppException('geo_invalid_config', '配置无效，不能下载 Geo。');
    }
    final pending = config.geoFiles
        .where(
          (file) =>
              file.sourceUrl != null &&
              file.sourceUrl!.trim().isNotEmpty &&
              !file.exists,
        )
        .toList(growable: false);
    if (pending.isEmpty) {
      throw const AppException(
        'geo_source_missing',
        '没有检测到可下载的 Geo 资源。请先在配置中设置 geox-url。',
      );
    }

    final targetDirectory = Directory(directory);
    await targetDirectory.create(recursive: true);
    for (final file in pending) {
      await _downloadOne(file, targetDirectory);
    }
    logger.info(
      '已从 geox-url 下载 ${pending.length} 个 Geo 文件到 ${targetDirectory.path}',
    );
    return GeoStatus(message: '已下载 ${pending.length} 个 Geo 文件。');
  }

  Future<void> _downloadOne(GeoFileInfo file, Directory directory) async {
    final source = file.sourceUrl;
    if (source == null) return;
    final uri = Uri.tryParse(source.trim());
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      throw AppException('geo_url_invalid', 'Geo 地址不是 HTTP(S)：$source');
    }
    final name = p.basename(file.name);
    if (name != file.name || name.isEmpty || name == '.' || name == '..') {
      throw AppException('geo_filename_invalid', 'Geo 文件名无效：${file.name}');
    }
    final target = File(p.join(directory.path, name));
    final temporary = File('${target.path}.download.tmp');
    try {
      final request = http.Request('GET', uri)
        ..headers['Accept'] = 'application/octet-stream'
        ..headers['User-Agent'] = 'MihomoManager/1.0';
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 60));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.stream.drain<void>();
        throw AppException(
          'geo_download_failed',
          '下载 ${file.name} 失败：HTTP ${response.statusCode}。',
        );
      }
      final declaredLength = response.contentLength;
      if (declaredLength != null && declaredLength > maxDownloadBytes) {
        throw AppException(
          'geo_download_too_large',
          '${file.name} 超过 ${maxDownloadBytes ~/ 1024 ~/ 1024} MB 限制。',
        );
      }
      var received = 0;
      final sink = temporary.openWrite();
      try {
        await for (final chunk in response.stream) {
          received += chunk.length;
          if (received > maxDownloadBytes) {
            throw const AppException('geo_download_too_large', 'Geo 文件超过大小限制。');
          }
          sink.add(chunk);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      await AtomicFile.replace(temporary: temporary, target: target);
    } catch (_) {
      if (await temporary.exists()) await temporary.delete();
      rethrow;
    }
  }
}

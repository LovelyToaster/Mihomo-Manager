import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../../core/errors/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../core/paths/app_paths.dart';
import '../../domain/models/models.dart';
import '../../platform/files/atomic_file.dart';

class CoreUpdateService {
  CoreUpdateService(this.paths, this.logger, {http.Client? client})
    : _client = client ?? http.Client();

  static const String releasesFeed =
      'https://github.com/MetaCubeX/mihomo/releases.atom';
  static const String expandedAssetsBase =
      'https://github.com/MetaCubeX/mihomo/releases/expanded_assets/';
  static const String githubBase = 'https://github.com';
  final AppPaths paths;
  final AppLogger logger;
  final http.Client _client;

  static const String _unknownVersion = '已安装（版本未知）';

  Future<List<CoreRelease>> findReleases({bool includeAlpha = false}) async {
    final response = await _client
        .get(Uri.parse(releasesFeed), headers: _githubHeaders)
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw AppException(
        'release_catalog_error',
        '读取 Mihomo 官方 Release 源失败：HTTP ${response.statusCode}。',
      );
    }

    final results = <CoreRelease>[];
    for (final entry in _parseReleaseFeed(response.body)) {
      if (!includeAlpha && entry.prerelease) continue;
      final assets = await _fetchExpandedAssets(entry.tag);
      final selected = _selectWindowsAsset(assets);
      if (selected == null) continue;
      final checksum = _readDigest(selected);
      results.add(
        CoreRelease(
          tag: entry.tag,
          name: entry.title.isEmpty ? entry.tag : entry.title,
          publishedAt: entry.updatedAt,
          downloadUrl: selected['browser_download_url']?.toString() ?? '',
          archiveName: selected['name']?.toString() ?? '',
          size: (selected['size'] as num?)?.toInt() ?? 0,
          expectedSha256: checksum,
          notesUrl:
              '$githubBase/MetaCubeX/mihomo/releases/tag/${Uri.encodeComponent(entry.tag)}',
        ),
      );
      // The application currently needs the newest matching release only.
      // Avoid fetching the large asset page for older releases unnecessarily.
      break;
    }
    results.sort(
      (a, b) => (b.publishedAt ?? DateTime(1970)).compareTo(
        a.publishedAt ?? DateTime(1970),
      ),
    );
    return results;
  }

  static const Map<String, String> _githubHeaders = <String, String>{
    'Accept': 'application/atom+xml, text/html;q=0.9, */*;q=0.8',
    'User-Agent': 'MihomoManager',
  };

  Future<List<Map<String, dynamic>>> _fetchExpandedAssets(String tag) async {
    final uri = Uri.parse('$expandedAssetsBase${Uri.encodeComponent(tag)}');
    final response = await _client
        .get(uri, headers: _githubHeaders)
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw AppException(
        'release_assets_error',
        '读取 Mihomo Release 资源失败：HTTP ${response.statusCode}。',
      );
    }
    return _parseExpandedAssets(response.body);
  }

  static List<_ReleaseFeedEntry> _parseReleaseFeed(String body) {
    try {
      final document = XmlDocument.parse(body);
      final entries = <_ReleaseFeedEntry>[];
      for (final entry in document.descendants.whereType<XmlElement>().where(
        (element) => element.localName == 'entry',
      )) {
        final title = _elementText(entry, 'title') ?? '';
        final updated = DateTime.tryParse(_elementText(entry, 'updated') ?? '');
        final link = entry.children
            .whereType<XmlElement>()
            .where((element) => element.localName == 'link')
            .map((element) => element.getAttribute('href'))
            .whereType<String>()
            .firstOrNull;
        final tag = link == null ? '' : Uri.parse(link).pathSegments.last;
        if (tag.isEmpty) continue;
        entries.add(
          _ReleaseFeedEntry(
            tag: Uri.decodeComponent(tag),
            title: title.trim(),
            updatedAt: updated,
            prerelease: !_isStableTag(tag),
          ),
        );
      }
      return entries;
    } on XmlException catch (error) {
      throw AppException(
        'release_catalog_invalid',
        '官方 Release Atom 返回格式无效：$error',
      );
    }
  }

  static List<Map<String, dynamic>> _parseExpandedAssets(String html) {
    final assets = <Map<String, dynamic>>[];
    final linkPattern = RegExp(
      r'''href="([^"]*/MetaCubeX/mihomo/releases/download/[^"]+)"''',
    );
    for (final match in linkPattern.allMatches(html)) {
      final rawHref = _decodeHtml(match.group(1)!);
      final rowStart = html.lastIndexOf('<li', match.start);
      final rowEnd = html.indexOf('</li>', match.end);
      if (rowStart < 0 || rowEnd < 0) continue;
      final row = html.substring(rowStart, rowEnd);
      final downloadUri = rawHref.startsWith('http')
          ? Uri.parse(rawHref)
          : Uri.parse('$githubBase$rawHref');
      if (downloadUri.pathSegments.isEmpty) continue;
      final name = Uri.decodeComponent(downloadUri.pathSegments.last);
      final digest = RegExp(
        r'sha256:([a-fA-F0-9]{64})',
      ).firstMatch(row)?.group(1);
      assets.add(<String, dynamic>{
        'name': name,
        'browser_download_url': downloadUri.toString(),
        'digest': digest == null ? null : 'sha256:$digest',
        'size': _parseAssetSize(row),
      });
    }
    return assets;
  }

  static int _parseAssetSize(String row) {
    final match = RegExp(
      r'>\s*([\d.]+)\s*(B|KB|MB|GB)\s*<',
      caseSensitive: false,
    ).firstMatch(row);
    if (match == null) return 0;
    final value = double.tryParse(match.group(1)!) ?? 0;
    final unit = match.group(2)!.toUpperCase();
    final multiplier = switch (unit) {
      'GB' => 1024 * 1024 * 1024,
      'MB' => 1024 * 1024,
      'KB' => 1024,
      _ => 1,
    };
    return (value * multiplier).round();
  }

  static bool _isStableTag(String tag) =>
      RegExp(r'^v?\d+\.\d+\.\d+$').hasMatch(Uri.decodeComponent(tag));

  static String? _elementText(XmlElement parent, String localName) {
    for (final element in parent.descendants.whereType<XmlElement>()) {
      if (element.localName == localName) return element.innerText.trim();
    }
    return null;
  }

  static String _decodeHtml(String value) => value
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#x2F;', '/')
      .replaceAll('&#47;', '/');

  Future<String> localCoreVersion(String corePath) async {
    if (Platform.isAndroid) {
      try {
        final bundled = (await rootBundle.loadString(
          'assets/mihomo.version',
        )).trim();
        if (bundled.isNotEmpty) return bundled;
      } catch (error) {
        logger.warning('读取 APK 内置 Mihomo 版本失败：$error');
      }
      return _unknownVersion;
    }
    final file = File(corePath);
    if (!await file.exists()) return '未安装';
    try {
      final result = await Process.run(corePath, const <String>[
        '-v',
      ]).timeout(const Duration(seconds: 5));
      final output = '${result.stdout}\n${result.stderr}'.trim();
      final match = RegExp(
        r'v?\d+\.\d+\.\d+(?:[-+][\w.-]+)?',
      ).firstMatch(output);
      if (match != null) return match.group(0)!;
    } catch (error) {
      logger.warning('读取本地 Mihomo 版本失败：$error');
    }
    return _unknownVersion;
  }

  Future<StagedCore> downloadAndStage(CoreRelease release) async {
    if (!release.hasChecksum) {
      throw const AppException(
        'release_checksum_missing',
        '官方 Release 没有可用的 SHA-256 摘要，已阻止安装。',
      );
    }
    await paths.staging.create(recursive: true);
    final safeName = release.archiveName.replaceAll(
      RegExp(r'[^A-Za-z0-9._-]'),
      '_',
    );
    final archivePath = File(p.join(paths.staging.path, '$safeName.download'));
    final response = await _client
        .send(
          http.Request('GET', Uri.parse(release.downloadUrl))
            ..headers.addAll(const <String, String>{
              'User-Agent': 'MihomoManager',
              'Accept': 'application/octet-stream',
            }),
        )
        .timeout(const Duration(seconds: 30));
    if (response.statusCode != 200) {
      throw AppException(
        'core_download_error',
        '下载 Mihomo 核心失败：HTTP ${response.statusCode}。',
      );
    }
    var bytesWritten = 0;
    final sink = archivePath.openWrite();
    try {
      await for (final chunk in response.stream) {
        bytesWritten += chunk.length;
        if (bytesWritten > 300 * 1024 * 1024) {
          throw const AppException(
            'core_download_too_large',
            '核心下载文件超过 300 MB 限制。',
          );
        }
        sink.add(chunk);
      }
    } finally {
      await sink.close();
    }
    final actualHash = await _hashFile(archivePath);
    final expected = await _expectedHash(release);
    if (expected == null ||
        actualHash.toLowerCase() != expected.toLowerCase()) {
      await _safeDelete(archivePath);
      throw AppException(
        'core_checksum_failed',
        '核心 SHA-256 校验失败。期望 ${expected ?? '未提供'}，实际 $actualHash。',
      );
    }

    final extractDirectory = Directory(
      p.join(
        paths.staging.path,
        'core-${DateTime.now().millisecondsSinceEpoch}',
      ),
    );
    await extractDirectory.create(recursive: true);
    final stagedBinary = await _extractBinary(
      archivePath,
      extractDirectory,
      release.archiveName,
    );
    logger.info('核心下载和 SHA-256 校验完成：${release.tag}');
    return StagedCore(
      archive: archivePath,
      binary: stagedBinary,
      release: release,
    );
  }

  Future<CoreReplacement> replaceCore({
    required File stagedBinary,
    required String corePath,
  }) async {
    final target = File(corePath);
    await target.parent.create(recursive: true);
    final backup = File('$corePath.bak');
    final backupExists = await target.exists();
    if (backupExists) {
      await _safeDelete(backup);
      await target.copy(backup.path);
    }
    try {
      await AtomicFile.replace(temporary: stagedBinary, target: target);
      return CoreReplacement(
        target: target,
        backup: backup,
        hadBackup: backupExists,
      );
    } catch (error) {
      if (backupExists && await backup.exists()) {
        await _safeDelete(target);
        await backup.copy(target.path);
      }
      throw AppException(
        'core_replace_failed',
        '替换 Mihomo 核心失败：$error',
        cause: error,
      );
    }
  }

  Future<void> rollback(CoreReplacement replacement) async {
    if (!replacement.hadBackup || !await replacement.backup.exists()) return;
    await _safeDelete(replacement.target);
    await replacement.backup.copy(replacement.target.path);
    logger.warning('已从备份恢复 Mihomo 核心');
  }

  Future<String?> _expectedHash(CoreRelease release) async {
    if (release.expectedSha256 != null) return release.expectedSha256;
    final url = release.checksumUrl;
    if (url == null) return null;
    final response = await _client
        .get(Uri.parse(url), headers: _githubHeaders)
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) return null;
    for (final line in response.body.split(RegExp(r'\r?\n'))) {
      if (!line.contains(release.archiveName)) continue;
      final match = RegExp(r'\b[a-fA-F0-9]{64}\b').firstMatch(line);
      if (match != null) return match.group(0);
    }
    final onlyDigest = RegExp(
      r'\b[a-fA-F0-9]{64}\b',
    ).allMatches(response.body).toList(growable: false);
    return onlyDigest.length == 1 ? onlyDigest.single.group(0) : null;
  }

  Future<File> _extractBinary(
    File archiveFile,
    Directory destination,
    String archiveName,
  ) async {
    final bytes = await archiveFile.readAsBytes();
    final lower = archiveName.toLowerCase();
    const outputName = 'mihomo.exe';
    if (lower.endsWith('.exe')) {
      final output = File(p.join(destination.path, outputName));
      await output.writeAsBytes(bytes, flush: true);
      return output;
    }
    if (lower.endsWith('.zip')) {
      final archive = ZipDecoder().decodeBytes(bytes);
      for (final entry in archive) {
        final entryName = entry.name.toLowerCase();
        final isBinary = entryName.endsWith('.exe');
        if (!entry.isFile || !isBinary) {
          continue;
        }
        final output = File(p.join(destination.path, outputName));
        await output.writeAsBytes(entry.content as List<int>, flush: true);
        return output;
      }
    }
    if (lower.endsWith('.gz')) {
      final output = File(p.join(destination.path, outputName));
      await output.writeAsBytes(GZipCodec().decode(bytes), flush: true);
      return output;
    }
    throw const AppException(
      'core_archive_invalid',
      'Release 资源中没有找到当前平台的 Mihomo 可执行文件。',
    );
  }

  static Map<String, dynamic>? _selectWindowsAsset(List<Map> assets) {
    final candidates = assets.where((asset) {
      final name = asset['name']?.toString().toLowerCase() ?? '';
      return name.contains('windows-amd64') &&
          (name.endsWith('.zip') ||
              name.endsWith('.gz') ||
              name.endsWith('.exe'));
    }).toList();
    if (candidates.isEmpty) return null;
    candidates.sort((a, b) {
      final aName = a['name']?.toString().toLowerCase() ?? '';
      final bName = b['name']?.toString().toLowerCase() ?? '';
      final aPriority = _windowsAssetPriority(aName);
      final bPriority = _windowsAssetPriority(bName);
      final priority = aPriority.compareTo(bPriority);
      return priority == 0 ? aName.compareTo(bName) : priority;
    });
    return Map<String, dynamic>.from(candidates.first);
  }

  static int _windowsAssetPriority(String name) {
    if (name.contains('-v1-') && !name.contains('-go')) return 0;
    if (name.contains('-go')) return 2;
    if (name.contains('compatible')) return 3;
    return 1;
  }

  static String? _readDigest(Map<String, dynamic> asset) {
    final digest = asset['digest']?.toString();
    if (digest == null) return null;
    final match = RegExp(r'([a-fA-F0-9]{64})').firstMatch(digest);
    return match?.group(1);
  }

  static Future<String> _hashFile(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  static Future<void> _safeDelete(File file) async {
    if (await file.exists()) await file.delete();
  }
}

class _ReleaseFeedEntry {
  const _ReleaseFeedEntry({
    required this.tag,
    required this.title,
    required this.updatedAt,
    required this.prerelease,
  });

  final String tag;
  final String title;
  final DateTime? updatedAt;
  final bool prerelease;
}

class StagedCore {
  const StagedCore({
    required this.archive,
    required this.binary,
    required this.release,
  });

  final File archive;
  final File binary;
  final CoreRelease release;
}

class CoreReplacement {
  const CoreReplacement({
    required this.target,
    required this.backup,
    required this.hadBackup,
  });

  final File target;
  final File backup;
  final bool hadBackup;
}

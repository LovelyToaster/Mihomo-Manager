import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../../core/errors/app_exception.dart';

enum AppUpdateTarget {
  windows('windows-x64-setup.exe'),
  android('android-arm64.apk');

  const AppUpdateTarget(this.suffix);
  final String suffix;
}

class AppRelease {
  const AppRelease({
    required this.version,
    required this.notes,
    required this.assetName,
    required this.url,
    required this.size,
    required this.digest,
    this.buildNumber,
  });

  final String version;
  final String notes;
  final String assetName;
  final Uri url;
  final int size;
  final String digest;
  final int? buildNumber;
}

class AppUpdateService {
  AppUpdateService({
    required this.repository,
    required this.currentVersion,
    required this.target,
    required this.staging,
    this.currentBuild = 0,
    this.nativeVersion = '',
    http.Client? client,
  }) : _client = client ?? http.Client();

  static final _repository = RegExp(r'^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$');
  static final _version = RegExp(
    r'^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$',
  );
  static final _digest = RegExp(r'^sha256:([0-9a-f]{64})$');
  static final _coreTag = RegExp(
    r'^android-v([0-9]+\.[0-9]+\.[0-9]+)-b([1-9][0-9]*)-core-(v[0-9]+\.[0-9]+\.[0-9]+)$',
  );
  static final _buildMarker = RegExp(
    r'<!-- mihomo-manager-build:([0-9]+);core:(v[0-9]+\.[0-9]+\.[0-9]+) -->',
  );
  static const _assetHosts = {
    'github.com',
    'release-assets.githubusercontent.com',
    'objects.githubusercontent.com',
  };
  static const _timeout = Duration(seconds: 30);

  final String repository;
  final String currentVersion;
  final int currentBuild;
  final String nativeVersion;
  final AppUpdateTarget target;
  final Directory staging;
  final http.Client _client;

  bool get configured =>
      _repository.hasMatch(repository) && _version.hasMatch(currentVersion);

  String get installedVersion =>
      nativeVersion.isEmpty ? currentVersion : nativeVersion;

  Future<AppRelease?> check() async {
    if (!configured) return null;
    final response = await _fetch('/latest');
    final release = jsonDecode(utf8.decode(response.bodyBytes));
    if (release is! Map ||
        release['draft'] != false ||
        release['prerelease'] != false) {
      throw const AppException('release_invalid', '更新源返回了无效的正式版本。');
    }
    final tag = release['tag_name'];
    if (tag is! String ||
        !tag.startsWith('v') ||
        !_version.hasMatch(tag.substring(1))) {
      throw const AppException('release_invalid', '更新版本格式无效。');
    }
    final version = tag.substring(1);
    final stableCode = _buildNumber(release);
    final newer = _isNewer(version, currentVersion);
    if (target == AppUpdateTarget.android &&
        currentBuild > 0 &&
        (newer || version == currentVersion)) {
      if (stableCode == null) {
        throw const AppException('release_invalid', '正式版缺少 Android 构建号。');
      }
      final core = await _latestCore(version, stableCode);
      if (core != null) return core;
      if (stableCode <= currentBuild) return null;
      return _readAsset(release, tag, version, stableCode);
    }
    return newer ? _readAsset(release, tag, version, stableCode) : null;
  }

  Future<AppRelease?> _latestCore(String version, int stableCode) async {
    Map? best;
    var bestBuild = currentBuild > stableCode ? currentBuild : stableCode;
    String? bestTag;
    String? bestVersion;
    var page = 1;
    while (true) {
      final response = await _fetch('', {'per_page': '100', 'page': '$page'});
      final releases = jsonDecode(utf8.decode(response.bodyBytes));
      if (releases is! List) {
        throw const AppException('release_invalid', '更新源返回了无效的内核版本列表。');
      }
      for (final release in releases.whereType<Map>()) {
        final tag = release['tag_name'];
        if (tag is! String ||
            release['draft'] != false ||
            release['prerelease'] != true) {
          continue;
        }
        final match = _coreTag.firstMatch(tag);
        if (match == null || match[1] != version) continue;
        final build = int.tryParse(match[2]!);
        final body = release['body'];
        if (build == null ||
            build <= bestBuild ||
            _buildNumber(release) != build ||
            body is! String ||
            _buildMarker.firstMatch(body)?[2] != match[3]) {
          continue;
        }
        best = release;
        bestBuild = build;
        bestTag = tag;
        bestVersion = '$version-${match[3]}';
      }
      if (response.headers['link']?.contains('rel="next"') != true) break;
      page++;
    }
    return best == null
        ? null
        : _readAsset(best, bestTag!, bestVersion!, bestBuild);
  }

  int? _buildNumber(Map release) {
    final body = release['body'];
    final match = body is String ? _buildMarker.firstMatch(body) : null;
    final value = match == null ? null : int.tryParse(match[1]!);
    return value != null && value > 0 && value <= 2100000000 ? value : null;
  }

  Future<http.Response> _fetch(
    String endpoint, [
    Map<String, String>? query,
  ]) async {
    final uri = Uri.https(
      'api.github.com',
      '/repos/$repository/releases$endpoint',
      query,
    );
    final response = await _client
        .get(uri, headers: {'Accept': 'application/vnd.github+json'})
        .timeout(_timeout);
    if (response.statusCode == 404) {
      throw const AppException('release_unavailable', '发布仓库不可访问或尚未发布正式版本。');
    }
    if (response.statusCode != 200) {
      throw AppException(
        'release_unavailable',
        '检查应用更新失败（HTTP ${response.statusCode}）。',
      );
    }
    return response;
  }

  AppRelease _readAsset(
    Map release,
    String tag,
    String version,
    int? buildNumber,
  ) {
    final name = 'MihomoManager-$version-${target.suffix}';
    final assets = release['assets'];
    final matching = assets is List
        ? assets
              .whereType<Map>()
              .where((asset) => asset['name'] == name)
              .toList()
        : <Map>[];
    if (matching.length != 1) {
      throw const AppException('release_asset_missing', '正式版本缺少唯一匹配的安装包。');
    }
    final asset = matching.single;
    final size = asset['size'];
    final digest = _digest.firstMatch(asset['digest']?.toString() ?? '');
    final url = Uri.tryParse(asset['browser_download_url']?.toString() ?? '');
    final expected = Uri.https(
      'github.com',
      '/$repository/releases/download/$tag/$name',
    );
    if (size is! int ||
        size <= 0 ||
        size > 1024 * 1024 * 1024 ||
        digest == null ||
        url != expected ||
        asset['state'] != 'uploaded') {
      throw const AppException(
        'release_asset_invalid',
        '安装包地址、长度或 SHA-256 无效。',
      );
    }
    return AppRelease(
      version: version,
      notes: release['body'] is String
          ? (release['body'] as String)
                .replaceAll(RegExp(r'<!--[\s\S]*?-->'), '')
                .trim()
          : '',
      assetName: name,
      url: expected,
      size: size,
      digest: digest[1]!,
      buildNumber: buildNumber,
    );
  }

  Future<File> download(
    AppRelease release, {
    required void Function(int bytes) onProgress,
    required bool Function() cancelled,
  }) async {
    await staging.create(recursive: true);
    final destination = await staging.createTemp('download-');
    final file = File(p.join(destination.path, release.assetName));
    try {
      final response = await _getAsset(release.url);
      final output = await file.open(mode: FileMode.write);
      var bytes = 0;
      try {
        await for (final chunk in response.stream.timeout(_timeout)) {
          if (cancelled()) {
            throw const AppException('update_cancelled', '已取消下载。');
          }
          bytes += chunk.length;
          if (bytes > release.size) {
            throw const AppException('update_size', '安装包长度与发布记录不符。');
          }
          await output.writeFrom(chunk);
          onProgress(bytes);
        }
      } finally {
        await output.close();
      }
      if (cancelled()) {
        throw const AppException('update_cancelled', '已取消下载。');
      }
      await verify(file, release);
      return file;
    } catch (_) {
      await destination.delete(recursive: true);
      rethrow;
    }
  }

  Future<void> verify(File file, AppRelease release) async {
    if (await file.length() != release.size ||
        (await sha256.bind(file.openRead()).first).toString() !=
            release.digest) {
      throw const AppException('update_checksum', '安装包大小或 SHA-256 不符，请重新下载。');
    }
  }

  Future<http.StreamedResponse> _getAsset(Uri initial) async {
    var uri = initial;
    for (var redirects = 0; redirects <= 4; redirects++) {
      if (uri.scheme != 'https' ||
          !_assetHosts.contains(uri.host) ||
          uri.port != 443 ||
          uri.userInfo.isNotEmpty) {
        break;
      }
      final request = http.Request('GET', uri)..followRedirects = false;
      final response = await _client.send(request).timeout(_timeout);
      if (response.statusCode == 200) return response;
      await response.stream.listen(null).cancel();
      if (![301, 302, 303, 307, 308].contains(response.statusCode)) {
        throw AppException(
          'update_download',
          '下载安装包失败（HTTP ${response.statusCode}）。',
        );
      }
      final location = response.headers['location'];
      if (location == null) break;
      uri = uri.resolve(location);
    }
    throw const AppException('update_redirect', '安装包下载跳转到未受信任的地址。');
  }

  bool _isNewer(String next, String current) {
    final left = next.split('.').map(BigInt.parse).toList();
    final right = current.split('.').map(BigInt.parse).toList();
    for (var index = 0; index < left.length; index++) {
      final comparison = left[index].compareTo(right[index]);
      if (comparison != 0) return comparison > 0;
    }
    return false;
  }

  void close() => _client.close();
}

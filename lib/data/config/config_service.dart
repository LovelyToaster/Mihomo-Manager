import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../../core/errors/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../domain/models/models.dart';
import '../../platform/files/atomic_file.dart';

class ConfigService {
  ConfigService(this.logger);

  static const int maxConfigBytes = 16 * 1024 * 1024;
  final AppLogger logger;

  Future<List<Profile>> importDirectory(
    String sourceDirectory,
    Directory workspace,
  ) async {
    final source = Directory(p.normalize(sourceDirectory));
    if (!await source.exists()) {
      throw const AppException('config_directory_missing', '配置目录不存在。');
    }
    if (_isSamePath(source.path, workspace.path)) {
      return (await discoverProfiles(source.path))
          .map((profile) => profile.copyWith(workDir: source.path))
          .toList(growable: false);
    }
    if (_isSameOrInside(workspace.path, source.path)) {
      throw const AppException('config_import_invalid', '不能导入包含应用私有工作目录的上级目录。');
    }
    final sourceProfiles = await discoverProfiles(source.path);
    final files = await source
        .list(recursive: true, followLinks: false)
        .where((entity) => entity is File)
        .toList();
    await workspace.create(recursive: true);

    final target = _isSameOrInside(source.path, workspace.path)
        ? source
        : await _directoryImportTarget(source, workspace, files);
    for (final entity in files) {
      if (entity is! File) continue;
      final relative = p.relative(entity.path, from: source.path);
      final targetFile = File(p.join(target.path, relative));
      await _copyIfMissingOrEqual(entity, targetFile);
    }

    return sourceProfiles
        .map(
          (profile) => profile.copyWith(
            configPath: p.join(
              target.path,
              p.relative(profile.configPath, from: source.path),
            ),
            workDir: target.path,
          ),
        )
        .toList(growable: false);
  }

  Future<Profile> importFile(
    String sourcePath,
    Directory workspace, {
    String? displayName,
  }) async {
    final source = File(p.normalize(sourcePath));
    if (!await source.exists()) {
      throw AppException('config_missing', '找不到配置文件：$sourcePath');
    }
    await workspace.create(recursive: true);
    final id = profileIdForPath(source.path);
    final extension = p.extension(source.path);
    final stem = p.basenameWithoutExtension(source.path);
    var target = File(p.join(workspace.path, p.basename(source.path)));
    if (await target.exists() && !await _filesEqual(source, target)) {
      target = File(
        p.join(workspace.path, '$stem-${id.substring(0, 8)}$extension'),
      );
    }
    await _copyIfMissingOrEqual(source, target);
    return Profile(
      id: id,
      displayName: displayName ?? stem,
      configPath: target.path,
      workDir: workspace.path,
    );
  }

  Future<Profile> importBytes(
    String sourceName,
    List<int> bytes,
    Directory workspace, {
    String? displayName,
  }) async {
    await workspace.create(recursive: true);
    final rawName = p.basename(sourceName.replaceAll('\\', '/'));
    final sanitizedName = rawName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final baseName = sanitizedName.trim().isEmpty
        ? 'config.yaml'
        : sanitizedName.trim();
    final extension = p.extension(baseName).isEmpty
        ? '.yaml'
        : p.extension(baseName);
    final stem = p.basenameWithoutExtension(baseName);
    final digest = sha256.convert(bytes).toString();
    var target = File(p.join(workspace.path, baseName));
    if (await target.exists() && await _hashFile(target) != digest) {
      var suffix = digest.substring(0, 8);
      target = File(p.join(workspace.path, '$stem-$suffix$extension'));
      var index = 2;
      while (await target.exists() && await _hashFile(target) != digest) {
        target = File(p.join(workspace.path, '$stem-$suffix-$index$extension'));
        index++;
      }
    }
    if (!await target.exists()) {
      final temporary = File('${target.path}.import.tmp');
      if (await temporary.exists()) await temporary.delete();
      await temporary.writeAsBytes(bytes, flush: true);
      await AtomicFile.replace(temporary: temporary, target: target);
    }
    return Profile(
      id: profileIdForPath(target.path),
      displayName: displayName ?? p.basenameWithoutExtension(baseName),
      configPath: target.path,
      workDir: workspace.path,
    );
  }

  Future<List<Profile>> discoverProfiles(String directoryPath) async {
    final directory = Directory(directoryPath);
    if (!await directory.exists()) {
      throw const AppException('config_directory_missing', '配置目录不存在。');
    }
    final files = await directory
        .list(followLinks: false)
        .where((entity) => entity is File && _isYaml(entity.path))
        .map((entity) => entity.path)
        .toList();
    files.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return files
        .map(
          (path) => Profile(
            id: profileIdForPath(path),
            displayName: p.basenameWithoutExtension(path),
            configPath: path,
            workDir: p.dirname(path),
          ),
        )
        .toList(growable: false);
  }

  Future<ConfigSnapshot> inspect(Profile profile) async {
    final file = File(profile.configPath);
    if (!await file.exists()) {
      return ConfigSnapshot(
        path: profile.configPath,
        workDir: profile.workDir,
        status: ConfigStatus.missing,
        size: 0,
        modifiedAt: null,
        sha256: '',
        error: '配置文件不存在。',
      );
    }
    try {
      final stat = await file.stat();
      if (stat.size > maxConfigBytes) {
        return ConfigSnapshot(
          path: profile.configPath,
          workDir: profile.workDir,
          status: ConfigStatus.unreadable,
          size: stat.size,
          modifiedAt: stat.modified,
          sha256: '',
          error: '配置文件超过 ${maxConfigBytes ~/ 1024 ~/ 1024} MB 限制。',
        );
      }
      final bytes = await file.readAsBytes();
      return inspectBytes(
        profile.configPath,
        profile.workDir,
        bytes,
        size: stat.size,
        modifiedAt: stat.modified,
      );
    } on FileSystemException catch (error) {
      return ConfigSnapshot(
        path: profile.configPath,
        workDir: profile.workDir,
        status: ConfigStatus.unreadable,
        size: 0,
        modifiedAt: null,
        sha256: '',
        error: '无法读取配置文件：${error.message}',
      );
    }
  }

  ConfigSnapshot inspectBytes(
    String path,
    String workDir,
    List<int> bytes, {
    int? size,
    DateTime? modifiedAt,
  }) {
    final digest = sha256.convert(bytes).toString();
    final actualSize = size ?? bytes.length;
    if (actualSize > maxConfigBytes) {
      return ConfigSnapshot(
        path: path,
        workDir: workDir,
        status: ConfigStatus.unreadable,
        size: actualSize,
        modifiedAt: modifiedAt,
        sha256: digest,
        error: '配置文件超过大小限制。',
      );
    }

    try {
      final text = utf8.decode(bytes, allowMalformed: false);
      final yaml = loadYaml(text);
      final fields = _readFields(yaml);
      return ConfigSnapshot(
        path: path,
        workDir: workDir,
        status: ConfigStatus.valid,
        size: actualSize,
        modifiedAt: modifiedAt,
        sha256: digest,
        geodataMode: fields.geodataMode,
        tunEnabled: fields.tunEnabled,
        geoAutoUpdate: fields.geoAutoUpdate,
        geoUpdateIntervalHours: fields.geoUpdateIntervalHours,
        geoxUrls: fields.geoxUrls,
        geoFiles: const <GeoFileInfo>[],
      );
    } on YamlException catch (error) {
      return ConfigSnapshot(
        path: path,
        workDir: workDir,
        status: ConfigStatus.invalidYaml,
        size: actualSize,
        modifiedAt: modifiedAt,
        sha256: digest,
        error: 'YAML 语法错误：${error.message}',
      );
    } on FormatException catch (error) {
      return ConfigSnapshot(
        path: path,
        workDir: workDir,
        status: ConfigStatus.invalidYaml,
        size: actualSize,
        modifiedAt: modifiedAt,
        sha256: digest,
        error: '配置不是有效 UTF-8：${error.message}',
      );
    } catch (error) {
      logger.error('解析配置失败', error);
      return ConfigSnapshot(
        path: path,
        workDir: workDir,
        status: ConfigStatus.invalidYaml,
        size: actualSize,
        modifiedAt: modifiedAt,
        sha256: digest,
        error: '无法解析配置：$error',
      );
    }
  }

  Future<ConfigSnapshot> withGeoFiles(
    ConfigSnapshot snapshot, {
    String? directory,
  }) async {
    if (!snapshot.isValid) return snapshot;
    final datMode = snapshot.geodataMode?.toLowerCase() == 'true';
    final sources = <String, String?>{
      if (datMode) 'geoip.dat': null,
      if (!datMode) ...<String, String?>{
        'country.mmdb': null,
        'geoip.metadb': null,
        'GeoLite2-ASN.mmdb': null,
      },
      'geosite.dat': null,
    };
    for (final entry in snapshot.geoxUrls.entries) {
      sources[_geoFileName(entry.key, entry.value)] = entry.value;
    }
    final targetDirectory = directory ?? snapshot.workDir;
    final files = <GeoFileInfo>[];
    for (final entry in sources.entries) {
      final name = entry.key;
      final path = p.join(targetDirectory, name);
      final file = File(path);
      if (!await file.exists()) {
        files.add(
          GeoFileInfo(
            name: name,
            path: path,
            exists: false,
            sourceUrl: entry.value,
          ),
        );
        continue;
      }
      try {
        final stat = await file.stat();
        final hash = await _hashFile(file);
        files.add(
          GeoFileInfo(
            name: name,
            path: path,
            exists: true,
            size: stat.size,
            modifiedAt: stat.modified,
            sha256: hash,
            sourceUrl: entry.value,
          ),
        );
      } catch (error) {
        logger.warning('读取 Geo 文件状态失败：$path | $error');
        files.add(
          GeoFileInfo(
            name: name,
            path: path,
            exists: true,
            sourceUrl: entry.value,
          ),
        );
      }
    }
    return ConfigSnapshot(
      path: snapshot.path,
      workDir: snapshot.workDir,
      status: snapshot.status,
      size: snapshot.size,
      modifiedAt: snapshot.modifiedAt,
      sha256: snapshot.sha256,
      error: snapshot.error,
      geodataMode: snapshot.geodataMode,
      tunEnabled: snapshot.tunEnabled,
      geoAutoUpdate: snapshot.geoAutoUpdate,
      geoUpdateIntervalHours: snapshot.geoUpdateIntervalHours,
      geoxUrls: snapshot.geoxUrls,
      geoFiles: files,
    );
  }

  Future<String> hashFile(File file) => _hashFile(file);

  static bool _isYaml(String path) {
    final extension = p.extension(path).toLowerCase();
    return extension == '.yaml' || extension == '.yml';
  }

  static String profileIdForPath(String path) => sha256
      .convert(utf8.encode(p.normalize(path).toLowerCase()))
      .toString()
      .substring(0, 16);

  Future<Directory> _directoryImportTarget(
    Directory source,
    Directory workspace,
    List<FileSystemEntity> files,
  ) async {
    var conflict = false;
    for (final entity in files) {
      if (entity is! File) continue;
      final relative = p.relative(entity.path, from: source.path);
      final target = File(p.join(workspace.path, relative));
      if (await target.exists() && !await _filesEqual(entity, target)) {
        conflict = true;
        break;
      }
    }
    if (!conflict) return workspace;

    final importRoot = Directory(p.join(workspace.path, 'imports'));
    await importRoot.create(recursive: true);
    final baseName = profileIdForPath(source.path);
    var target = Directory(p.join(importRoot.path, baseName));
    var suffix = 2;
    while (await target.exists()) {
      target = Directory(p.join(importRoot.path, '$baseName-$suffix'));
      suffix++;
    }
    await target.create(recursive: true);
    return target;
  }

  Future<void> _copyIfMissingOrEqual(File source, File target) async {
    if (await target.exists()) {
      if (await _filesEqual(source, target)) return;
      throw AppException(
        'config_import_conflict',
        '私有配置目录中已有同名且内容不同的文件：${target.path}',
      );
    }
    await target.parent.create(recursive: true);
    final temporary = File('${target.path}.import.tmp');
    if (await temporary.exists()) await temporary.delete();
    await source.copy(temporary.path);
    await AtomicFile.replace(temporary: temporary, target: target);
  }

  Future<bool> _filesEqual(File left, File right) async {
    final leftStat = await left.stat();
    final rightStat = await right.stat();
    if (leftStat.size != rightStat.size) return false;
    return await _hashFile(left) == await _hashFile(right);
  }

  static bool _isSameOrInside(String value, String directory) {
    final normalizedValue = p
        .normalize(value)
        .replaceAll(RegExp(r'[/\\]+$'), '')
        .toLowerCase();
    final normalizedDirectory = p
        .normalize(directory)
        .replaceAll(RegExp(r'[/\\]+$'), '')
        .toLowerCase();
    return normalizedValue == normalizedDirectory ||
        normalizedValue.startsWith(
          '$normalizedDirectory${Platform.pathSeparator}',
        ) ||
        normalizedValue.startsWith('$normalizedDirectory/');
  }

  static bool _isSamePath(String left, String right) =>
      p.normalize(left).toLowerCase() == p.normalize(right).toLowerCase();

  static String _geoFileName(String key, String url) {
    final normalized = key.trim().toLowerCase();
    if (normalized == 'geoip' || normalized.contains('geoip')) {
      return 'geoip.dat';
    }
    if (normalized == 'geosite' || normalized.contains('geosite')) {
      return 'geosite.dat';
    }
    if (normalized == 'mmdb' || normalized.contains('country')) {
      return 'country.mmdb';
    }
    if (normalized.contains('asn')) return 'GeoLite2-ASN.mmdb';
    final uri = Uri.tryParse(url);
    final last = uri == null || uri.pathSegments.isEmpty
        ? ''
        : uri.pathSegments.last;
    final basename = p.basename(Uri.decodeComponent(last.split('?').first));
    if (basename.isNotEmpty && basename != '.') return basename;
    final safeKey = key.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
    return '${safeKey.isEmpty ? 'geo' : safeKey}.dat';
  }

  static Future<String> _hashFile(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  _ConfigFields _readFields(dynamic yaml) {
    if (yaml is! YamlMap) {
      throw const FormatException('配置根节点必须是对象。');
    }
    final geodataMode = _stringValue(yaml['geodata-mode']);
    final tun = yaml['tun'];
    final tunEnabled = tun is YamlMap
        ? (_boolValue(tun['enable']) ?? false)
        : false;
    final geoAutoUpdate = _boolValue(yaml['geo-auto-update']) ?? false;
    final geoInterval = _numberValue(yaml['geo-update-interval']);
    final geoxUrls = <String, String>{};
    final rawUrls = yaml['geox-url'];
    if (rawUrls is YamlMap) {
      for (final entry in rawUrls.entries) {
        final key = entry.key?.toString();
        final value = _stringValue(entry.value);
        if (key != null && value != null && value.isNotEmpty) {
          geoxUrls[key] = value;
        }
      }
    }
    return _ConfigFields(
      geodataMode: geodataMode,
      tunEnabled: tunEnabled,
      geoAutoUpdate: geoAutoUpdate,
      geoUpdateIntervalHours: geoInterval,
      geoxUrls: geoxUrls,
    );
  }

  static String? _stringValue(dynamic value) => value?.toString();

  static bool? _boolValue(dynamic value) {
    if (value is bool) return value;
    if (value is String) {
      return switch (value.trim().toLowerCase()) {
        'true' || 'yes' || 'on' => true,
        'false' || 'no' || 'off' => false,
        _ => null,
      };
    }
    return null;
  }

  static double? _numberValue(dynamic value) {
    if (value is num) return value.toDouble();
    return value is String ? double.tryParse(value.trim()) : null;
  }
}

class _ConfigFields {
  const _ConfigFields({
    required this.geodataMode,
    required this.tunEnabled,
    required this.geoAutoUpdate,
    required this.geoUpdateIntervalHours,
    required this.geoxUrls,
  });

  final String? geodataMode;
  final bool tunEnabled;
  final bool geoAutoUpdate;
  final double? geoUpdateIntervalHours;
  final Map<String, String> geoxUrls;
}

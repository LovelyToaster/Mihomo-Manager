import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

import '../../core/errors/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../core/paths/app_paths.dart';
import '../../domain/models/models.dart';
import '../config/config_service.dart';

class SettingsBundleImportResult {
  const SettingsBundleImportResult({
    required this.state,
    required this.importedProfiles,
    required this.mergedProfiles,
  });

  final AppState state;
  final int importedProfiles;
  final int mergedProfiles;
}

class SettingsBundleService {
  SettingsBundleService(this.paths, this.configService, this.logger);

  static const String format = 'mihomo-manager-settings';
  static const int formatVersion = 1;
  static const int maxBundleBytes = 256 * 1024 * 1024;
  static const int maxUncompressedBytes = 512 * 1024 * 1024;
  static const int maxEntries = 10 * 1000;

  final AppPaths paths;
  final ConfigService configService;
  final AppLogger logger;

  Future<File> exportBundle(AppState state) async {
    await paths.staging.create(recursive: true);
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final target = File(
      p.join(paths.staging.path, 'mihomo-manager-settings-$stamp.zip'),
    );
    final treeIds = <String, String>{};
    final treeDirectories = <String, Directory>{};
    final profiles = <Map<String, dynamic>>[];

    for (final profile in state.profiles) {
      final configFile = File(profile.configPath);
      if (!await configFile.exists()) {
        throw AppException(
          'settings_export_config_missing',
          '配置“${profile.displayName}”不存在，无法导出全部设置。',
        );
      }

      var workDirectory = Directory(profile.workDir);
      if (!await workDirectory.exists()) {
        workDirectory = configFile.parent;
      }
      var configRelative = _relativePath(configFile.path, workDirectory.path);
      if (configRelative == null) {
        workDirectory = configFile.parent;
        configRelative = p.basename(configFile.path);
      }

      final workKey = _portableFileKey(workDirectory.path);
      final treeId = treeIds.putIfAbsent(workKey, () {
        final id = 'tree-${treeIds.length + 1}';
        treeDirectories[id] = workDirectory;
        return id;
      });
      final configHash = await configService.hashFile(configFile);
      profiles.add(<String, dynamic>{
        'id': profile.id,
        'tree': treeId,
        'configPath': configRelative,
        'displayName': profile.displayName,
        'coreId': profile.coreId,
        'enabled': profile.enabled,
        'lastUsedAt': profile.lastUsedAt?.toIso8601String(),
        'remotePath': profile.remotePath,
        'sha256': configHash,
      });
    }

    final settings = <String, dynamic>{
      'themeMode': state.themeMode.name,
      'coreChannel': state.coreChannel,
      'webdav': state.webdav == null
          ? null
          : <String, dynamic>{
              'id': state.webdav!.id,
              'baseUrl': state.webdav!.baseUrl,
              'remoteRoot': state.webdav!.remoteRoot,
              'username': state.webdav!.username,
            },
    };
    final manifest = <String, dynamic>{
      'format': format,
      'formatVersion': formatVersion,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'activeProfileId': state.activeProfileId,
      'profiles': profiles,
      'settings': 'settings.json',
    };

    final encoder = ZipFileEncoder();
    var opened = false;
    var totalBytes = 0;
    try {
      encoder.create(target.path, level: ZipFileEncoder.gzip);
      opened = true;
      encoder.addArchiveFile(
        ArchiveFile.string('manifest.json', _encodeJson(manifest)),
      );
      encoder.addArchiveFile(
        ArchiveFile.string('settings.json', _encodeJson(settings)),
      );
      for (final entry in treeDirectories.entries) {
        totalBytes += await _addTree(
          encoder,
          entry.key,
          entry.value,
          totalBytes,
        );
        if (totalBytes > maxUncompressedBytes) {
          throw const AppException(
            'settings_export_too_large',
            '配置和资源总大小超过 512 MB，无法导出。',
          );
        }
      }
      await encoder.close();
      opened = false;
      return target;
    } catch (_) {
      if (opened) {
        try {
          await encoder.close();
        } catch (_) {
          // The original error is more useful to the caller.
        }
      }
      try {
        if (await target.exists()) await target.delete();
      } catch (error) {
        logger.warning('清理设置导出临时文件失败：$error');
      }
      rethrow;
    }
  }

  Future<SettingsBundleImportResult> importBundle(
    File bundle,
    AppState currentState,
  ) async {
    if (!await bundle.exists()) {
      throw const AppException('settings_import_missing', '找不到设置备份文件。');
    }
    final stat = await bundle.stat();
    if (stat.size <= 0 || stat.size > maxBundleBytes) {
      throw const AppException(
        'settings_import_too_large',
        '设置备份文件无效或超过 256 MB。',
      );
    }

    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(
        await bundle.readAsBytes(),
        verify: true,
      );
    } catch (error) {
      throw AppException('settings_import_invalid_zip', '无法读取设置备份：$error');
    }
    if (archive.files.length > maxEntries) {
      throw const AppException('settings_import_too_many_files', '设置备份包含过多文件。');
    }

    final entries = _fileEntries(archive);
    final manifest = _readJsonEntry(entries, 'manifest.json');
    if (manifest['format'] != format ||
        (manifest['formatVersion'] as num?)?.toInt() != formatVersion) {
      throw const AppException('settings_import_version', '不支持的设置备份格式。');
    }
    final settingsName = manifest['settings'];
    if (settingsName is! String || settingsName != 'settings.json') {
      throw const AppException('settings_import_manifest', '设置备份清单不完整。');
    }
    final settings = _readJsonEntry(entries, settingsName);
    final rawProfiles = manifest['profiles'];
    if (rawProfiles is! List) {
      throw const AppException('settings_import_profiles', '设置备份中的配置清单无效。');
    }

    final profileDescriptions = <_BundleProfile>[];
    final treeIds = <String>{};
    for (final raw in rawProfiles) {
      if (raw is! Map) {
        throw const AppException('settings_import_profile', '配置清单格式无效。');
      }
      final description = Map<String, dynamic>.from(raw);
      final sourceId = _requiredString(description, 'id');
      final treeId = _requiredString(description, 'tree');
      final configPath = _safeRelativePath(
        _requiredString(description, 'configPath'),
        field: 'configPath',
      );
      _safeSinglePathSegment(treeId, field: 'tree');
      final configEntry = 'trees/$treeId/$configPath';
      if (!entries.containsKey(configEntry)) {
        throw AppException(
          'settings_import_config_missing',
          '配置“${description['displayName'] ?? sourceId}”缺少 YAML 文件。',
        );
      }
      treeIds.add(treeId);
      profileDescriptions.add(
        _BundleProfile(
          sourceId: sourceId,
          treeId: treeId,
          configPath: configPath,
          displayName: _optionalString(description, 'displayName') ?? '未命名配置',
          coreId: _optionalString(description, 'coreId') ?? 'default',
          enabled: description['enabled'] is bool
              ? description['enabled'] as bool
              : true,
          lastUsedAt: _parseDate(description['lastUsedAt']),
          remotePath: _optionalString(description, 'remotePath'),
          expectedSha256: _optionalString(description, 'sha256'),
        ),
      );
    }

    final stage = Directory(
      p.join(
        paths.staging.path,
        'settings-import-${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    await stage.create(recursive: true);
    Directory? movedRoot;
    try {
      final stageTrees = Directory(p.join(stage.path, 'trees'));
      await stageTrees.create(recursive: true);
      var uncompressedBytes = 0;
      for (final treeId in treeIds) {
        final prefix = 'trees/$treeId/';
        final files = entries.entries
            .where((entry) => entry.key.startsWith(prefix))
            .toList(growable: false);
        if (files.isEmpty) {
          throw AppException(
            'settings_import_tree_missing',
            '配置资源目录缺失：$treeId。',
          );
        }
        final tree = Directory(p.join(stageTrees.path, treeId));
        await tree.create(recursive: true);
        for (final fileEntry in files) {
          final relative = _safeRelativePath(
            fileEntry.key.substring(prefix.length),
            field: 'resource path',
          );
          final source = fileEntry.value;
          if (source.symbolicLink != null) {
            throw const AppException(
              'settings_import_symlink',
              '设置备份不能包含符号链接。',
            );
          }
          if (source.size > maxUncompressedBytes ||
              (uncompressedBytes += source.size) > maxUncompressedBytes) {
            throw const AppException(
              'settings_import_too_large',
              '设置备份解压后的总大小超过 512 MB。',
            );
          }
          final bytes = source.readBytes();
          if (bytes == null) {
            throw AppException(
              'settings_import_read_failed',
              '无法读取备份文件：${fileEntry.key}。',
            );
          }
          final target = File(p.join(tree.path, relative));
          await target.parent.create(recursive: true);
          await target.writeAsBytes(bytes, flush: true);
        }
      }

      final stagedProfiles = <_StagedProfile>[];
      for (final description in profileDescriptions) {
        final tree = Directory(p.join(stageTrees.path, description.treeId));
        final configPath = File(p.join(tree.path, description.configPath));
        final profile = Profile(
          id: 'staged-${description.sourceId}',
          displayName: description.displayName,
          configPath: configPath.path,
          workDir: tree.path,
        );
        final snapshot = await configService.inspect(profile);
        if (!snapshot.isValid) {
          throw AppException(
            'settings_import_invalid_config',
            '配置“${description.displayName}”无效：${snapshot.error ?? 'YAML 无效'}',
          );
        }
        if (description.expectedSha256 != null &&
            description.expectedSha256 != snapshot.sha256) {
          throw AppException(
            'settings_import_hash_mismatch',
            '配置“${description.displayName}”校验失败。',
          );
        }
        stagedProfiles.add(
          _StagedProfile(description: description, sha256: snapshot.sha256),
        );
      }

      final importRoot = Directory(
        p.join(
          paths.workspaceDirectory.path,
          'imports',
          'settings-${DateTime.now().millisecondsSinceEpoch}',
        ),
      );
      await importRoot.parent.create(recursive: true);
      await stageTrees.rename(importRoot.path);
      movedRoot = importRoot;

      final existingByHash = <String, Profile>{};
      for (final profile in currentState.profiles) {
        final file = File(profile.configPath);
        if (!await file.exists()) continue;
        try {
          existingByHash[await configService.hashFile(file)] = profile;
        } catch (_) {
          // A broken existing profile should not block importing a valid one.
        }
      }

      final importedProfiles = <Profile>[];
      final mappedIds = <String, String>{};
      final usedTrees = <String>{};
      var mergedProfiles = 0;
      for (final staged in stagedProfiles) {
        final description = staged.description;
        final tree = Directory(p.join(importRoot.path, description.treeId));
        final configPath = p.join(tree.path, description.configPath);
        final existing = existingByHash[staged.sha256];
        if (existing != null) {
          mappedIds[description.sourceId] = existing.id;
          mergedProfiles++;
          final updated = existing.copyWith(
            displayName: description.displayName,
            coreId: description.coreId,
            enabled: description.enabled,
            lastKnownHash: staged.sha256,
            lastUsedAt: description.lastUsedAt,
            remotePath: description.remotePath,
            clearRemotePath: description.remotePath == null,
          );
          final index = importedProfiles.indexWhere(
            (item) => item.id == existing.id,
          );
          if (index >= 0) {
            importedProfiles[index] = updated;
          } else {
            importedProfiles.add(updated);
          }
          continue;
        }
        usedTrees.add(description.treeId);
        final profile = Profile(
          id: ConfigService.profileIdForPath(configPath),
          displayName: description.displayName,
          configPath: configPath,
          workDir: tree.path,
          coreId: description.coreId,
          enabled: description.enabled,
          lastKnownHash: staged.sha256,
          lastUsedAt: description.lastUsedAt,
          remotePath: description.remotePath,
        );
        importedProfiles.add(profile);
        mappedIds[description.sourceId] = profile.id;
      }

      final merged = <Profile>[];
      final importedById = <String, Profile>{
        for (final profile in importedProfiles) profile.id: profile,
      };
      for (final profile in currentState.profiles) {
        merged.add(importedById.remove(profile.id) ?? profile);
      }
      merged.addAll(importedById.values);

      final sync = Map<String, SyncMetadata>.from(currentState.sync);
      for (final id in mappedIds.values) {
        sync.remove(id);
      }

      final rawWebdav = settings['webdav'];
      var nextState = currentState;
      if (rawWebdav == null) {
        nextState = nextState.copyWith(clearWebdav: true);
      } else if (rawWebdav is Map) {
        final webdav = _portableWebdav(
          Map<String, dynamic>.from(rawWebdav),
          currentState.webdav,
        );
        nextState = nextState.copyWith(webdav: webdav);
      } else {
        throw const AppException('settings_import_webdav', 'WebDAV 设置格式无效。');
      }

      final rawTheme = settings['themeMode'];
      final coreChannel = settings['coreChannel'];
      final importedActiveId = _optionalString(manifest, 'activeProfileId');
      final mappedActiveId = importedActiveId == null
          ? null
          : mappedIds[importedActiveId];
      final validIds = merged.map((profile) => profile.id).toSet();
      final activeProfileId =
          mappedActiveId != null && validIds.contains(mappedActiveId)
          ? mappedActiveId
          : validIds.contains(currentState.activeProfileId)
          ? currentState.activeProfileId
          : (merged.isEmpty ? null : merged.first.id);

      nextState = nextState.copyWith(
        schemaVersion: AppState.currentSchemaVersion,
        profiles: merged,
        activeProfileId: activeProfileId,
        configDirectory: paths.workspaceDirectory.path,
        clearManagedRuntime: true,
        sync: sync,
        clearLastGeoUpdateAt: true,
        themeMode: parseAppThemeMode(rawTheme),
        coreChannel: coreChannel is String && coreChannel.isNotEmpty
            ? coreChannel
            : currentState.coreChannel,
      );

      for (final treeId in treeIds.difference(usedTrees)) {
        final unused = Directory(p.join(importRoot.path, treeId));
        if (await unused.exists()) await unused.delete(recursive: true);
      }
      return SettingsBundleImportResult(
        state: nextState,
        importedProfiles: importedProfiles
            .where(
              (profile) =>
                  !currentState.profiles.any((item) => item.id == profile.id),
            )
            .length,
        mergedProfiles: mergedProfiles,
      );
    } catch (_) {
      if (movedRoot != null) {
        try {
          if (await movedRoot.exists()) await movedRoot.delete(recursive: true);
        } catch (error) {
          logger.warning('清理设置导入目录失败：$error');
        }
      }
      rethrow;
    } finally {
      try {
        if (await stage.exists()) await stage.delete(recursive: true);
      } catch (error) {
        logger.warning('清理设置导入 staging 失败：$error');
      }
    }
  }

  Future<int> _addTree(
    ZipFileEncoder encoder,
    String treeId,
    Directory directory,
    int currentTotal,
  ) async {
    if (!await directory.exists()) {
      throw AppException(
        'settings_export_directory_missing',
        '配置工作目录不存在：${directory.path}',
      );
    }
    var total = currentTotal;
    final entities = await directory
        .list(recursive: true, followLinks: false)
        .toList();
    for (final entity in entities) {
      if (entity is! File) continue;
      if (entity.path.endsWith('.import.tmp') || entity.path.endsWith('.tmp')) {
        continue;
      }
      final relative = _relativePath(entity.path, directory.path);
      if (relative == null) continue;
      final size = (await entity.stat()).size;
      total += size;
      if (total > maxUncompressedBytes) {
        return total - currentTotal;
      }
      await encoder.addFile(
        entity,
        'trees/$treeId/$relative',
        ZipFileEncoder.gzip,
      );
    }
    return total - currentTotal;
  }

  Map<String, ArchiveFile> _fileEntries(Archive archive) {
    final entries = <String, ArchiveFile>{};
    var totalBytes = 0;
    for (final entry in archive.files) {
      if (entry.isDirectory) continue;
      final name = _safeRelativePath(entry.name, field: 'archive path');
      if (entries.containsKey(name)) {
        throw AppException('settings_import_duplicate', '设置备份包含重复文件：$name。');
      }
      totalBytes += entry.size;
      if (entry.size > maxUncompressedBytes ||
          totalBytes > maxUncompressedBytes) {
        throw const AppException(
          'settings_import_too_large',
          '设置备份解压后的总大小超过 512 MB。',
        );
      }
      entries[name] = entry;
    }
    return entries;
  }

  Map<String, dynamic> _readJsonEntry(
    Map<String, ArchiveFile> entries,
    String name,
  ) {
    final entry = entries[name];
    if (entry == null) {
      throw AppException('settings_import_missing_entry', '设置备份缺少 $name。');
    }
    try {
      final bytes = entry.readBytes();
      final value = jsonDecode(utf8.decode(bytes ?? const <int>[]));
      if (value is! Map) throw const FormatException('不是 JSON 对象');
      return Map<String, dynamic>.from(value);
    } catch (error) {
      throw AppException('settings_import_json', '$name 不是有效 JSON：$error');
    }
  }

  WebDavAccount _portableWebdav(
    Map<String, dynamic> raw,
    WebDavAccount? current,
  ) {
    final id = _requiredString(raw, 'id');
    final baseUrl = _requiredString(raw, 'baseUrl');
    final username = _optionalString(raw, 'username') ?? '';
    final passwordRef =
        current != null &&
            current.id == id &&
            current.baseUrl == baseUrl &&
            current.username == username
        ? current.passwordRef
        : 'mihomo-manager/webdav/$id';
    return WebDavAccount.fromJson(<String, dynamic>{
      'id': id,
      'baseUrl': baseUrl,
      'remoteRoot': _optionalString(raw, 'remoteRoot') ?? '',
      'username': username,
      'passwordRef': passwordRef,
    });
  }

  static String _encodeJson(Map<String, dynamic> value) =>
      const JsonEncoder.withIndent('  ').convert(value);

  static String _requiredString(Map<String, dynamic> value, String key) {
    final result = value[key];
    if (result is! String || result.trim().isEmpty) {
      throw AppException('settings_import_field', '设置备份字段 $key 无效。');
    }
    return result.trim();
  }

  static String? _optionalString(Map<String, dynamic> value, String key) {
    final result = value[key];
    return result is String && result.trim().isNotEmpty ? result.trim() : null;
  }

  static DateTime? _parseDate(Object? value) =>
      value is String ? DateTime.tryParse(value) : null;

  static String? _relativePath(String filePath, String directoryPath) {
    final relative = p.relative(filePath, from: directoryPath);
    final portable = relative.replaceAll('\\', '/');
    if (!_isSafeRelativePath(portable)) return null;
    return portable;
  }

  static String _safeRelativePath(String value, {required String field}) {
    final portable = value.replaceAll('\\', '/');
    if (!_isSafeRelativePath(portable)) {
      throw AppException('settings_import_path', '设置备份中的 $field 不安全。');
    }
    return portable;
  }

  static void _safeSinglePathSegment(String value, {required String field}) {
    if (value.isEmpty ||
        value.contains('/') ||
        value.contains('\\') ||
        value == '.' ||
        value == '..') {
      throw AppException('settings_import_path', '设置备份中的 $field 不安全。');
    }
  }

  static bool _isSafeRelativePath(String value) {
    if (value.isEmpty || value.startsWith('/') || value.contains(':')) {
      return false;
    }
    final segments = value.split('/');
    return segments.every(
      (segment) => segment.isNotEmpty && segment != '.' && segment != '..',
    );
  }

  static String _portableFileKey(String value) {
    final normalized = p.normalize(value).replaceAll('\\', '/');
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }
}

class _BundleProfile {
  const _BundleProfile({
    required this.sourceId,
    required this.treeId,
    required this.configPath,
    required this.displayName,
    required this.coreId,
    required this.enabled,
    required this.lastUsedAt,
    required this.remotePath,
    required this.expectedSha256,
  });

  final String sourceId;
  final String treeId;
  final String configPath;
  final String displayName;
  final String coreId;
  final bool enabled;
  final DateTime? lastUsedAt;
  final String? remotePath;
  final String? expectedSha256;
}

class _StagedProfile {
  const _StagedProfile({required this.description, required this.sha256});

  final _BundleProfile description;
  final String sha256;
}

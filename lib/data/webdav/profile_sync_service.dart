import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/errors/app_exception.dart';
import '../../domain/models/models.dart';
import '../../platform/files/atomic_file.dart';
import '../config/config_service.dart';
import 'webdav_service.dart';

class PreparedProfileSync {
  const PreparedProfileSync(
    this.profile,
    this.localHash,
    this.download,
    this.candidate,
  );
  final Profile profile;
  final String? localHash;
  final WebDavDownload download;
  final ConfigSnapshot? candidate;
}

class ProfileSyncService {
  ProfileSyncService(this.webDav, this.configService, this.backups);
  final WebDavService webDav;
  final ConfigService configService;
  final Directory backups;

  static String resourceKey(WebDavAccount account, Profile profile) => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            account.baseUrl,
            account.remoteRoot,
            account.username,
            profile.remotePath,
          ]),
        ),
      )
      .toString();

  Future<String?> _hash(File file) async =>
      await file.exists() ? configService.hashFile(file) : null;

  Future<PreparedProfileSync> prepare(
    WebDavAccount account,
    String password,
    Profile profile,
    SyncMetadata? baseline,
  ) async {
    final hash = await _hash(File(profile.configPath));
    final etag =
        hash != null &&
            hash == baseline?.localHash &&
            baseline?.resourceKey == resourceKey(account, profile)
        ? baseline?.remoteEtag
        : null;
    final download = await webDav.downloadVersion(
      account,
      password,
      profile.remotePath!,
      ifNoneMatch: etag,
      maxBytes: ConfigService.maxConfigBytes,
    );
    ConfigSnapshot? candidate;
    if (!download.notModified) {
      candidate = configService.inspectBytes(
        profile.configPath,
        profile.workDir,
        download.bytes!,
      );
      if (!candidate.isValid) {
        throw AppException(
          'webdav_config_invalid',
          candidate.error ?? '远端配置无效。',
        );
      }
    }
    return PreparedProfileSync(profile, hash, download, candidate);
  }

  /// Caller owns the application mutation lock. Network I/O is already done.
  Future<bool> commit(PreparedProfileSync prepared) async {
    final target = File(prepared.profile.configPath);
    if (await _hash(target) != prepared.localHash) {
      throw const AppException(
        'sync_local_changed',
        '下载期间本地配置发生变化，已保留本地文件，请重试同步。',
      );
    }
    if (prepared.download.notModified ||
        prepared.candidate!.sha256 == prepared.localHash) {
      return false;
    }
    await target.parent.create(recursive: true);
    final temporary = await File(
      '${target.path}.download-${DateTime.now().microsecondsSinceEpoch}.tmp',
    ).create(exclusive: true);
    try {
      await temporary.writeAsBytes(prepared.download.bytes!, flush: true);
      if (prepared.localHash != null) {
        await backups.create(recursive: true);
        final backup = File(
          p.join(
            backups.path,
            '${prepared.profile.id}-${p.basename(target.path)}.${DateTime.now().microsecondsSinceEpoch}.bak',
          ),
        );
        await target.copy(backup.path);
        if (await configService.hashFile(backup) != prepared.localHash) {
          throw const AppException('sync_backup_changed', '备份校验失败，已取消替换。');
        }
      }
      if (await _hash(target) != prepared.localHash) {
        throw const AppException('sync_local_changed', '本地配置发生变化，已取消替换。');
      }
      await AtomicFile.replace(temporary: temporary, target: target);
      return true;
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }
}

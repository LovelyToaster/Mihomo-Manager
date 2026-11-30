import 'dart:convert';

enum RuntimeStatus {
  stopped,
  starting,
  running,
  stopping,
  failed,
  externalProcessDetected,
  unknown,
}

enum AppThemeMode { system, light, dark }

extension AppThemeModeText on AppThemeMode {
  String get label => switch (this) {
    AppThemeMode.system => '跟随系统',
    AppThemeMode.light => '浅色',
    AppThemeMode.dark => '深色',
  };
}

AppThemeMode parseAppThemeMode(Object? value) => switch (value) {
  'light' => AppThemeMode.light,
  'dark' => AppThemeMode.dark,
  _ => AppThemeMode.system,
};

extension RuntimeStatusText on RuntimeStatus {
  String get label => switch (this) {
    RuntimeStatus.stopped => '已停止',
    RuntimeStatus.starting => '启动中',
    RuntimeStatus.running => '运行中',
    RuntimeStatus.stopping => '停止中',
    RuntimeStatus.failed => '启动失败',
    RuntimeStatus.externalProcessDetected => '检测到外部进程',
    RuntimeStatus.unknown => '状态待确认',
  };
}

enum ConfigStatus { unread, valid, invalidYaml, missing, unreadable }

extension ConfigStatusText on ConfigStatus {
  String get label => switch (this) {
    ConfigStatus.unread => '未读取',
    ConfigStatus.valid => '有效',
    ConfigStatus.invalidYaml => 'YAML 无效',
    ConfigStatus.missing => '文件不存在',
    ConfigStatus.unreadable => '无法读取',
  };
}

enum SyncStatus {
  unknown,
  unchanged,
  localChanged,
  remoteChanged,
  conflict,
  syncing,
  failed,
}

extension SyncStatusText on SyncStatus {
  String get label => switch (this) {
    SyncStatus.unknown => '未同步',
    SyncStatus.unchanged => '无变化',
    SyncStatus.localChanged => '本地有变化',
    SyncStatus.remoteChanged => '远端有变化',
    SyncStatus.conflict => '存在冲突',
    SyncStatus.syncing => '同步中',
    SyncStatus.failed => '同步失败',
  };
}

class Profile {
  const Profile({
    required this.id,
    required this.displayName,
    required this.configPath,
    required this.workDir,
    this.coreId = 'default',
    this.enabled = true,
    this.lastKnownHash,
    this.lastUsedAt,
    this.remotePath,
  });

  final String id;
  final String displayName;
  final String configPath;
  final String workDir;
  final String coreId;
  final bool enabled;
  final String? lastKnownHash;
  final DateTime? lastUsedAt;
  final String? remotePath;

  Profile copyWith({
    String? id,
    String? displayName,
    String? configPath,
    String? workDir,
    String? coreId,
    bool? enabled,
    String? lastKnownHash,
    DateTime? lastUsedAt,
    String? remotePath,
    bool clearRemotePath = false,
  }) {
    return Profile(
      id: id ?? this.id,
      displayName: displayName ?? this.displayName,
      configPath: configPath ?? this.configPath,
      workDir: workDir ?? this.workDir,
      coreId: coreId ?? this.coreId,
      enabled: enabled ?? this.enabled,
      lastKnownHash: lastKnownHash ?? this.lastKnownHash,
      lastUsedAt: lastUsedAt ?? this.lastUsedAt,
      remotePath: clearRemotePath ? null : (remotePath ?? this.remotePath),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'displayName': displayName,
    'configPath': configPath,
    'workDir': workDir,
    'coreId': coreId,
    'enabled': enabled,
    'lastKnownHash': lastKnownHash,
    'lastUsedAt': lastUsedAt?.toIso8601String(),
    'remotePath': remotePath,
  };

  factory Profile.fromJson(Map<String, dynamic> json) => Profile(
    id: json['id'] as String,
    displayName: (json['displayName'] as String?) ?? '未命名配置',
    configPath: json['configPath'] as String,
    workDir: (json['workDir'] as String?) ?? '',
    coreId: (json['coreId'] as String?) ?? 'default',
    enabled: (json['enabled'] as bool?) ?? true,
    lastKnownHash: json['lastKnownHash'] as String?,
    lastUsedAt: _date(json['lastUsedAt']),
    remotePath: json['remotePath'] as String?,
  );
}

class ConfigSnapshot {
  const ConfigSnapshot({
    required this.path,
    required this.workDir,
    required this.status,
    required this.size,
    required this.modifiedAt,
    required this.sha256,
    this.error,
    this.geodataMode,
    this.tunEnabled = false,
    this.geoAutoUpdate = false,
    this.geoUpdateIntervalHours,
    this.geoxUrls = const <String, String>{},
    this.geoFiles = const <GeoFileInfo>[],
  });

  final String path;
  final String workDir;
  final ConfigStatus status;
  final int size;
  final DateTime? modifiedAt;
  final String sha256;
  final String? error;
  final String? geodataMode;
  final bool tunEnabled;
  final bool geoAutoUpdate;
  final double? geoUpdateIntervalHours;
  final Map<String, String> geoxUrls;
  final List<GeoFileInfo> geoFiles;

  bool get isValid => status == ConfigStatus.valid;
}

class GeoFileInfo {
  const GeoFileInfo({
    required this.name,
    required this.path,
    required this.exists,
    this.size = 0,
    this.modifiedAt,
    this.sha256,
    this.sourceUrl,
  });

  final String name;
  final String path;
  final bool exists;
  final int size;
  final DateTime? modifiedAt;
  final String? sha256;
  final String? sourceUrl;
}

class RuntimeSnapshot {
  const RuntimeSnapshot({
    this.status = RuntimeStatus.stopped,
    this.pid,
    this.profileId,
    this.corePath,
    this.workDir,
    this.configPath,
    this.startedAt,
    this.creationTime,
    this.message,
  });

  final RuntimeStatus status;
  final int? pid;
  final String? profileId;
  final String? corePath;
  final String? workDir;
  final String? configPath;
  final DateTime? startedAt;
  final String? creationTime;
  final String? message;

  RuntimeSnapshot copyWith({
    RuntimeStatus? status,
    int? pid,
    String? profileId,
    String? corePath,
    String? workDir,
    String? configPath,
    DateTime? startedAt,
    String? creationTime,
    String? message,
    bool clearPid = false,
    bool clearProfileId = false,
    bool clearStartedAt = false,
  }) {
    return RuntimeSnapshot(
      status: status ?? this.status,
      pid: clearPid ? null : (pid ?? this.pid),
      profileId: clearProfileId ? null : (profileId ?? this.profileId),
      corePath: corePath ?? this.corePath,
      workDir: workDir ?? this.workDir,
      configPath: configPath ?? this.configPath,
      startedAt: clearStartedAt ? null : (startedAt ?? this.startedAt),
      creationTime: creationTime ?? this.creationTime,
      message: message ?? this.message,
    );
  }
}

class ManagedRuntimeState {
  const ManagedRuntimeState({
    required this.pid,
    required this.profileId,
    required this.corePath,
    required this.workDir,
    required this.configPath,
    required this.startedAt,
    this.creationTime,
  });

  final int pid;
  final String profileId;
  final String corePath;
  final String workDir;
  final String configPath;
  final DateTime startedAt;
  final String? creationTime;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'pid': pid,
    'profileId': profileId,
    'corePath': corePath,
    'workDir': workDir,
    'configPath': configPath,
    'startedAt': startedAt.toIso8601String(),
    'creationTime': creationTime,
  };

  factory ManagedRuntimeState.fromJson(Map<String, dynamic> json) {
    final pid = (json['pid'] as num?)?.toInt();
    final profileId = json['profileId'] as String?;
    final corePath = json['corePath'] as String?;
    final workDir = json['workDir'] as String?;
    final configPath = json['configPath'] as String?;
    final startedAt = _date(json['startedAt']);
    if (pid == null ||
        profileId == null ||
        corePath == null ||
        workDir == null ||
        configPath == null ||
        startedAt == null) {
      throw const FormatException('managed runtime state is incomplete');
    }
    return ManagedRuntimeState(
      pid: pid,
      profileId: profileId,
      corePath: corePath,
      workDir: workDir,
      configPath: configPath,
      startedAt: startedAt,
      creationTime: json['creationTime'] as String?,
    );
  }
}

class WebDavAccount {
  const WebDavAccount({
    required this.id,
    required this.baseUrl,
    required this.remoteRoot,
    required this.username,
    required this.passwordRef,
  });

  final String id;
  final String baseUrl;
  final String remoteRoot;
  final String username;
  final String passwordRef;

  WebDavAccount copyWith({
    String? id,
    String? baseUrl,
    String? remoteRoot,
    String? username,
    String? passwordRef,
  }) {
    return WebDavAccount(
      id: id ?? this.id,
      baseUrl: baseUrl ?? this.baseUrl,
      remoteRoot: remoteRoot ?? this.remoteRoot,
      username: username ?? this.username,
      passwordRef: passwordRef ?? this.passwordRef,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'baseUrl': baseUrl,
    'remoteRoot': remoteRoot,
    'username': username,
    'passwordRef': passwordRef,
  };

  factory WebDavAccount.fromJson(Map<String, dynamic> json) => WebDavAccount(
    id: json['id'] as String,
    baseUrl: json['baseUrl'] as String,
    remoteRoot: _normalizeRemoteRoot(json['remoteRoot'] as String?),
    username: (json['username'] as String?) ?? '',
    passwordRef: (json['passwordRef'] as String?) ?? '',
  );

  static String _normalizeRemoteRoot(String? value) {
    final normalized = (value ?? '').trim().replaceAll('\\', '/');
    if (normalized.isEmpty || normalized == '/') return '';
    return normalized
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .join('/');
  }
}

class SyncMetadata {
  const SyncMetadata({
    this.localHash,
    this.remoteEtag,
    this.remoteModifiedAt,
    this.lastSyncAt,
    this.resourceKey,
  });

  final String? localHash;
  final String? remoteEtag;
  final DateTime? remoteModifiedAt;
  final DateTime? lastSyncAt;
  final String? resourceKey;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'localHash': localHash,
    'remoteEtag': remoteEtag,
    'remoteModifiedAt': remoteModifiedAt?.toIso8601String(),
    'lastSyncAt': lastSyncAt?.toIso8601String(),
    'resourceKey': resourceKey,
  };

  factory SyncMetadata.fromJson(Map<String, dynamic> json) => SyncMetadata(
    localHash: json['localHash'] as String?,
    remoteEtag: json['remoteEtag'] as String?,
    remoteModifiedAt: _date(json['remoteModifiedAt']),
    lastSyncAt: _date(json['lastSyncAt']),
    resourceKey: json['resourceKey'] as String?,
  );
}

class AppState {
  static const int currentSchemaVersion = 2;

  const AppState({
    this.schemaVersion = currentSchemaVersion,
    this.activeProfileId,
    this.profiles = const <Profile>[],
    this.corePath,
    this.coreVersion,
    this.coreChannel = 'stable',
    this.configDirectory,
    this.managedRuntime,
    this.webdav,
    this.sync = const <String, SyncMetadata>{},
    this.lastGeoUpdateAt,
    this.themeMode = AppThemeMode.system,
  });

  final int schemaVersion;
  final String? activeProfileId;
  final List<Profile> profiles;
  final String? corePath;
  final String? coreVersion;
  final String coreChannel;
  final String? configDirectory;
  final ManagedRuntimeState? managedRuntime;
  final WebDavAccount? webdav;
  final Map<String, SyncMetadata> sync;
  final DateTime? lastGeoUpdateAt;
  final AppThemeMode themeMode;

  AppState copyWith({
    int? schemaVersion,
    String? activeProfileId,
    bool clearActiveProfileId = false,
    List<Profile>? profiles,
    String? corePath,
    String? coreVersion,
    String? coreChannel,
    String? configDirectory,
    ManagedRuntimeState? managedRuntime,
    bool clearManagedRuntime = false,
    WebDavAccount? webdav,
    bool clearWebdav = false,
    Map<String, SyncMetadata>? sync,
    DateTime? lastGeoUpdateAt,
    bool clearLastGeoUpdateAt = false,
    AppThemeMode? themeMode,
  }) {
    return AppState(
      schemaVersion: schemaVersion ?? this.schemaVersion,
      activeProfileId: clearActiveProfileId
          ? null
          : (activeProfileId ?? this.activeProfileId),
      profiles: profiles ?? this.profiles,
      corePath: corePath ?? this.corePath,
      coreVersion: coreVersion ?? this.coreVersion,
      coreChannel: coreChannel ?? this.coreChannel,
      configDirectory: configDirectory ?? this.configDirectory,
      managedRuntime: clearManagedRuntime
          ? null
          : (managedRuntime ?? this.managedRuntime),
      webdav: clearWebdav ? null : (webdav ?? this.webdav),
      sync: sync ?? this.sync,
      lastGeoUpdateAt: clearLastGeoUpdateAt
          ? null
          : (lastGeoUpdateAt ?? this.lastGeoUpdateAt),
      themeMode: themeMode ?? this.themeMode,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'schemaVersion': schemaVersion,
    'activeProfileId': activeProfileId,
    'profiles': profiles.map((profile) => profile.toJson()).toList(),
    'core': <String, dynamic>{
      'path': corePath,
      'version': coreVersion,
      'channel': coreChannel,
    },
    'configDirectory': configDirectory,
    'managedRuntime': managedRuntime?.toJson(),
    'geo': <String, dynamic>{
      'lastUpdateAt': lastGeoUpdateAt?.toIso8601String(),
    },
    'appearance': <String, dynamic>{'themeMode': themeMode.name},
    'webdav': webdav?.toJson(),
    'sync': sync.map((key, value) => MapEntry(key, value.toJson())),
  };

  String encode() => const JsonEncoder.withIndent('  ').convert(toJson());

  factory AppState.fromJson(Map<String, dynamic> json) {
    final core = json['core'] is Map
        ? Map<String, dynamic>.from(json['core'] as Map)
        : <String, dynamic>{};
    final geo = json['geo'] is Map
        ? Map<String, dynamic>.from(json['geo'] as Map)
        : <String, dynamic>{};
    final rawProfiles = json['profiles'] is List
        ? json['profiles'] as List
        : const <dynamic>[];
    final rawSync = json['sync'] is Map
        ? Map<String, dynamic>.from(json['sync'] as Map)
        : <String, dynamic>{};
    final rawWebdav = json['webdav'];
    final rawManagedRuntime = json['managedRuntime'];
    final appearance = json['appearance'] is Map
        ? Map<String, dynamic>.from(json['appearance'] as Map)
        : <String, dynamic>{};
    ManagedRuntimeState? managedRuntime;
    if (rawManagedRuntime is Map) {
      try {
        managedRuntime = ManagedRuntimeState.fromJson(
          Map<String, dynamic>.from(rawManagedRuntime),
        );
      } catch (_) {
        managedRuntime = null;
      }
    }

    return AppState(
      schemaVersion: (json['schemaVersion'] as num?)?.toInt() ?? 1,
      activeProfileId: json['activeProfileId'] as String?,
      profiles: rawProfiles
          .whereType<Map>()
          .map((value) => Profile.fromJson(Map<String, dynamic>.from(value)))
          .toList(growable: false),
      corePath: core['path'] as String?,
      coreVersion: core['version'] as String?,
      coreChannel: (core['channel'] as String?) ?? 'stable',
      configDirectory: json['configDirectory'] as String?,
      managedRuntime: managedRuntime,
      lastGeoUpdateAt: _date(geo['lastUpdateAt']),
      webdav: rawWebdav is Map
          ? WebDavAccount.fromJson(Map<String, dynamic>.from(rawWebdav))
          : null,
      sync: rawSync.map(
        (key, value) => MapEntry(
          key,
          SyncMetadata.fromJson(Map<String, dynamic>.from(value as Map)),
        ),
      ),
      themeMode: parseAppThemeMode(appearance['themeMode']),
    );
  }
}

class RemoteFile {
  const RemoteFile({
    required this.path,
    required this.exists,
    this.etag,
    this.modifiedAt,
    this.size,
    this.isCollection = false,
  });

  final String path;
  final bool exists;
  final String? etag;
  final DateTime? modifiedAt;
  final int? size;
  final bool isCollection;
}

class SyncCheck {
  const SyncCheck({
    required this.status,
    required this.localHash,
    required this.remote,
    this.message,
  });

  final SyncStatus status;
  final String? localHash;
  final RemoteFile remote;
  final String? message;
}

class CoreRelease {
  const CoreRelease({
    required this.tag,
    required this.name,
    required this.publishedAt,
    required this.downloadUrl,
    required this.archiveName,
    required this.size,
    this.expectedSha256,
    this.checksumUrl,
    this.notesUrl,
  });

  final String tag;
  final String name;
  final DateTime? publishedAt;
  final String downloadUrl;
  final String archiveName;
  final int size;
  final String? expectedSha256;
  final String? checksumUrl;
  final String? notesUrl;

  bool get hasChecksum => expectedSha256 != null || checksumUrl != null;
}

class GeoStatus {
  const GeoStatus({
    this.files = const <GeoFileInfo>[],
    this.message,
    this.updating = false,
  });

  final List<GeoFileInfo> files;
  final String? message;
  final bool updating;
}

DateTime? _date(dynamic value) =>
    value is String ? DateTime.tryParse(value) : null;

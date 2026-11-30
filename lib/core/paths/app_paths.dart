import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class AppPaths {
  AppPaths._(this.root);

  factory AppPaths.fromRoot(Directory root) => AppPaths._(root);

  final Directory root;

  Directory get logs => Directory(p.join(root.path, 'logs'));
  Directory get backups => Directory(p.join(root.path, 'backups'));
  Directory get profileBackups => Directory(p.join(backups.path, 'profiles'));
  Directory get coreBackups => Directory(p.join(backups.path, 'cores'));
  Directory get coreDirectory => Directory(p.join(root.path, 'core'));
  Directory get workspaceDirectory => Directory(p.join(root.path, 'workspace'));
  Directory get staging => Directory(p.join(root.path, 'staging'));
  File get stateFile => File(p.join(root.path, 'state.json'));
  File get defaultCoreFile => File(
    p.join(coreDirectory.path, Platform.isAndroid ? 'mihomo' : 'mihomo.exe'),
  );

  static Future<AppPaths> create() async {
    final localAppData = Platform.isWindows
        ? Platform.environment['LOCALAPPDATA']
        : null;
    final basePath = Platform.isWindows && localAppData != null
        ? localAppData
        : (await getApplicationSupportDirectory()).path;
    final rootPath = p.join(basePath, 'MihomoManager');
    final paths = AppPaths._(Directory(rootPath));
    await paths.ensureDirectories();
    return paths;
  }

  Future<void> ensureDirectories() async {
    final directories = <Directory>[
      root,
      logs,
      backups,
      profileBackups,
      workspaceDirectory,
      staging,
    ];
    if (Platform.isWindows) {
      directories
        ..add(coreBackups)
        ..add(coreDirectory);
    }
    for (final directory in directories) {
      await directory.create(recursive: true);
    }
  }
}

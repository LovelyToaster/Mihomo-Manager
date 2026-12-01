import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mihomo_manager/core/errors/app_exception.dart';
import 'package:mihomo_manager/data/release_catalog/app_update_service.dart';

const repository = 'sample/mihomo';
const version = '1.0.10';
const assetName = 'MihomoManager-$version-android-arm64.apk';
const assetUrl =
    'https://github.com/$repository/releases/download/v$version/$assetName';
final bytes = utf8.encode('test apk');
final checksum = 'sha256:${sha256.convert(bytes)}';

Map<String, Object?> release({
  String tag = 'v$version',
  String? digest,
  bool prerelease = false,
  bool duplicate = false,
  String url = assetUrl,
}) {
  final asset = {
    'name': assetName,
    'browser_download_url': url,
    'digest': digest ?? checksum,
    'size': bytes.length,
    'state': 'uploaded',
  };
  return {
    'tag_name': tag,
    'draft': false,
    'prerelease': prerelease,
    'body': 'release notes',
    'assets': [asset, if (duplicate) asset],
  };
}

Matcher updateError(String code) =>
    isA<AppException>().having((error) => error.code, 'code', code);

void main() {
  late Directory staging;

  setUp(() async {
    staging = await Directory.systemTemp.createTemp('mihomo-app-update-test-');
  });

  tearDown(() => staging.delete(recursive: true));

  AppUpdateService service({
    Map<String, Object?>? metadata,
    Future<http.Response> Function(http.Request)? assetResponse,
    AppUpdateTarget target = AppUpdateTarget.android,
  }) {
    final update = AppUpdateService(
      repository: repository,
      currentVersion: '1.0.9',
      target: target,
      staging: staging,
      client: MockClient((request) async {
        if (request.url.host == 'api.github.com') {
          return http.Response(jsonEncode(metadata ?? release()), 200);
        }
        return assetResponse == null
            ? http.Response.bytes(bytes, 200)
            : assetResponse(request);
      }),
    );
    addTearDown(update.close);
    return update;
  }

  test('按数值比较应用版本并匹配目标平台安装包', () async {
    expect((await service().check())?.version, '1.0.10');
    expect(await service(metadata: release(tag: 'v1.0.9')).check(), isNull);
    expect(await service(metadata: release(tag: 'v1.0.8')).check(), isNull);
    await expectLater(
      service(target: AppUpdateTarget.windows).check(),
      throwsA(updateError('release_asset_missing')),
    );
  });

  test('拒绝预发布、重复资产、缺失摘要与错误来源', () async {
    await expectLater(
      service(metadata: release(prerelease: true)).check(),
      throwsA(updateError('release_invalid')),
    );
    await expectLater(
      service(metadata: release(duplicate: true)).check(),
      throwsA(updateError('release_asset_missing')),
    );
    for (final invalid in [
      release(digest: ''),
      release(url: 'https://other.invalid/package.apk'),
    ]) {
      await expectLater(
        service(metadata: invalid).check(),
        throwsA(updateError('release_asset_invalid')),
      );
    }
  });

  test('从 GitHub 下载、上报进度并验证摘要', () async {
    final update = service(
      assetResponse: (request) async {
        if (request.url.host == 'github.com') {
          return http.Response(
            '',
            302,
            headers: {
              'location':
                  'https://release-assets.githubusercontent.com/example',
            },
          );
        }
        return http.Response.bytes(bytes, 200);
      },
    );
    final candidate = (await update.check())!;
    final progress = <int>[];
    final file = await update.download(
      candidate,
      onProgress: progress.add,
      cancelled: () => false,
    );
    expect(await file.readAsBytes(), bytes);
    expect(progress.last, bytes.length);
    await file.writeAsBytes(List.filled(bytes.length, 42));
    await expectLater(
      update.verify(file, candidate),
      throwsA(updateError('update_checksum')),
    );
  });

  test('失败或取消后删除暂存文件，阻止跳转到不受信任的主机', () async {
    final wrong = service(
      assetResponse: (_) async =>
          http.Response.bytes(List.filled(bytes.length, 42), 200),
    );
    final external = service(
      assetResponse: (_) async => http.Response(
        '',
        302,
        headers: {'location': 'https://other.invalid/package.apk'},
      ),
    );
    for (final (updater, cancelled, result) in [
      (wrong, false, 'update_checksum'),
      (service(), true, 'update_cancelled'),
      (external, false, 'update_redirect'),
    ]) {
      final candidate = (await updater.check())!;
      await expectLater(
        updater.download(
          candidate,
          onProgress: (_) {},
          cancelled: () => cancelled,
        ),
        throwsA(updateError(result)),
      );
      expect(await staging.list().toList(), isEmpty);
    }
  });
}

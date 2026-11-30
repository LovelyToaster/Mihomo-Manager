import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import '../../core/errors/app_exception.dart';
import '../../core/logging/app_logger.dart';
import '../../domain/models/models.dart';

class WebDavDownload {
  const WebDavDownload({this.bytes, this.etag, this.modifiedAt});

  /// A null body represents HTTP 304.
  final List<int>? bytes;
  final String? etag;
  final DateTime? modifiedAt;
  bool get notModified => bytes == null;
}

class WebDavService {
  WebDavService(
    this.logger, {
    http.Client? client,
    this.downloadTimeout = const Duration(seconds: 30),
  }) : _client = client ?? http.Client();

  final AppLogger logger;
  final http.Client _client;
  final Duration downloadTimeout;

  Future<RemoteFile> head(
    WebDavAccount account,
    String password,
    String remotePath,
  ) async {
    final uri = _resourceUri(account, remotePath);
    final response = await _client
        .head(uri, headers: _headers(account, password))
        .timeout(const Duration(seconds: 15));
    if (response.statusCode == 404) {
      return RemoteFile(path: remotePath, exists: false);
    }
    _ensureSuccess(response.statusCode, '读取 WebDAV 文件属性');
    return RemoteFile(
      path: remotePath,
      exists: true,
      etag: _header(response.headers, 'etag'),
      modifiedAt: _httpDate(_header(response.headers, 'last-modified')),
      size: int.tryParse(_header(response.headers, 'content-length') ?? ''),
    );
  }

  Future<List<RemoteFile>> list(
    WebDavAccount account,
    String password, {
    String remotePath = '',
  }) async {
    final uri = _resourceUri(account, remotePath);
    final request = http.Request('PROPFIND', uri)
      ..headers.addAll(<String, String>{
        ..._headers(account, password),
        'Depth': '1',
        'Content-Type': 'application/xml; charset=utf-8',
      })
      ..body = '''<?xml version="1.0" encoding="utf-8" ?>
<d:propfind xmlns:d="DAV:"><d:prop><d:getetag/><d:getlastmodified/><d:getcontentlength/><d:resourcetype/></d:prop></d:propfind>''';
    final response = await _client
        .send(request)
        .timeout(const Duration(seconds: 15));
    final result = await http.Response.fromStream(response);
    _ensureSuccess(result.statusCode, '浏览 WebDAV 目录');
    return _parsePropfind(result.body, account, currentPath: remotePath);
  }

  Future<List<int>> download(
    WebDavAccount account,
    String password,
    String remotePath,
  ) async {
    final result = await downloadVersion(account, password, remotePath);
    return result.bytes!;
  }

  Future<WebDavDownload> downloadVersion(
    WebDavAccount account,
    String password,
    String remotePath, {
    String? ifNoneMatch,
    int maxBytes = 16 * 1024 * 1024,
  }) async {
    final abort = Completer<void>();
    Future<WebDavDownload> fetch() async {
      final request = http.AbortableRequest(
        'GET',
        _resourceUri(account, remotePath),
        abortTrigger: abort.future,
      )..headers.addAll(_headers(account, password));
      if (ifNoneMatch != null) request.headers['If-None-Match'] = ifNoneMatch;
      final response = await _client.send(request);
      final etag = _header(response.headers, 'etag');
      final modifiedAt = _httpDate(_header(response.headers, 'last-modified'));
      if (response.statusCode == 304) {
        await response.stream.drain<void>();
        if (ifNoneMatch == null) {
          throw const AppException(
            'webdav_unexpected_304',
            'WebDAV 返回了无效的未修改响应。',
          );
        }
        return WebDavDownload(
          etag: etag ?? ifNoneMatch,
          modifiedAt: modifiedAt,
        );
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.stream.drain<void>();
        _ensureSuccess(response.statusCode, '下载 WebDAV 配置');
      }
      if (response.contentLength != null &&
          response.contentLength! > maxBytes) {
        throw const AppException(
          'webdav_config_too_large',
          'WebDAV 配置超过允许的文件大小。',
        );
      }
      final bytes = <int>[];
      await for (final chunk in response.stream) {
        if (bytes.length + chunk.length > maxBytes) {
          throw const AppException(
            'webdav_config_too_large',
            'WebDAV 配置超过允许的文件大小。',
          );
        }
        bytes.addAll(chunk);
      }
      return WebDavDownload(bytes: bytes, etag: etag, modifiedAt: modifiedAt);
    }

    try {
      return await fetch().timeout(
        downloadTimeout,
        onTimeout: () {
          if (!abort.isCompleted) abort.complete();
          throw const AppException(
            'webdav_download_timeout',
            '下载 WebDAV 配置超时，请稍后重试。',
          );
        },
      );
    } finally {
      if (!abort.isCompleted) abort.complete();
    }
  }

  Future<String?> upload(
    WebDavAccount account,
    String password,
    String remotePath,
    List<int> bytes, {
    String? ifMatch,
    bool createOnly = false,
  }) async {
    final uri = _resourceUri(account, remotePath);
    final headers = <String, String>{
      ..._headers(account, password),
      'Content-Type': 'text/yaml; charset=utf-8',
      'Content-Length': bytes.length.toString(),
    };
    if (ifMatch != null && ifMatch.isNotEmpty) headers['If-Match'] = ifMatch;
    if (createOnly) headers['If-None-Match'] = '*';
    final response = await _client
        .put(uri, headers: headers, body: bytes)
        .timeout(const Duration(seconds: 30));
    if (response.statusCode == 409 || response.statusCode == 412) {
      throw const AppException('webdav_conflict', '远端文件已变化，已阻止覆盖。');
    }
    _ensureSuccess(response.statusCode, '上传 WebDAV 配置');
    return _header(response.headers, 'etag');
  }

  Uri _resourceUri(WebDavAccount account, String remotePath) {
    final base = Uri.tryParse(account.baseUrl.trim());
    if (base == null || !base.hasScheme || base.host.isEmpty) {
      throw const AppException(
        'webdav_url_invalid',
        'WebDAV 地址无效，请填写完整的 HTTP(S) 地址。',
      );
    }
    if (base.scheme.toLowerCase() != 'https' &&
        base.scheme.toLowerCase() != 'http') {
      throw const AppException(
        'webdav_scheme_invalid',
        'WebDAV 只支持 HTTP 或 HTTPS。',
      );
    }
    final combined = <String>[
      ..._segments(account.remoteRoot),
      ..._segments(remotePath),
    ];
    final path = <String>[
      ...base.path.split('/').where((value) => value.isNotEmpty),
      ...combined,
    ].join('/');
    return base.replace(path: '/$path');
  }

  Map<String, String> _headers(
    WebDavAccount account,
    String password,
  ) => <String, String>{
    'Authorization':
        'Basic ${base64Encode(utf8.encode('${account.username}:$password'))}',
    'Accept': '*/*',
  };

  static List<String> _segments(String value) {
    final normalized = value.trim().replaceAll('\\', '/');
    if (normalized.isEmpty || normalized == '/') return const <String>[];
    if (normalized.startsWith('/') || normalized.contains('..')) {
      throw const AppException('webdav_path_invalid', '远端路径不能是绝对路径，也不能包含 ..。');
    }
    final values = normalized
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .toList(growable: false);
    if (values.any((segment) => segment == '.' || segment.contains('\u0000'))) {
      throw const AppException('webdav_path_invalid', '远端路径包含非法片段。');
    }
    return values;
  }

  List<RemoteFile> _parsePropfind(
    String body,
    WebDavAccount account, {
    required String currentPath,
  }) {
    try {
      final document = XmlDocument.parse(body);
      final result = <RemoteFile>[];
      final current = _normalizeRemotePath(currentPath);
      for (final response in document.descendants.whereType<XmlElement>().where(
        (element) => element.localName == 'response',
      )) {
        final href = _elementText(response, 'href');
        if (href == null) continue;
        final path = _relativeRemotePath(href, account);
        if (path == null || path == current) continue;
        final resourceType = response.descendants.whereType<XmlElement>().any(
          (element) => element.localName == 'collection',
        );
        result.add(
          RemoteFile(
            path: path,
            exists: true,
            etag: _elementText(response, 'getetag'),
            modifiedAt: _httpDate(_elementText(response, 'getlastmodified')),
            size: int.tryParse(
              _elementText(response, 'getcontentlength') ?? '',
            ),
            isCollection: resourceType,
          ),
        );
      }
      return result;
    } on XmlException catch (error) {
      throw AppException('webdav_xml_invalid', 'WebDAV 返回的目录 XML 无法解析：$error');
    }
  }

  String? _relativeRemotePath(String href, WebDavAccount account) {
    final parsed = Uri.tryParse(href.trim());
    var resourcePath = parsed?.path ?? href.split('?').first;
    resourcePath = resourcePath.replaceAll(RegExp(r'/+$'), '');
    var rootPath = _resourceUri(account, '').path;
    rootPath = rootPath.replaceAll(RegExp(r'/+$'), '');
    if (resourcePath == rootPath) return '';
    final prefix = rootPath.isEmpty ? '/' : '$rootPath/';
    if (resourcePath.startsWith(prefix)) {
      resourcePath = resourcePath.substring(prefix.length);
    } else if (resourcePath.startsWith('/')) {
      return null;
    }
    try {
      final segments = resourcePath
          .split('/')
          .where((segment) => segment.isNotEmpty)
          .map((segment) => Uri.decodeComponent(segment))
          .toList(growable: false);
      if (segments.any(
        (segment) =>
            segment == '.' || segment == '..' || segment.contains('\u0000'),
      )) {
        return null;
      }
      return segments.isEmpty ? '' : segments.join('/');
    } on FormatException {
      return null;
    }
  }

  static String _normalizeRemotePath(String value) => value
      .trim()
      .replaceAll('\\', '/')
      .split('/')
      .where((segment) => segment.isNotEmpty)
      .join('/');

  static String? _elementText(XmlElement parent, String localName) {
    for (final element in parent.descendants.whereType<XmlElement>()) {
      if (element.localName == localName) return element.innerText.trim();
    }
    return null;
  }

  static String? _header(Map<String, String> headers, String name) {
    final target = name.toLowerCase();
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == target) return entry.value;
    }
    return null;
  }

  static DateTime? _httpDate(String? value) {
    if (value == null || value.isEmpty) return null;
    try {
      return HttpDate.parse(value);
    } on FormatException {
      return null;
    }
  }

  static void _ensureSuccess(int status, String operation) {
    if (status < 200 || status >= 300) {
      throw AppException('webdav_http_error', '$operation失败：HTTP $status。');
    }
  }
}

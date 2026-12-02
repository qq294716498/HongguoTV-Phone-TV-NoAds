import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_build.dart';
import 'windows_update_runtime.dart';
import 'windows_update_cleanup.dart';
import 'app_layout.dart' show appVersion, windowsBuildNumber;

const updateRepository = 'qq294716498/HongguoTV-Phone-TV-NoAds';
const updateApi =
    'https://api.github.com/repos/$updateRepository/releases/latest';
const updatePage = 'https://github.com/$updateRepository/releases/latest';
const windowsUpdateApi =
    'https://api.github.com/repos/$updateRepository/releases?per_page=100';
const windowsUpdatePage = 'https://github.com/$updateRepository/releases';
const windowsUpdateMirror =
    'https://raw.githubusercontent.com/$updateRepository/windows-stable-channel/windows-stable.json';
const windowsUpdateJsdelivrMirrors = [
  'https://cdn.jsdelivr.net/gh/$updateRepository@windows-stable-channel/windows-stable.json',
  'https://fastly.jsdelivr.net/gh/$updateRepository@windows-stable-channel/windows-stable.json',
];

class UpdateMirrorRoute {
  const UpdateMirrorRoute({
    required this.id,
    required this.label,
    required this.shortLabel,
    this.prefix,
  });

  final String id;
  final String label;
  final String shortLabel;
  final String? prefix;

  bool get isAuto => id == 'auto';
  bool get isDirect => id == 'direct';
}

const updateMirrorAutoId = 'auto';
const updateMirrorDirectId = 'direct';

const updateMirrorRoutes = [
  UpdateMirrorRoute(
    id: updateMirrorAutoId,
    label: '自动选线（推荐）',
    shortLabel: '自动选线',
  ),
  UpdateMirrorRoute(
    id: 'gh-proxy-org',
    label: '镜像 1 · gh-proxy.org',
    shortLabel: '镜像 1',
    prefix: 'https://gh-proxy.org/',
  ),
  UpdateMirrorRoute(
    id: 'edgeone-gh-proxy',
    label: '镜像 2 · EdgeOne 加速',
    shortLabel: '镜像 2',
    prefix: 'https://edgeone.gh-proxy.org/',
  ),
  UpdateMirrorRoute(
    id: 'ghfast',
    label: '镜像 3 · ghfast.top',
    shortLabel: '镜像 3',
    prefix: 'https://ghfast.top/',
  ),
  UpdateMirrorRoute(
    id: 'gh-proxy-com',
    label: '镜像 4 · gh-proxy.com',
    shortLabel: '镜像 4',
    prefix: 'https://gh-proxy.com/',
  ),
  UpdateMirrorRoute(
    id: 'hk-gh-proxy',
    label: '镜像 5 · 香港节点',
    shortLabel: '镜像 5',
    prefix: 'https://hk.gh-proxy.org/',
  ),
  UpdateMirrorRoute(
    id: updateMirrorDirectId,
    label: 'GitHub 直连',
    shortLabel: 'GitHub 直连',
    prefix: '',
  ),
];

const _updateMirrorHosts = {
  'gh-proxy.org',
  'edgeone.gh-proxy.org',
  'ghfast.top',
  'gh-proxy.com',
  'hk.gh-proxy.org',
};

UpdateMirrorRoute updateMirrorRouteById(String? id) =>
    updateMirrorRoutes.firstWhere(
      (route) => route.id == id,
      orElse: () => updateMirrorRoutes.first,
    );

Uri updateMirrorUri(Uri target, UpdateMirrorRoute route) {
  final prefix = route.prefix;
  if (prefix == null || prefix.isEmpty) return target;
  return Uri.parse('$prefix$target');
}

final windowsUpdateTag = RegExp(r'^windows-v(\d+\.\d+\.\d+)-(\d+)$');
const updateMaximumBytes = 256 * 1024 * 1024;
const updateAbiOffsets = {
  'armeabi-v7a': 1000,
  'arm64-v8a': 2000,
  'x86_64': 4000,
};

class _UpdateMetadataTooLarge extends FormatException {
  const _UpdateMetadataTooLarge() : super('更新信息过大');
}

class InstalledApp {
  const InstalledApp({
    required this.version,
    required this.code,
    required this.abi,
  });
  final String version;
  final int code;
  final String abi;

  factory InstalledApp.fromMap(Map<Object?, Object?> data) {
    final version = data['version'];
    final code = data['code'];
    final abi = data['abi'];
    if (version is! String ||
        code is! int ||
        code <= 0 ||
        abi is! String ||
        !updateAbiOffsets.containsKey(abi)) {
      throw const FormatException('无法确认已安装版本与架构');
    }
    return InstalledApp(version: version, code: code, abi: abi);
  }
}

class AppRelease {
  const AppRelease({
    required this.version,
    required this.code,
    required this.abi,
    required this.notes,
    required this.url,
    required this.bytes,
    required this.sha256,
  });
  final String version;
  final int code;
  final String abi;
  final String notes;
  final Uri url;
  final int bytes;
  final String sha256;

  static AppRelease? parse(Map<String, dynamic> json, InstalledApp installed) {
    if (json['draft'] != false || json['prerelease'] != false) {
      throw const FormatException('更新信息不是正式稳定版本');
    }
    final tag = json['tag_name'];
    if (tag is! String) throw const FormatException('缺少版本标签');
    final match = RegExp(r'^app-v(\d+\.\d+\.\d+)-(\d+)$').firstMatch(tag);
    if (match == null) throw const FormatException('版本标签无法识别');
    final build = int.parse(match[2]!);
    final offset = updateAbiOffsets[installed.abi];
    if (offset == null || build < 1 || build >= 1000) {
      throw const FormatException('版本编号或设备架构不受支持');
    }
    final code = offset + build;
    if (code <= installed.code) return null;
    final version = match[1]!;
    final name = '果子乐-$version-${installed.abi}.apk';
    final accepted = <String>{name, 'HongguoTV-$version-${installed.abi}.apk'};
    final assets = json['assets'];
    if (assets is! List) throw const FormatException('缺少安装包列表');
    final matches = assets
        .whereType<Map>()
        .where((a) => accepted.contains(a['name']))
        .toList();
    if (matches.length != 1) throw const FormatException('未找到适合当前架构的唯一安装包');
    final asset = matches.single;
    final assetName = asset['name'] as String;
    final bytes = asset['size'];
    final digest = asset['digest'];
    final url = Uri.tryParse(asset['browser_download_url']?.toString() ?? '');
    final expected = Uri.parse(
      'https://github.com/$updateRepository/releases/download/$tag/$assetName',
    );
    if (bytes is! int ||
        bytes <= 0 ||
        bytes > updateMaximumBytes ||
        digest is! String ||
        !RegExp(r'^sha256:[a-fA-F0-9]{64}$').hasMatch(digest) ||
        asset['state'] != 'uploaded' ||
        url != expected) {
      throw const FormatException('安装包地址、大小或校验信息无效');
    }
    final body = json['body'];
    final notes = body is String && body.trim().isNotEmpty
        ? body
        : '此版本未提供更新说明。';
    return AppRelease(
      version: version,
      code: code,
      abi: installed.abi,
      notes: notes.length > 12000 ? '${notes.substring(0, 12000)}…' : notes,
      url: url!,
      bytes: bytes,
      sha256: digest.substring(7).toLowerCase(),
    );
  }

  static AppRelease? parseWindows(
    Map<String, dynamic> json,
    InstalledApp installed,
  ) {
    if (json['draft'] != false || json['prerelease'] != false) {
      throw const FormatException('更新信息不是 Windows 正式版本');
    }
    final tag = json['tag_name'];
    final match = tag is String ? windowsUpdateTag.firstMatch(tag) : null;
    if (match == null || installed.abi != 'windows-x64') {
      throw const FormatException('Windows 标签或架构无法识别');
    }
    final code = int.parse(match[2]!);
    if (code < 1 || code > 65535) throw const FormatException('Windows 版本编号无效');
    if (code <= installed.code) return null;
    final version = match[1]!;
    final name = 'HongguoTV-$version-windows-x64.zip';
    final assets = json['assets'];
    if (assets is! List) throw const FormatException('缺少 Windows 压缩包');
    final matches = assets
        .whereType<Map>()
        .where((a) => a['name'] == name)
        .toList();
    if (matches.length != 1) throw const FormatException('Windows 压缩包不唯一');
    final asset = matches.single;
    final bytes = asset['size'];
    final digest = asset['digest'];
    final url = Uri.tryParse(asset['browser_download_url']?.toString() ?? '');
    final expected = Uri.parse(
      'https://github.com/$updateRepository/releases/download/$tag/$name',
    );
    if (bytes is! int ||
        bytes <= 0 ||
        bytes > 512 * 1024 * 1024 ||
        digest is! String ||
        !RegExp(r'^sha256:[a-fA-F0-9]{64}$').hasMatch(digest) ||
        asset['state'] != 'uploaded' ||
        url != expected) {
      throw const FormatException('Windows 压缩包地址、大小或校验信息无效');
    }
    final body = json['body'];
    final notes = body is String && body.trim().isNotEmpty
        ? body
        : '此版本未提供更新说明。';
    return AppRelease(
      version: version,
      code: code,
      abi: installed.abi,
      notes: notes.length > 12000 ? '${notes.substring(0, 12000)}…' : notes,
      url: url!,
      bytes: bytes,
      sha256: digest.substring(7).toLowerCase(),
    );
  }

  Map<String, Object> get validation => {
    'version': version,
    'code': code,
    'abi': abi,
    'bytes': bytes,
    'sha256': sha256,
  };
}

bool _trustedDirectDownloadUrl(Uri uri, {required bool initial}) {
  if (uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      uri.port != 443 ||
      uri.fragment.isNotEmpty) {
    return false;
  }
  if (uri.host == 'github.com') {
    return uri.query.isEmpty &&
        uri.path.startsWith('/$updateRepository/releases/download/') &&
        uri.pathSegments.length == 6 &&
        !uri.pathSegments.any((s) => s == '..' || s == '.');
  }
  return !initial &&
      (uri.host == 'release-assets.githubusercontent.com' ||
          uri.host == 'objects.githubusercontent.com');
}

bool _trustedDirectMetadataUrl(Uri uri) =>
    uri.toString() == updateApi ||
    uri.toString() == windowsUpdateApi ||
    uri.toString() == windowsUpdateMirror ||
    windowsUpdateJsdelivrMirrors.contains(uri.toString());

bool trustedUpdateUrl(
  Uri uri, {
  required bool metadata,
  required bool initial,
}) {
  if (uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      uri.port != 443 ||
      uri.fragment.isNotEmpty) {
    return false;
  }
  if (_updateMirrorHosts.contains(uri.host)) {
    final raw = uri.path.startsWith('/') ? uri.path.substring(1) : uri.path;
    final embedded = Uri.tryParse(uri.hasQuery ? '$raw?${uri.query}' : raw);
    if (embedded == null) return false;
    return metadata
        ? _trustedDirectMetadataUrl(embedded)
        : _trustedDirectDownloadUrl(embedded, initial: initial);
  }
  if (metadata) {
    return _trustedDirectMetadataUrl(uri);
  }
  return _trustedDirectDownloadUrl(uri, initial: initial);
}

abstract class UpdateTransport {
  Future<Map<String, dynamic>> latest();
  Future<void> download(
    AppRelease release,
    File output,
    void Function(int) progress,
  );
  void cancel();
}

class GithubUpdateTransport implements UpdateTransport {
  GithubUpdateTransport({
    HttpClient Function()? clientFactory,
    this.windows = false,
    this.mirrorRouteId,
    this.onRouteChanged,
  }) : clientFactory = clientFactory ?? HttpClient.new;
  final HttpClient Function()? clientFactory;
  final bool windows;
  final String Function()? mirrorRouteId;
  final void Function(String label)? onRouteChanged;
  HttpClient? _active;
  bool _cancelled = false;

  List<UpdateMirrorRoute> _downloadRoutes() {
    final direct = updateMirrorRouteById(updateMirrorDirectId);
    final selectedId = mirrorRouteId?.call();
    if (selectedId == null) return [direct];
    final selected = updateMirrorRouteById(selectedId);
    if (selected.isDirect) return [direct];
    if (selected.isAuto) {
      return [
        for (final route in updateMirrorRoutes)
          if (!route.isAuto && !route.isDirect) route,
        direct,
      ];
    }
    return [selected, direct];
  }

  List<UpdateMirrorRoute> _metadataMirrors() {
    final selectedId = mirrorRouteId?.call();
    if (selectedId == null || selectedId == updateMirrorDirectId) {
      return const [];
    }
    final selected = updateMirrorRouteById(selectedId);
    if (selected.isAuto) {
      return [
        for (final route in updateMirrorRoutes)
          if (!route.isAuto && !route.isDirect) route,
      ];
    }
    return [selected];
  }

  Future<HttpClientResponse> _open(
    HttpClient client,
    Uri uri, {
    required bool metadata,
  }) async {
    for (var redirects = 0; redirects <= 5; redirects++) {
      if (_cancelled || !identical(_active, client)) {
        throw const UpdateCancelled();
      }
      if (!trustedUpdateUrl(uri, metadata: metadata, initial: redirects == 0)) {
        throw const FormatException('更新地址或重定向不受信任');
      }
      final request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 15));
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      request.headers.set(HttpHeaders.userAgentHeader, 'HongguoTV-Updater');
      request.headers.set(
        HttpHeaders.acceptHeader,
        metadata ? 'application/vnd.github+json' : 'application/octet-stream',
      );
      if (metadata && uri.host == 'api.github.com') {
        request.headers.set('X-GitHub-Api-Version', '2022-11-28');
      }
      if (metadata) {
        request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      }
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        if (location == null) throw const FormatException('更新重定向缺少地址');
        await response.drain<void>().timeout(const Duration(seconds: 5));
        uri = uri.resolve(location);
        continue;
      }
      if (response.statusCode != 200) {
        await response.drain<void>().timeout(const Duration(seconds: 5));
        throw HttpException(
          response.statusCode == 403 || response.statusCode == 429
              ? 'GitHub 暂时限流，请稍后手动重试'
              : 'GitHub 更新请求失败（${response.statusCode}）',
        );
      }
      final encoding = response.headers.value(
        HttpHeaders.contentEncodingHeader,
      );
      if (encoding != null && encoding.toLowerCase() != 'identity') {
        throw const FormatException('更新服务器返回了不支持的压缩内容');
      }
      return response;
    }
    throw const FormatException('更新重定向次数过多');
  }

  HttpClient _begin() {
    _cancelled = false;
    final client = (clientFactory ?? HttpClient.new)()
      ..connectionTimeout = const Duration(seconds: 15)
      ..autoUncompress = false;
    _active = client;
    return client;
  }

  @override
  Future<Map<String, dynamic>> latest() async {
    final client = _begin();
    try {
      final mirrors = _metadataMirrors();
      Object? lastError;
      try {
        final data = await _metadata(
          client,
          windows ? windowsUpdateApi : updateApi,
        );
        if (windows) return selectWindowsRelease(data);
        if (data is! Map<String, dynamic>) {
          throw const FormatException('更新信息格式错误');
        }
        return data;
      } on _UpdateMetadataTooLarge catch (error) {
        if (!windows && mirrors.isEmpty) rethrow;
        lastError = error;
      } on HttpException catch (error) {
        if (!windows && mirrors.isEmpty) rethrow;
        lastError = error;
      } on SocketException catch (error) {
        if (!windows && mirrors.isEmpty) rethrow;
        lastError = error;
      } on TimeoutException catch (error) {
        if (!windows && mirrors.isEmpty) rethrow;
        lastError = error;
      }
      if (windows) {
        final candidates = [
          windowsUpdateMirror,
          if (mirrors.isNotEmpty) ...windowsUpdateJsdelivrMirrors,
          for (final route in mirrors)
            updateMirrorUri(Uri.parse(windowsUpdateMirror), route).toString(),
        ];
        for (var i = 0; i < candidates.length; i++) {
          try {
            return parseWindowsMirror(await _metadata(client, candidates[i]));
          } catch (error) {
            if (error is UpdateCancelled || i == candidates.length - 1) rethrow;
            lastError = error;
          }
        }
      } else {
        for (var i = 0; i < mirrors.length; i++) {
          final target = updateMirrorUri(
            Uri.parse(updateApi),
            mirrors[i],
          ).toString();
          try {
            final data = await _metadata(client, target);
            if (data is! Map<String, dynamic>) {
              throw const FormatException('更新信息格式错误');
            }
            return data;
          } catch (error) {
            if (error is UpdateCancelled || i == mirrors.length - 1) rethrow;
            lastError = error;
          }
        }
      }
      if (lastError is Object) throw lastError;
      throw const FormatException('更新信息获取失败');
    } finally {
      client.close(force: true);
      if (identical(_active, client)) _active = null;
    }
  }

  Future<Object?> _metadata(HttpClient client, String url) async {
    return (() async {
      final response = await _open(client, Uri.parse(url), metadata: true);
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 15))) {
        bytes.addAll(chunk);
        if (bytes.length > 1024 * 1024) throw const _UpdateMetadataTooLarge();
      }
      return jsonDecode(utf8.decode(bytes));
    })().timeout(const Duration(seconds: 45));
  }

  @override
  Future<void> download(
    AppRelease release,
    File output,
    void Function(int) progress,
  ) async {
    final routes = _downloadRoutes();
    Object? lastError;
    for (var i = 0; i < routes.length; i++) {
      final route = routes[i];
      onRouteChanged?.call(route.label);
      if (i > 0) progress(0);
      final client = _begin();
      IOSink? sink;
      try {
        await (() async {
          final target = updateMirrorUri(release.url, route);
          final response = await _open(client, target, metadata: false);
          if (response.contentLength != -1 &&
              response.contentLength != release.bytes) {
            throw const FormatException('下载大小与发布信息不一致');
          }
          sink = output.openWrite();
          var received = 0;
          var buffered = 0;
          await for (final chunk in response.timeout(
            const Duration(seconds: 30),
          )) {
            if (_cancelled || !identical(_active, client)) {
              throw const UpdateCancelled();
            }
            received += chunk.length;
            if (received > release.bytes) {
              throw const FormatException('安装包超出预期大小');
            }
            sink!.add(chunk);
            buffered += chunk.length;
            if (buffered >= 1024 * 1024) {
              await sink!.flush();
              buffered = 0;
            }
            progress(received);
          }
          if (_cancelled || !identical(_active, client)) {
            throw const UpdateCancelled();
          }
          await sink!.flush();
          if (received != release.bytes) {
            throw const FormatException('下载不完整，请重试');
          }
        })().timeout(const Duration(minutes: 30));
        return;
      } catch (error) {
        if (error is UpdateCancelled || _cancelled || i == routes.length - 1) {
          rethrow;
        }
        lastError = error;
      } finally {
        client.close(force: true);
        await sink?.close();
        if (identical(_active, client)) _active = null;
      }
    }
    if (lastError is Object) throw lastError;
  }

  @override
  void cancel() {
    _cancelled = true;
    _active?.close(force: true);
  }
}

Map<String, dynamic> parseWindowsMirror(Object? data) {
  if (data is! Map<String, dynamic> ||
      data['schema'] != 1 ||
      data['release'] is! Map<String, dynamic>) {
    throw const FormatException('Windows 更新清单格式错误');
  }
  final release = data['release'] as Map<String, dynamic>;
  AppRelease.parseWindows(
    release,
    const InstalledApp(version: '0.0.0', code: 0, abi: 'windows-x64'),
  );
  return release;
}

Map<String, dynamic> selectWindowsRelease(Object? data) {
  if (data is! List) throw const FormatException('Windows 更新列表格式错误');
  final candidates = data
      .whereType<Map<String, dynamic>>()
      .where(
        (item) =>
            item['draft'] == false &&
            item['prerelease'] == false &&
            item['tag_name'] is String &&
            windowsUpdateTag.hasMatch(item['tag_name'] as String),
      )
      .toList();
  candidates.sort(
    (a, b) =>
        int.parse(
          windowsUpdateTag.firstMatch(b['tag_name'] as String)![2]!,
        ).compareTo(
          int.parse(windowsUpdateTag.firstMatch(a['tag_name'] as String)![2]!),
        ),
  );
  if (candidates.isEmpty) throw const FormatException('尚无可用的 Windows 正式版本');
  return candidates.first;
}

class UpdateCancelled implements Exception {
  const UpdateCancelled();
}

enum UpdateStage {
  idle,
  checking,
  available,
  downloading,
  validating,
  ready,
  permission,
  installValidating,
  installing,
  failed,
}

abstract class UpdatePlatform {
  Future<InstalledApp> installed();
  Future<String> directory();
  Future<void> validate(AppRelease release);
  Future<bool> canInstall();
  Future<void> openPermission();
  Future<String> install(AppRelease release);
}

class AndroidUpdatePlatform implements UpdatePlatform {
  static const channel = MethodChannel('hongguo/updates');
  @override
  Future<InstalledApp> installed() async => InstalledApp.fromMap(
    (await channel.invokeMapMethod<Object?, Object?>('installedInfo')) ?? {},
  );
  @override
  Future<String> directory() async =>
      (await channel.invokeMethod<String>('directory'))!;
  @override
  Future<void> validate(AppRelease release) =>
      channel.invokeMethod<void>('validate', release.validation);
  @override
  Future<bool> canInstall() async =>
      await channel.invokeMethod<bool>('canInstall') == true;
  @override
  Future<void> openPermission() => channel.invokeMethod<void>('openPermission');
  @override
  Future<String> install(AppRelease release) async =>
      await channel.invokeMethod<String>('install', release.validation) ??
      'returned';
}

class WindowsUpdatePlatform implements UpdatePlatform {
  @override
  Future<InstalledApp> installed() async => const InstalledApp(
    version: appVersion,
    code: windowsBuildNumber,
    abi: 'windows-x64',
  );
  @override
  Future<String> directory() async =>
      '${(await getApplicationSupportDirectory()).path}/windows-updates';
  @override
  Future<void> validate(AppRelease release) async {
    if (release.abi != 'windows-x64') throw const FormatException('更新架构不匹配');
    final file = File('${await directory()}/pending.zip');
    if (await file.length() != release.bytes ||
        (await sha256.bind(file.openRead()).first).toString() !=
            release.sha256) {
      throw const FormatException('Windows 压缩包大小或 SHA-256 校验失败');
    }
  }

  @override
  Future<bool> canInstall() async => true;
  @override
  Future<void> openPermission() async {}
  @override
  Future<String> install(AppRelease release) async {
    await validate(release);
    return WindowsUpdateRuntime.install(
      zipPath: '${await directory()}/pending.zip',
      version: release.version,
      build: release.code,
    );
  }
}

class AppUpdates extends ChangeNotifier {
  AppUpdates({
    required this.preferences,
    this.supportedEdition = publicUpdatesEnabled,
    UpdateTransport? transport,
    UpdatePlatform? platform,
    DateTime Function()? now,
    bool? windows,
  }) : windows = windows ?? Platform.isWindows,
       platform =
           platform ??
           ((windows ?? Platform.isWindows)
               ? WindowsUpdatePlatform()
               : AndroidUpdatePlatform()),
       now = now ?? DateTime.now {
    this.transport =
        transport ??
        GithubUpdateTransport(
          windows: this.windows,
          mirrorRouteId: () => mirrorRouteId,
          onRouteChanged: _onRouteChanged,
        );
    final skipped = preferences.get(_skippedKey);
    _skippedRelease = skipped is String ? skipped : null;
  }
  static AppUpdates? current;
  static const _mirrorRouteKey = 'app_update_mirror_route_v1';
  final SharedPreferences preferences;
  final bool supportedEdition;
  final bool windows;
  late final UpdateTransport transport;
  final UpdatePlatform platform;
  final DateTime Function() now;
  InstalledApp? installedApp;
  AppRelease? release;
  UpdateStage stage = UpdateStage.idle;
  String message = '启动后自动检查，也可手动检查更新';
  String? installationFailure;
  String? activeRouteLabel;
  double? downloadBytesPerSecond;
  int downloaded = 0;
  bool _disposed = false;
  bool _cancelled = false;
  File? _file;
  File? _partial;
  DateTime? _lastAttempt;
  bool _permissionOpened = false;
  bool _startupCleaned = false;
  String? _skippedRelease;
  bool _savingSkip = false;
  String get _cacheKey => windows
      ? 'app_update_windows_stable_cache_v1'
      : 'app_update_stable_cache_v1';
  String get _checkedKey => windows
      ? 'app_update_windows_stable_checked_at_v1'
      : 'app_update_checked_at_v1';
  String get _pendingName => windows ? 'pending.zip' : 'pending.apk';
  bool get busy =>
      _savingSkip ||
      [
        UpdateStage.checking,
        UpdateStage.downloading,
        UpdateStage.validating,
        UpdateStage.installValidating,
        UpdateStage.installing,
      ].contains(stage);
  bool get automatic => preferences.getBool('app_update_automatic') ?? true;
  String get mirrorRouteId =>
      updateMirrorRouteById(preferences.getString(_mirrorRouteKey)).id;
  bool get hasUpdate => release != null;
  String get _skippedKey => windows
      ? 'app_update_windows_stable_skipped_release_v1'
      : 'app_update_android_stable_skipped_release_v1';
  String _releaseIdentity(AppRelease candidate) {
    final offset = windows ? 0 : updateAbiOffsets[candidate.abi]!;
    return '${windows ? 'windows' : 'android'}:${candidate.version}+${candidate.code - offset}';
  }

  void _onRouteChanged(String label) {
    if (_disposed) return;
    activeRouteLabel = label;
    if (stage == UpdateStage.downloading && release != null) {
      message = '正在通过 $label 下载 ${release!.version}，可取消';
      _notify();
    }
  }

  Future<void> setMirrorRoute(String id) async {
    final normalized = updateMirrorRouteById(id).id;
    await preferences.setString(_mirrorRouteKey, normalized);
    _notify();
  }

  bool get currentVersionSkipped =>
      release != null && _skippedRelease == _releaseIdentity(release!);
  bool get showAutomaticPrompt => hasUpdate && !currentVersionSkipped;

  Future<void> skipCurrentVersion() async {
    final candidate = release;
    if (!supportedEdition ||
        _disposed ||
        busy ||
        candidate == null ||
        currentVersionSkipped ||
        stage == UpdateStage.permission) {
      return;
    }
    final previous = _skippedRelease;
    final identity = _releaseIdentity(candidate);
    _savingSkip = true;
    message = '正在保存 ${candidate.version} 的跳过记录…';
    _notify();
    try {
      if (!await preferences.setString(_skippedKey, identity)) {
        throw StateError('跳过记录未保存');
      }
      if (_disposed) return;
      _skippedRelease = identity;
      message = '已跳过 ${candidate.version} 的自动提示，仍可在设置中下载或安装';
    } catch (error) {
      try {
        if (previous == null) {
          await preferences.remove(_skippedKey);
        } else {
          await preferences.setString(_skippedKey, previous);
        }
      } catch (_) {}
      if (_disposed) return;
      message = '无法保存跳过记录：${_error(error)}';
    } finally {
      _savingSkip = false;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void reportWindowsStartupFailure(String failure) {
    if (!windows || _disposed) return;
    installationFailure = failure;
    _notify();
  }

  Future<void> setAutomatic(bool value) async {
    await preferences.setBool('app_update_automatic', value);
    _notify();
  }

  Future<void> check({bool manual = false}) async {
    if (!supportedEdition) {
      message = '当前构建不使用此更新频道，请手动获取相同站源范围的版本';
      _notify();
      return;
    }
    if (_disposed ||
        busy ||
        stage == UpdateStage.permission ||
        (!manual && !automatic)) {
      return;
    }
    if (!manual && stage == UpdateStage.ready && !currentVersionSkipped) return;
    final attemptAge = _lastAttempt == null
        ? null
        : now().difference(_lastAttempt!);
    if (!manual &&
        attemptAge != null &&
        !attemptAge.isNegative &&
        attemptAge < const Duration(hours: 1)) {
      return;
    }
    _lastAttempt = now();
    final prepared = stage == UpdateStage.ready ? release : null;
    stage = UpdateStage.checking;
    message = windows ? '正在检查 Windows 正式版本…' : '正在检查稳定版本…';
    _notify();
    try {
      installedApp = await platform.installed().timeout(
        const Duration(seconds: 5),
      );
      if (_disposed) return;
      await _cleanCompletedUpdate();
      if (_disposed) return;
      final last = preferences.getInt(_checkedKey);
      final age = last == null
          ? null
          : now().difference(DateTime.fromMillisecondsSinceEpoch(last));
      final fresh =
          age != null && !age.isNegative && age < const Duration(hours: 12);
      final cached = preferences.getString(_cacheKey);
      Map<String, dynamic>? data;
      if (!manual && fresh && cached != null) {
        try {
          data = jsonDecode(cached) as Map<String, dynamic>;
        } catch (_) {}
      }
      if (_disposed) return;
      data ??= await transport.latest();
      if (_disposed) return;
      final candidate = windows
          ? AppRelease.parseWindows(data, installedApp!)
          : AppRelease.parse(data, installedApp!);
      await preferences.setString(_cacheKey, jsonEncode(data));
      if (manual || !fresh) {
        await preferences.setInt(_checkedKey, now().millisecondsSinceEpoch);
      }
      if (_disposed) return;
      release = candidate;
      final keepPrepared =
          candidate != null &&
          prepared != null &&
          mapEquals(candidate.validation, prepared.validation);
      stage = candidate == null
          ? UpdateStage.idle
          : keepPrepared
          ? UpdateStage.ready
          : UpdateStage.available;
      final channel = windows ? 'Windows 正式版本' : '稳定版本';
      message = candidate == null
          ? '已是最新$channel'
          : keepPrepared
          ? '该版本已下载校验，可从设置安装'
          : '发现$channel ${candidate.version}';
      if (currentVersionSkipped) message += '；已跳过自动提示，仍可手动更新';
    } catch (error) {
      if (_disposed) return;
      final keepPrepared =
          prepared != null &&
          installedApp != null &&
          prepared.abi == installedApp!.abi &&
          prepared.code > installedApp!.code;
      release = keepPrepared ? prepared : null;
      stage = keepPrepared ? UpdateStage.ready : UpdateStage.failed;
      message = '暂时无法检查更新：${_error(error)}';
      if (keepPrepared) message += '；已校验的安装包保留，可从设置安装';
    }
    _notify();
  }

  Future<bool> _candidateStillNewer(AppRelease candidate) async {
    final current = await platform.installed().timeout(
      const Duration(seconds: 5),
    );
    if (_disposed) return false;
    installedApp = current;
    if (candidate.abi != current.abi) {
      release = null;
      throw const FormatException('安装架构已变化，请重新检查更新');
    }
    if (candidate.code > current.code) return true;
    await _removeFile();
    await preferences.remove('app_update_installing_code');
    if (_disposed) return false;
    release = null;
    stage = UpdateStage.idle;
    message = '当前已安装 ${current.version}，无需重复下载或安装';
    _notify();
    return false;
  }

  Future<void> download() async {
    final candidate = release;
    if (!supportedEdition ||
        _disposed ||
        busy ||
        candidate == null ||
        stage == UpdateStage.permission) {
      return;
    }
    _cancelled = false;
    stage = UpdateStage.downloading;
    downloaded = 0;
    activeRouteLabel = null;
    downloadBytesPerSecond = null;
    message = '正在确认当前版本…';
    _notify();
    RandomAccessFile? cacheLock;
    try {
      if (!await _candidateStillNewer(candidate)) return;
      if (_cancelled || _disposed) throw const UpdateCancelled();
      message = '正在下载 ${candidate.version}，可取消';
      final progressClock = Stopwatch()..start();
      var notifiedAt = -200;
      var lastSampleAt = 0;
      var lastSampleBytes = 0;
      final directory = Directory(await platform.directory());
      await directory.create(recursive: true);
      if (windows) cacheLock = await lockWindowsUpdateCache(directory);
      _file = File('${directory.path}/$_pendingName');
      _partial = File('${directory.path}/$_pendingName.part');
      await _removeFile();
      if (_cancelled || _disposed) throw const UpdateCancelled();
      await transport.download(candidate, _partial!, (bytes) {
        if (_cancelled || _disposed || stage != UpdateStage.downloading) return;
        if (bytes == 0) {
          lastSampleAt = progressClock.elapsedMilliseconds;
          lastSampleBytes = 0;
          downloadBytesPerSecond = null;
        }
        downloaded = bytes;
        final elapsed = progressClock.elapsedMilliseconds;
        if (bytes == candidate.bytes || elapsed - notifiedAt >= 200) {
          final dtMs = elapsed - lastSampleAt;
          if (dtMs >= 400 && bytes >= lastSampleBytes) {
            downloadBytesPerSecond = (bytes - lastSampleBytes) * 1000 / dtMs;
            lastSampleAt = elapsed;
            lastSampleBytes = bytes;
          }
          notifiedAt = elapsed;
          _notify();
        }
      });
      if (_cancelled || _disposed) throw const UpdateCancelled();
      await _partial!.rename(_file!.path);
      if (_cancelled || _disposed) throw const UpdateCancelled();
      downloadBytesPerSecond = null;
      stage = UpdateStage.validating;
      message = windows ? '正在验证压缩包大小与 SHA-256…' : '正在验证大小、SHA-256、签名、版本与架构…';
      _notify();
      await platform.validate(candidate);
      if (_cancelled || _disposed) throw const UpdateCancelled();
      stage = UpdateStage.ready;
      message = windows
          ? '下载校验通过。暂停播放后点击安装并重启，启动确认成功后清理本次缓存和旧版备份。'
          : '安装包验证通过。点击安装后由 Android 确认';
    } catch (error) {
      if (!windows || cacheLock != null) await _removeFile();
      if (_disposed) return;
      stage = _cancelled ? UpdateStage.available : UpdateStage.failed;
      message = _cancelled ? '已取消下载，可重新下载' : '下载或验证失败：${_error(error)}';
    } finally {
      if (cacheLock != null) {
        await cacheLock.unlock();
        await cacheLock.close();
      }
    }
    _notify();
  }

  void cancelDownload() {
    if (stage != UpdateStage.downloading && stage != UpdateStage.validating) {
      return;
    }
    _cancelled = true;
    transport.cancel();
    message = '正在取消…';
    _notify();
  }

  Future<void> install() async {
    final candidate = release;
    if (!supportedEdition ||
        _disposed ||
        busy ||
        stage != UpdateStage.ready ||
        candidate == null) {
      return;
    }
    stage = UpdateStage.installValidating;
    message = '正在重新验证安装包…';
    _notify();
    try {
      if (!await _candidateStillNewer(candidate)) return;
      await platform.validate(candidate);
      if (_disposed) return;
      if (windows) {
        final result = await platform.install(candidate);
        if (_disposed) return;
        stage = UpdateStage.ready;
        message = result == 'playing'
            ? '正在播放或准备下一集。请先暂停，再点击安装并重启。'
            : '更新事务已准备，正在保存并重启。';
        _notify();
        return;
      }
      final allowed = await platform.canInstall();
      if (_disposed) return;
      if (!allowed) {
        stage = UpdateStage.permission;
        message = 'Android 需要允许本应用安装更新。只有你能在系统设置中开启';
      } else {
        stage = UpdateStage.installing;
        message = '请在 Android 安装界面确认；返回或取消不会删除观看记录';
        _notify();
        await preferences.setInt('app_update_installing_code', candidate.code);
        if (_disposed) return;
        final result = await platform.install(candidate);
        if (_disposed) return;
        installedApp = await platform.installed();
        if (installedApp!.code >= candidate.code) {
          await _removeFile();
          release = null;
          stage = UpdateStage.idle;
          message = '更新已安装';
        } else {
          stage = UpdateStage.ready;
          message = result == 'cancelled'
              ? '安装已取消，可稍后重试'
              : '已返回应用，尚未确认更新安装，可重试';
        }
      }
    } catch (error) {
      if (_disposed) return;
      stage = UpdateStage.failed;
      message = '无法安装更新：${_error(error)}';
    }
    _notify();
  }

  Future<void> openPermission() async {
    if (stage != UpdateStage.permission) return;
    if (_permissionOpened) return;
    _permissionOpened = true;
    try {
      await platform.openPermission();
    } catch (error) {
      _permissionOpened = false;
      message = '无法打开安装权限设置：${_error(error)}';
      _notify();
    }
  }

  Future<void> returnedFromSettings() async {
    if (stage != UpdateStage.permission || _disposed || !_permissionOpened) {
      return;
    }
    _permissionOpened = false;
    try {
      final allowed = await platform.canInstall();
      if (_disposed || stage != UpdateStage.permission) return;
      stage = UpdateStage.ready;
      message = allowed ? '安装权限已开启，请再次点击安装确认' : '未开启安装权限，可稍后重试安装';
    } catch (error) {
      message = '无法确认安装权限：${_error(error)}';
    }
    _notify();
  }

  void cancelPermission() {
    if (stage != UpdateStage.permission) return;
    _permissionOpened = false;
    stage = UpdateStage.ready;
    message = '已取消权限设置，安装包保留，可稍后安装';
    _notify();
  }

  Future<void> _cleanCompletedUpdate() async {
    final code = preferences.getInt('app_update_installing_code');
    final complete =
        code != null && installedApp != null && installedApp!.code >= code;
    if (_startupCleaned && !complete) return;
    final path = await platform.directory();
    if (_disposed) return;
    _file = File('$path/$_pendingName');
    _partial = File('$path/$_pendingName.part');
    try {
      if (await _partial!.exists()) await _partial!.delete();
    } catch (_) {}
    _startupCleaned = true;
    if (complete) {
      await _removeFile();
      await preferences.remove('app_update_installing_code');
    }
  }

  Future<void> _removeFile() async {
    for (final file in [_file, _partial]) {
      try {
        if (file != null && await file.exists()) await file.delete();
      } catch (_) {}
    }
  }

  String _error(Object error) => error is PlatformException
      ? (error.message ?? error.code)
      : error.toString();

  @override
  void dispose() {
    _disposed = true;
    transport.cancel();
    super.dispose();
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'models.dart';
import 'danmaku_models.dart';
import 'background_downloads.dart';
import 'local_store.dart';
import 'app_build.dart';
import 'source_status.dart';
import 'ranking_models.dart';
import 'cover_decoder.dart';
import 'catalog_updates.dart';
import 'download_collections.dart';
import 'resource_settings.dart';

typedef _NativeRequest = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _DartRequest = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _NativeFree = Void Function(Pointer<Utf8>);
typedef _DartFree = void Function(Pointer<Utf8>);

_DartRequest? _nativeRequestFn;
_DartFree? _nativeFreeFn;

void _ensureNativeLoaded() {
  if (_nativeRequestFn != null && _nativeFreeFn != null) return;
  final DynamicLibrary library;
  if (Platform.isAndroid) {
    library = DynamicLibrary.open('libduanju_core.so');
  } else if (Platform.isWindows) {
    library = DynamicLibrary.open(
      path.join(path.dirname(Platform.resolvedExecutable), 'duanju_core.dll'),
    );
  } else if (Platform.isMacOS) {
    library = DynamicLibrary.open(
      path.join(
        path.dirname(Platform.resolvedExecutable),
        '..',
        'Frameworks',
        'libduanju_core.dylib',
      ),
    );
  } else if (Platform.isIOS) {
    library = DynamicLibrary.process();
  } else {
    throw UnsupportedError('当前首版支持 Android 手机和 Windows 电脑');
  }
  _nativeRequestFn = library.lookupFunction<_NativeRequest, _DartRequest>(
    'DuanjuRequest',
  );
  _nativeFreeFn = library.lookupFunction<_NativeFree, _DartFree>('DuanjuFree');
}

String _nativeRequest(String body) {
  _ensureNativeLoaded();
  final request = _nativeRequestFn!;
  final free = _nativeFreeFn!;
  final input = body.toNativeUtf8();
  Pointer<Utf8> output = nullptr;
  try {
    output = request(input);
    if (output == nullptr) {
      throw StateError('本地核心没有返回结果');
    }
    return output.toDartString();
  } finally {
    malloc.free(input);
    if (output != nullptr) {
      free(output);
    }
  }
}

Map<String, dynamic> _decodedNativeRequest(String body) =>
    jsonDecode(_nativeRequest(body)) as Map<String, dynamic>;

void _nativeWorkerEntry(SendPort initPort) {
  final commands = ReceivePort();
  initPort.send(commands.sendPort);
  commands.listen((message) {
    if (message == null) {
      commands.close();
      return;
    }
    final request = message as (SendPort, String);
    final reply = request.$1;
    try {
      reply.send((true, _decodedNativeRequest(request.$2)));
    } catch (error) {
      reply.send((false, error.toString()));
    }
  });
}

class _NativeWorker {
  _NativeWorker._({
    required this.isolate,
    required this.commands,
    required this.exitPort,
    required this.errorPort,
    required this.onDied,
  });

  final Isolate isolate;
  final SendPort commands;
  final ReceivePort exitPort;
  final ReceivePort errorPort;
  final void Function(_NativeWorker worker) onDied;
  Timer? idleTimer;
  bool dead = false;
  void Function(Object error)? _onFailure;

  void _die(Object error) {
    if (dead) return;
    dead = true;
    idleTimer?.cancel();
    idleTimer = null;
    exitPort.close();
    errorPort.close();
    onDied(this);
    _onFailure?.call(error);
    _onFailure = null;
  }

  static Future<_NativeWorker> spawn(
    void Function(_NativeWorker worker) onDied, {
    void Function(SendPort initPort) entryPoint = _nativeWorkerEntry,
  }) async {
    final ready = ReceivePort();
    final exitPort = ReceivePort();
    final errorPort = ReceivePort();
    final completer = Completer<SendPort>();
    _NativeWorker? worker;
    Object? earlyError;

    void fail(Object error) {
      if (!completer.isCompleted) {
        completer.completeError(error);
      } else if (worker != null) {
        worker._die(error);
      } else {
        earlyError ??= error;
      }
    }

    ready.listen((message) {
      if (!completer.isCompleted && message is SendPort) {
        completer.complete(message);
      }
    });
    exitPort.listen((_) => fail(StateError('本地核心工作线程已退出')));
    errorPort.listen((message) => fail(StateError('本地核心工作线程异常: $message')));
    Isolate? isolate;
    try {
      isolate = await Isolate.spawn(
        entryPoint,
        ready.sendPort,
        onExit: exitPort.sendPort,
        onError: errorPort.sendPort,
        errorsAreFatal: true,
      );
      final commands = await completer.future;
      if (earlyError != null) throw earlyError!;
      ready.close();
      worker = _NativeWorker._(
        isolate: isolate,
        commands: commands,
        exitPort: exitPort,
        errorPort: errorPort,
        onDied: onDied,
      );
      return worker;
    } catch (_) {
      ready.close();
      exitPort.close();
      errorPort.close();
      isolate?.kill(priority: Isolate.immediate);
      rethrow;
    }
  }

  Future<Map<String, dynamic>> run(String body) {
    if (dead) return Future.error(StateError('本地核心工作线程不可用'));
    final reply = ReceivePort();
    final completer = Completer<Map<String, dynamic>>();
    _onFailure = (error) {
      if (!completer.isCompleted) completer.completeError(error);
    };
    reply.listen((message) {
      if (completer.isCompleted) return;
      final result = message as (bool, Object?);
      if (result.$1) {
        completer.complete(result.$2! as Map<String, dynamic>);
      } else {
        completer.completeError(StateError(result.$2.toString()));
      }
    });
    commands.send((reply.sendPort, body));
    return completer.future.whenComplete(() {
      _onFailure = null;
      reply.close();
    });
  }

  void dispose() {
    if (dead) return;
    dead = true;
    idleTimer?.cancel();
    idleTimer = null;
    commands.send(null);
    exitPort.close();
    errorPort.close();
  }
}

@visibleForTesting
class NativeWorkerPool {
  NativeWorkerPool({
    this.maxIdle = 4,
    this.idleTtl = const Duration(seconds: 10),
    void Function(SendPort initPort) entryPoint = _nativeWorkerEntry,
  }) : _entryPoint = entryPoint;

  static final instance = NativeWorkerPool();
  final int maxIdle;
  final Duration idleTtl;
  final void Function(SendPort initPort) _entryPoint;
  final _idle = <_NativeWorker>[];

  @visibleForTesting
  int get idleCount => _idle.length;

  @visibleForTesting
  void dispose() {
    final workers = List<_NativeWorker>.of(_idle);
    _idle.clear();
    for (final worker in workers) {
      worker.dispose();
    }
  }

  Future<Map<String, dynamic>> run(String body) async {
    _NativeWorker? worker;
    while (_idle.isNotEmpty) {
      final candidate = _idle.removeLast();
      candidate.idleTimer?.cancel();
      candidate.idleTimer = null;
      if (!candidate.dead) {
        worker = candidate;
        break;
      }
    }
    worker ??= await _NativeWorker.spawn(_idle.remove, entryPoint: _entryPoint);
    try {
      final response = await worker.run(body);
      if (!worker.dead) {
        if (_idle.length < maxIdle) {
          final current = worker;
          current.idleTimer = Timer(idleTtl, () {
            if (_idle.remove(current)) current.dispose();
          });
          _idle.add(current);
        } else {
          worker.dispose();
        }
      }
      return response;
    } catch (_) {
      worker.dispose();
      rethrow;
    }
  }
}

class AppFailure implements Exception {
  AppFailure(this.message, {this.code = '', this.retryAt});

  factory AppFailure.fromResponse(Map<String, dynamic> response) {
    final retryAt = response['retryAt'];
    return AppFailure(
      response['error'] as String? ?? '读取失败，请重试',
      code: response['code'] as String? ?? '',
      retryAt: retryAt is String ? DateTime.tryParse(retryAt) : null,
    );
  }

  final String message;
  final String code;
  final DateTime? retryAt;
  @override
  String toString() => message;
}

abstract class AppRepository {
  SeasonLookupSession seasonLookup() => SeasonLookupSession(this);
  String get hongguoRoute => 'auto';
  set hongguoRoute(String value) {}

  Future<Map<String, dynamic>> lan(
    String command,
    Map<String, dynamic> payload,
  ) async => throw AppFailure('当前环境不支持设备互联');
  Future<PlaybackPlan?> prepareHandoff(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) => preload(drama, episode, quality: quality);
  Future<void> cancelHandoff() async {}
  Future<ResourceSettings> resourceSettings() async => const ResourceSettings();
  Future<ResourceSettings> saveResourceSettings(
    ResourceSettings settings,
  ) async => throw AppFailure('当前环境不支持资源设置');
  final catalogUpdates = CatalogUpdates();
  Future<void> cancelPreload() async {}
  Future<PlaybackPlan> preloadStatus(Drama drama, PlaybackPlan plan) async =>
      plan;
  Future<void> setPreloadPaused(
    Drama drama,
    PlaybackPlan plan,
    bool paused,
  ) async {}
  Future<PlaybackPlan?> preloadRoute(
    Drama drama,
    Episode episode, {
    required int quality,
    required bool online,
    required String route,
    String? previousSession,
  }) => preload(drama, episode, quality: quality, online: online);
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) async => null;
  Future<void> cancelDanmaku() async {}
  Future<DanmakuPage> danmaku(
    PlaybackPlan plan, {
    required int startMs,
    required int durationMs,
  }) async => throw AppFailure('当前环境不支持弹幕');
  Future<void> cancelCatalog() async {}
  Future<void> cancelSuggestions() async {}
  Future<void> cancelRecommendations() async {}
  Future<Drama?> supplementMetadata(Drama drama) async => null;
  Future<CatalogPage> recommendations(
    String genre, {
    bool more = false,
    bool force = false,
  }) async => throw AppFailure('当前环境不支持红果推荐');
  Future<List<RankingBoard>> rankingBoards() async => const [];
  Future<RankingPage> rankings(
    String board, {
    int page = 1,
    bool force = false,
  }) async => throw AppFailure('当前环境不支持榜单');
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async => const [CatalogCategory.all];
  bool get supportsSourceManagement => false;
  Future<SourceStatus> sourceStatus(String source) async =>
      SourceStatus.fromJson({'source': source});
  Future<SourceStatus> startSourceJob(
    String source,
    String operation, {
    Drama? drama,
  }) async => throw AppFailure('当前环境不支持站源管理');
  Future<SourceStatus> cancelSourceJob(String source) async =>
      throw AppFailure('当前环境不支持站源管理');
  Future<List<String>> suggestions(String query) async => const [];
  Future<Map<String, dynamic>> storage() async => {};
  Future<String> downloadDirectory() async =>
      (await storage())['directory'] as String? ?? '';
  Future<void> moveDownloads(String directory) async =>
      throw AppFailure('当前环境不支持迁移');
  Future<int> workLease(String id, String command) async => 0;
  bool get supportsDownloads => false;
  Future<List<DownloadJob>> downloads() async => [];
  Future<int> enqueueDownloads(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) async => throw AppFailure('当前环境不支持下载');
  Future<void> controlDownloads(String command, {String id = ''}) async {}
  Future<DownloadBatchResult> controlDownloadBatch(
    String command,
    List<String> ids, {
    Map<String, String> expectedVersions = const {},
  }) async {
    if (expectedVersions.isNotEmpty) throw AppFailure('当前环境不支持校验后清理原分集');
    final completed = <String>[], failures = <String, String>{};
    for (final id in ids.toSet()) {
      try {
        await controlDownloads(command, id: id);
        completed.add(id);
      } catch (error) {
        failures[id] = error.toString();
      }
    }
    return DownloadBatchResult(completed: completed, failures: failures);
  }

  Future<int> updateDownloadCollection(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) => enqueueDownloads(detail, episodes, quality: quality);
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async =>
      null;
  Future<PlaybackPlan?> localPlaybackForPlayer(Drama drama, Episode episode) =>
      localPlayback(drama, episode);
  Future<PlaybackPlan> resolveOnline(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) => resolve(drama, episode, quality: quality);
  Future<void> initialize();
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    bool force = false,
  });
  Future<CatalogPage> cached(String source, {String category = ''});
  Future<String> cover(Drama drama, {bool force = false});
  Future<DramaDetail> detail(Drama drama);
  Future<PlaybackPlan> resolve(Drama drama, Episode episode, {int quality = 0});
  Future<PlaybackPlan> fallback(PlaybackPlan current);
  Future<void> cancelPlayback();
  Future<void> release(String session);
}

class SeasonLookupSession {
  SeasonLookupSession(this.repository);

  final AppRepository repository;
  bool _closed = false;
  int _generation = 0;

  void _ensureOpen() {
    if (_closed) {
      throw AppFailure('下一季查询已取消', code: 'next_season_cancelled');
    }
  }

  Future<T> _guard<T>(Future<T> Function() request) async {
    _ensureOpen();
    final generation = _generation;
    final result = await request();
    _ensureOpen();
    if (generation != _generation) {
      throw AppFailure('下一季查询已取消', code: 'next_season_cancelled');
    }
    return result;
  }

  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    bool force = false,
  }) => _guard(
    () => repository.catalog(source, page: page, query: query, force: force),
  );

  Future<Drama?> metadata(Drama drama) =>
      _guard(() => repository.supplementMetadata(drama));

  Future<DramaDetail> detail(Drama drama) =>
      _guard(() => repository.detail(drama));

  Future<void> cancelPending() async {
    if (!_closed) _generation++;
  }

  Future<void> dispose() async {
    _closed = true;
  }
}

class _NativeSeasonLookupSession extends SeasonLookupSession {
  _NativeSeasonLookupSession(this.owner, this.slot)
    : _access = owner.access,
      _epoch = owner.access?.profileEpoch,
      super(owner);

  final NativeRepository owner;
  final int slot;
  final LocalStore? _access;
  final int? _epoch;
  Future<void>? _disposing;
  String get _scope => 'season-$slot-';

  @override
  void _ensureOpen() {
    super._ensureOpen();
    if (!identical(owner.access, _access) ||
        owner.access?.profileEpoch != _epoch) {
      throw AppFailure('下一季查询已取消', code: 'next_season_cancelled');
    }
  }

  void _validateDrama(Drama drama) {
    if (drama.source != 'hongguo' ||
        !RegExp(r'^hongguo:[0-9]{1,32}$').hasMatch(drama.id)) {
      throw AppFailure('续季剧集信息无效', code: 'next_season_invalid');
    }
  }

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    bool force = false,
  }) => _guard(() async {
    if (source != 'hongguo') {
      throw AppFailure('续季站源无效', code: 'next_season_invalid');
    }
    return CatalogPage.fromJson(
      await owner._read('${_scope}catalog', {
        'action': 'catalog',
        'background': true,
        'source': source,
        'page': page,
        'query': query,
        'force': force,
      }),
    );
  });

  @override
  Future<Drama?> metadata(Drama drama) => _guard(() async {
    _validateDrama(drama);
    final result = await owner._read('${_scope}metadata', {
      'action': 'seasonMetadata',
      'background': true,
      'drama': drama.toJson(),
    });
    final fresh = Drama.fromJson(
      Map<String, dynamic>.from(result['drama'] as Map),
    );
    if (fresh.id != drama.id || fresh.source != drama.source) {
      throw AppFailure('续季剧集信息不一致', code: 'next_season_ambiguous');
    }
    return fresh;
  });

  @override
  Future<DramaDetail> detail(Drama drama) => _guard(() async {
    _validateDrama(drama);
    final result = await owner._read('${_scope}detail', {
      'action': 'detail',
      'background': true,
      'drama': drama.toJson(),
    });
    final fresh = DramaDetail.fromJson(result);
    if (fresh.drama.id != drama.id || fresh.drama.source != drama.source) {
      throw AppFailure('续季剧集信息不一致', code: 'next_season_ambiguous');
    }
    return fresh;
  });

  @override
  Future<void> cancelPending() async {
    if (_closed) return;
    await super.cancelPending();
    await owner._cancelReads(_scope);
  }

  @override
  Future<void> dispose() {
    _closed = true;
    return _disposing ??= owner._cancelReads(_scope).whenComplete(() {
      owner._seasonLookupSlots.remove(slot);
    });
  }
}

class NativeRepository extends AppRepository {
  static final _coverDecoder = CoverDecoder();
  NativeRepository({this.background = false}) : _transport = null;
  factory NativeRepository.test({
    required Future<Map<String, dynamic>> Function(Map<String, dynamic>)
    transport,
  }) => NativeRepository._test(transport);
  NativeRepository._test(this._transport) : background = true;

  final bool background;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic>)? _transport;
  LocalStore? access;
  final _readOwner = DateTime.now().microsecondsSinceEpoch.toString();
  int _readSequence = 0;
  final _activeReads = <String, int>{};
  final _seasonLookupSlots = <int>{};

  @override
  SeasonLookupSession seasonLookup() {
    var slot = 0;
    while (_seasonLookupSlots.contains(slot)) {
      slot++;
    }
    _seasonLookupSlots.add(slot);
    return _NativeSeasonLookupSession(this, slot);
  }

  @override
  Future<Map<String, dynamic>> lan(
    String command,
    Map<String, dynamic> payload,
  ) => _call({'action': 'lan', 'command': command, 'lan': payload});

  String _hongguoRoute = 'auto';
  @override
  String get hongguoRoute => _hongguoRoute;
  @override
  set hongguoRoute(String value) => _hongguoRoute = value;

  @override
  Future<PlaybackPlan?> prepareHandoff(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async {
    final data = await _read('handoff', {
      'action': 'prepareHandoff',
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      if (_hongguoRoute != 'auto') 'route': _hongguoRoute,
      'force': access != null && !access!.canDownload,
    });
    return PlaybackPlan.fromJson(data);
  }

  @override
  Future<void> cancelHandoff() => _cancelReads('handoff');

  void _adminPermission() {
    if (access != null && (access!.locked || !access!.profile.admin)) {
      throw AppFailure('仅管理员可修改本机资源设置');
    }
  }

  @override
  Future<ResourceSettings> resourceSettings() async {
    _adminPermission();
    return ResourceSettings.fromJson(
      await _call({'action': 'resourceSettings'}),
    );
  }

  @override
  Future<ResourceSettings> saveResourceSettings(
    ResourceSettings settings,
  ) async {
    _adminPermission();
    return ResourceSettings.fromJson(
      await _call({
        'action': 'saveResourceSettings',
        'settings': settings.toJson(),
      }),
    );
  }

  Future<Map<String, dynamic>> _read(
    String scope,
    Map<String, dynamic> input,
  ) async {
    final sequence = ++_readSequence;
    _activeReads[scope] = sequence;
    try {
      return await _call({
        ...input,
        'session': '$_readOwner:$scope',
        'sequence': sequence,
      });
    } finally {
      if (_activeReads[scope] == sequence) _activeReads.remove(scope);
    }
  }

  Future<void> _cancelReads(String prefix) async {
    final reads = _activeReads.entries
        .where((entry) => entry.key.startsWith(prefix))
        .toList();
    await Future.wait(
      reads.map((entry) async {
        try {
          await _call({
            'action': 'cancelRead',
            'session': '$_readOwner:${entry.key}',
            'sequence': entry.value,
          });
        } catch (_) {}
      }),
    );
  }

  @override
  Future<void> cancelDanmaku() => _cancelReads('danmaku');

  @override
  Future<void> cancelPreload() => _cancelReads('preload');

  @override
  Future<PlaybackPlan> preloadStatus(Drama drama, PlaybackPlan plan) async =>
      PlaybackPlan.fromJson(
        await _call({
          'action': 'preloadStatus',
          'drama': drama.toJson(),
          'playbackSession': plan.session,
        }),
      );

  @override
  Future<void> setPreloadPaused(
    Drama drama,
    PlaybackPlan plan,
    bool paused,
  ) async {
    await _call({
      'action': 'setPreloadPaused',
      'drama': drama.toJson(),
      'playbackSession': plan.session,
      'paused': paused,
    });
  }

  @override
  Future<PlaybackPlan?> preload(
    Drama drama,
    Episode episode, {
    int quality = 0,
    bool online = false,
  }) => preloadRoute(
    drama,
    episode,
    quality: quality,
    online: online,
    route: _hongguoRoute,
  );

  @override
  Future<PlaybackPlan?> preloadRoute(
    Drama drama,
    Episode episode, {
    required int quality,
    required bool online,
    required String route,
    String? previousSession,
  }) async => PlaybackPlan.fromJson(
    await _read('preload', {
      'action': 'preload',
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      if (route != 'auto') 'route': route,
      'playbackSession': ?previousSession,
      'force': online || access?.canDownload == false,
    }),
  );

  @override
  Future<DanmakuPage> danmaku(
    PlaybackPlan plan, {
    required int startMs,
    required int durationMs,
  }) async {
    _authorize('hongguo');
    if (plan.session.isEmpty || plan.danmakuId.isEmpty) {
      throw AppFailure('本集暂不支持弹幕');
    }
    return DanmakuPage.fromJson(
      await _read('danmaku', {
        'action': 'danmaku',
        'playbackSession': plan.session,
        'startMs': startMs,
        'durationMs': durationMs,
      }),
      episodeId: plan.danmakuId,
      startMs: startMs,
      durationMs: durationMs,
    );
  }

  @override
  Future<void> cancelCatalog() => _cancelReads('catalog-');
  @override
  Future<void> cancelSuggestions() => _cancelReads('suggestions');
  @override
  Future<void> cancelRecommendations() => _cancelReads('recommendations-');

  @override
  Future<CatalogPage> recommendations(
    String genre, {
    bool more = false,
    bool force = false,
  }) async {
    _authorize('hongguo');
    return CatalogPage.fromJson(
      await _read('recommendations-$genre', {
        'action': 'recommendations',
        'category': genre,
        'command': more ? 'more' : '',
        'force': force,
      }),
    );
  }

  @override
  Future<Drama?> supplementMetadata(Drama drama) async {
    if (!(drama.source == 'hongguo' && drama.onlineDate.isEmpty ||
        drama.source == 'huangdou' &&
            (drama.heat.isEmpty || drama.vipStatus == null))) {
      return null;
    }
    final result = await _read('metadata', {
      'action': 'metadata',
      'drama': drama.toJson(),
    });
    return Drama.fromJson(Map<String, dynamic>.from(result['drama'] as Map));
  }

  @override
  bool get supportsSourceManagement => true;

  @override
  Future<List<RankingBoard>> rankingBoards() async {
    final result = await _call({'action': 'rankingBoards'});
    return [
          for (final row in result['items'] as List? ?? [])
            RankingBoard.fromJson(Map<String, dynamic>.from(row as Map)),
        ]
        .where(
          (board) =>
              SourceSite.isAvailable(board.source) &&
              (access?.allowsSource(board.source) ?? true),
        )
        .toList();
  }

  @override
  Future<RankingPage> rankings(
    String board, {
    int page = 1,
    bool force = false,
  }) async => RankingPage.fromJson(
    await _call({
      'action': 'rankings',
      'board': board,
      'page': page,
      'force': force,
    }),
  );

  @override
  Future<SourceStatus> sourceStatus(String source) async =>
      SourceStatus.fromJson(
        await _call({'action': 'sourceStatus', 'source': source}),
      );

  @override
  Future<SourceStatus> startSourceJob(
    String source,
    String operation, {
    Drama? drama,
  }) async {
    _authorize(source);
    if (drama != null && drama.source != source) throw AppFailure('站源与剧集不匹配');
    final epoch = access?.profileEpoch;
    await BackgroundDownloads.ensureStarted();
    if (epoch != access?.profileEpoch) throw AppFailure('用户已切换，请重新操作');
    return SourceStatus.fromJson(
      await _call({
        'action': 'sourceJob',
        'source': source,
        'command': operation,
        if (drama != null) 'drama': drama.toJson(),
      }),
    );
  }

  @override
  Future<SourceStatus> cancelSourceJob(String source) async =>
      SourceStatus.fromJson(
        await _call({'action': 'cancelSourceJob', 'source': source}),
      );

  void _authorize(String source, {bool download = false}) {
    if (!SourceSite.isAvailable(source)) {
      throw AppFailure('当前版本不包含此站源');
    }
    if (access == null) return;
    if (access!.locked ||
        !access!.allowsSource(source) ||
        download && !access!.canDownload) {
      throw AppFailure('当前用户没有此操作权限');
    }
  }

  void _downloadPermission() {
    if (access != null && (access!.locked || !access!.canDownload)) {
      throw AppFailure('当前用户仅支持在线观看');
    }
  }

  @override
  Future<List<String>> suggestions(String query) async {
    _authorize('hongguo');
    final result = await _read('suggestions', {
      'action': 'suggestions',
      'query': query,
    });
    return (result['items'] as List? ?? []).whereType<String>().toList();
  }

  @override
  Future<String> downloadDirectory() async {
    _downloadPermission();
    return (await _call({'action': 'downloadDirectory'}))['directory']
            as String? ??
        '';
  }

  @override
  Future<Map<String, dynamic>> storage() async {
    _downloadPermission();
    return _call({'action': 'storage'});
  }

  @override
  Future<void> moveDownloads(String directory) async {
    _downloadPermission();
    if (access != null && !access!.profile.admin) {
      throw AppFailure('仅管理员可更改下载目录');
    }
    await BackgroundDownloads.ensureStarted();
    await workLease('storage', 'start');
    try {
      await _call({'action': 'moveDownloads', 'directory': directory});
    } finally {
      await workLease('storage', 'end');
    }
  }

  @override
  Future<int> workLease(String id, String command) async => intValue(
    (await _call({
      'action': 'workLease',
      'jobId': id,
      'command': command,
    }))['count'],
  );
  int _playbackSequence = DateTime.now().microsecondsSinceEpoch;

  Future<Map<String, dynamic>> _call(Map<String, dynamic> input) async {
    try {
      final action = input['action'] as String;
      final unrestricted =
          {
            'initialize',
            'registerDevice',
            'release',
            'cancelPlayback',
            'cancelRead',
            'updateSystemProxy',
          }.contains(action) ||
          action == 'workLease' && input['command'] == 'end' ||
          action == 'lan' &&
              {
                'stop',
                'respond',
                'cancel',
                'disconnect',
              }.contains(input['command']);
      final epoch = access?.profileEpoch;
      if (!unrestricted && access?.locked == true) throw AppFailure('请先解锁当前用户');
      if (action == 'rankings') {
        _authorize(RankingBoard.sourceForID(input['board'] as String));
      }
      if (action == 'recommendations' ||
          action == 'cachedRecommendations' ||
          action == 'suggestions' ||
          action == 'danmaku') {
        _authorize('hongguo');
      }
      if ({
        'catalog',
        'cached',
        'categories',
        'sourceStatus',
        'sourceJob',
        'cancelSourceJob',
      }.contains(action)) {
        _authorize(input['source'] as String);
      }
      if ({
        'cover',
        'prepareCover',
        'detail',
        'metadata',
        'seasonMetadata',
        'resolve',
        'preload',
        'preloadStatus',
        'setPreloadPaused',
        'prepareHandoff',
        'enqueueDownloads',
        'localPlayback',
      }.contains(action)) {
        _authorize(
          (input['drama'] as Map)['source'] as String,
          download: action == 'enqueueDownloads' || action == 'localPlayback',
        );
      }
      if (!unrestricted &&
          {
            'downloads',
            'controlDownloads',
            'controlDownloadBatch',
            'storage',
            'downloadDirectory',
            'moveDownloads',
            'workLease',
          }.contains(action)) {
        _downloadPermission();
      }
      if (action == 'resolve' && access != null && !access!.canDownload) {
        input['force'] = true;
      }
      final body = jsonEncode(input);
      final response =
          await (_transport?.call(input) ?? NativeWorkerPool.instance.run(body))
              .timeout(
                Duration(
                  seconds: action == 'moveDownloads'
                      ? 620
                      : action == 'danmaku'
                      ? 15
                      : action == 'preload'
                      ? 20
                      : 70,
                ),
              );
      if (response['ok'] != true) {
        throw AppFailure.fromResponse(response);
      }
      final data = response['data'];
      if (!unrestricted && epoch != access?.profileEpoch) {
        if (action != 'setPreloadPaused' &&
            data is Map &&
            data['session'] is String) {
          await release(data['session'] as String);
        }
        if (action == 'workLease' && input['command'] == 'start') {
          await workLease(input['jobId'] as String, 'end');
        }
        throw AppFailure('用户已切换，请重新操作');
      }
      return data is Map ? Map<String, dynamic>.from(data) : {};
    } on AppFailure {
      rethrow;
    } on TimeoutException {
      if ({'resolve', 'fallback'}.contains(input['action']) &&
          input['sequence'] == _playbackSequence) {
        unawaited(cancelPlayback().catchError((Object _) {}));
      }
      if (input['session'] is String &&
          input['sequence'] is int &&
          {
            'catalog',
            'categories',
            'suggestions',
            'recommendations',
            'metadata',
            'seasonMetadata',
            'detail',
            'danmaku',
            'preload',
            'prepareHandoff',
          }.contains(input['action'])) {
        unawaited(
          _call({
            'action': 'cancelRead',
            'session': input['session'],
            'sequence': input['sequence'],
          }).catchError((Object _) => <String, dynamic>{}),
        );
      }
      throw AppFailure('站源响应超时，请重试');
    } catch (_) {
      throw AppFailure('本地核心加载失败，请使用完整安装包重新安装');
    }
  }

  @override
  Future<void> initialize() async {
    final directory = await getApplicationSupportDirectory();
    final build = await _call({
      'action': 'initialize',
      'directory': directory.path,
    });
    if (build['allSources'] != allSourcesEnabled) {
      throw AppFailure('应用与原生核心的站源版本不一致，请使用完整安装包重新安装');
    }
    if (!background) await BackgroundDownloads.prepare();
    if (!background) {
      SystemProxyMonitor.start((value) async {
        await _call({'action': 'updateSystemProxy', 'systemProxy': value});
      });
    }
  }

  Future<void> registerDevice() async {
    final result = await _call({'action': 'registerDevice'});
    if (result['registered'] != true) {
      throw AppFailure('设备注册未完成，请重试');
    }
  }

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async {
    final result = await _read('categories-$source', {
      'action': 'categories',
      'source': source,
      'force': force,
    });
    return [
      for (final row in result['items'] as List? ?? const [])
        CatalogCategory.fromJson(Map<String, dynamic>.from(row as Map)),
    ];
  }

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    bool force = false,
  }) async => CatalogPage.fromJson(
    await _read('catalog-$source', {
      'action': 'catalog',
      'source': source,
      'page': page,
      'query': query,
      'category': category,
      'force': force,
    }),
  );
  @override
  Future<CatalogPage> cached(String source, {String category = ''}) async =>
      CatalogPage.fromJson(
        await _call({
          'action': 'cached',
          'source': source,
          'category': category,
        }),
      );
  @override
  Future<String> cover(Drama drama, {bool force = false}) async {
    final epoch = access?.profileEpoch;
    final result = await _call({
      'action': 'cover',
      'drama': drama.toJson(),
      'force': force,
    });
    final file = result['path'] as String? ?? '';
    if (file.isEmpty) throw AppFailure('海报暂不可用');
    if (result['heic'] != true) return file;
    final converted = await _coverDecoder.convert(
      file,
      () => _call({'action': 'prepareCover', 'drama': drama.toJson()}),
      force: force,
    );
    _authorize(drama.source);
    if (epoch != access?.profileEpoch) throw AppFailure('用户已切换，请重新操作');
    return converted;
  }

  @override
  Future<DramaDetail> detail(Drama drama) async => DramaDetail.fromJson(
    await _call({'action': 'detail', 'drama': drama.toJson()}),
  );
  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async => PlaybackPlan.fromJson(
    await _call({
      'action': 'resolve',
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      if (_hongguoRoute != 'auto') 'route': _hongguoRoute,
      'sequence': ++_playbackSequence,
    }),
  );
  @override
  Future<PlaybackPlan> fallback(PlaybackPlan current) async =>
      PlaybackPlan.fromJson(
        await _call({
          'action': 'fallback',
          'session': current.session,
          'sequence': ++_playbackSequence,
        }),
      );
  @override
  Future<void> cancelPlayback() async {
    await _call({'action': 'cancelPlayback', 'sequence': ++_playbackSequence});
  }

  @override
  bool get supportsDownloads => access?.canDownload ?? true;

  @override
  Future<List<DownloadJob>> downloads() async {
    final result = await _call({'action': 'downloads'});
    return (result['jobs'] as List? ?? [])
        .whereType<Map>()
        .map((value) => DownloadJob.fromJson(Map<String, dynamic>.from(value)))
        .where(
          (job) =>
              SourceSite.isAvailable(job.drama.source) &&
              (access == null || access!.allowsSource(job.drama.source)),
        )
        .toList();
  }

  static const downloadBatchSize = 500;

  @override
  Future<int> enqueueDownloads(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) => _enqueueDownloadBatches(detail, episodes, quality: quality);

  @override
  Future<int> updateDownloadCollection(
    DramaDetail detail,
    List<Episode> episodes, {
    int quality = 0,
  }) =>
      _enqueueDownloadBatches(detail, episodes, quality: quality, force: true);

  Future<int> _enqueueDownloadBatches(
    DramaDetail detail,
    List<Episode> episodes, {
    required int quality,
    bool force = false,
  }) async {
    _authorize(detail.drama.source, download: true);
    final epoch = access?.profileEpoch;
    await BackgroundDownloads.ensureStarted();
    if (epoch != access?.profileEpoch) throw AppFailure('用户已切换，请重新操作');
    var added = 0;
    var offset = 0;
    while (offset < episodes.length || offset == 0) {
      final end = offset + downloadBatchSize;
      final chunk = episodes.sublist(
        offset,
        end < episodes.length ? end : episodes.length,
      );
      final result = await _call({
        'action': 'enqueueDownloads',
        if (force) 'force': true,
        'drama': detail.drama.toJson(),
        'quality': quality,
        'entries': chunk
            .map((episode) => {'chapter': episode.raw, 'index': episode.number})
            .toList(),
      });
      added += intValue(result['added']);
      offset = end;
      if (epoch != access?.profileEpoch) {
        throw AppFailure('用户已切换，请重新操作；已加入的任务保留');
      }
    }
    return added;
  }

  @override
  Future<DownloadBatchResult> controlDownloadBatch(
    String command,
    List<String> ids, {
    Map<String, String> expectedVersions = const {},
  }) async {
    _downloadPermission();
    final epoch = access?.profileEpoch;
    if (ids.isEmpty || ids.length > downloadBatchSize) {
      throw AppFailure('每批请选择 1 至 $downloadBatchSize 个任务');
    }
    final visible = (await downloads()).map((job) => job.id).toSet();
    if (ids.any((id) => !visible.contains(id))) {
      throw AppFailure('部分任务已删除或当前用户无权操作，请刷新');
    }
    if (command == 'resume') await BackgroundDownloads.ensureStarted();
    if (epoch != access?.profileEpoch) throw AppFailure('用户已切换，请重新操作');
    return DownloadBatchResult.fromJson(
      await _call({
        'action': 'controlDownloadBatch',
        'command': command,
        'jobIds': ids,
        if (expectedVersions.isNotEmpty) 'expectedVersions': expectedVersions,
      }),
    );
  }

  @override
  Future<void> controlDownloads(String command, {String id = ''}) async {
    _downloadPermission();
    if (command == 'resume' || command == 'resumeAll') {
      await BackgroundDownloads.ensureStarted();
    }
    if (access != null && !access!.profile.admin) {
      final visible = await downloads();
      if (command == 'pauseAll' || command == 'resumeAll') {
        for (final job in visible.where(
          (job) => command == 'pauseAll' ? job.active : job.resumable,
        )) {
          await _call({
            'action': 'controlDownloads',
            'command': command == 'pauseAll' ? 'pause' : 'resume',
            'jobId': job.id,
          });
        }
        return;
      }
      if (!visible.any((job) => job.id == id)) {
        throw AppFailure('当前用户没有此下载任务权限');
      }
    }
    await _call({
      'action': 'controlDownloads',
      'command': command,
      'jobId': id,
    });
  }

  @override
  Future<PlaybackPlan?> localPlayback(Drama drama, Episode episode) async {
    final result = await _call({
      'action': 'localPlayback',
      'drama': drama.toJson(),
      'index': episode.number,
    });
    if ((result['url'] as String? ?? '').isEmpty) return null;
    return PlaybackPlan.fromJson(result);
  }

  @override
  Future<PlaybackPlan?> localPlaybackForPlayer(
    Drama drama,
    Episode episode,
  ) async {
    final result = await _call({
      'action': 'localPlayback',
      'command': 'play',
      'drama': drama.toJson(),
      'index': episode.number,
    });
    if ((result['url'] as String? ?? '').isEmpty) return null;
    return PlaybackPlan.fromJson(result);
  }

  @override
  Future<PlaybackPlan> resolveOnline(
    Drama drama,
    Episode episode, {
    int quality = 0,
  }) async => PlaybackPlan.fromJson(
    await _call({
      'action': 'resolve',
      'drama': drama.toJson(),
      'chapter': episode.raw,
      'index': episode.number,
      'quality': quality,
      if (_hongguoRoute != 'auto') 'route': _hongguoRoute,
      'force': true,
      'sequence': ++_playbackSequence,
    }),
  );

  @override
  Future<void> release(String session) async {
    if (session.isEmpty) {
      return;
    }
    try {
      await _call({'action': 'release', 'session': session});
    } catch (_) {}
  }
}

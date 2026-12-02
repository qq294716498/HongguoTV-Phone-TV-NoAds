import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';

import 'app_layout.dart';
import 'danmaku_models.dart';
import 'models.dart';
import 'episode_browser.dart';
import 'playback_preferences.dart';
import 'watch_reminder_settings.dart';
import 'video_enhancement.dart';
import 'video_enhancement_settings.dart';
import 'diary_service.dart';

enum PlayerMenuSection { episodes, speed, quality, settings, danmaku }

class PlayerMenu extends StatefulWidget {
  const PlayerMenu({
    super.key,
    required this.section,
    required this.episodes,
    required this.currentIndex,
    required this.preferences,
    required this.qualities,
    required this.actualQuality,
    required this.local,
    required this.favorite,
    required this.mobile,
    required this.onEpisode,
    required this.onPreferences,
    required this.onFavorite,
    this.showDanmaku = false,
    this.mobileReminders = true,
    this.danmakuStatus = '',
    this.onRetryDanmaku,
    this.preloadStatus = '',
    this.enhancement,
    this.onCompareEnhancement,
    this.onAllSeasons,
  });

  final PlayerMenuSection section;
  final List<Episode> episodes;
  final int currentIndex;
  final PlaybackPreferences preferences;
  final List<int> qualities;
  final int actualQuality;
  final bool local;
  final bool favorite;
  final bool mobile;
  final bool showDanmaku;
  final bool mobileReminders;
  final String danmakuStatus;
  final VoidCallback? onRetryDanmaku;
  final String preloadStatus;
  final VideoEnhancementController? enhancement;
  final VoidCallback? onCompareEnhancement;
  final VoidCallback? onAllSeasons;
  final ValueChanged<int> onEpisode;
  final Future<void> Function(PlaybackPreferences) onPreferences;
  final Future<void> Function() onFavorite;

  @override
  State<PlayerMenu> createState() => _PlayerMenuState();
}

class _PlayerMenuState extends State<PlayerMenu> {
  bool _busy = false;
  String? _error;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (_) {
      if (mounted) setState(() => _error = '未能保存设置，请检查存储空间后重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height;
    final compactEpisodes =
        widget.mobile &&
        landscape &&
        widget.section == PlayerMenuSection.episodes;
    final availableWidth =
        size.width - MediaQuery.paddingOf(context).horizontal;
    final panelWidth = compactEpisodes
        ? (availableWidth * .34).clamp(240.0, 320.0)
        : landscape
        ? math.min(440.0, size.width * .6)
        : 600.0;
    final colors = Theme.of(context).colorScheme;
    final title = switch (widget.section) {
      PlayerMenuSection.episodes => '选集 · 共 ${widget.episodes.length} 集',
      PlayerMenuSection.speed => '播放倍速',
      PlayerMenuSection.quality => '清晰度',
      PlayerMenuSection.settings => '播放设置',
      PlayerMenuSection.danmaku => '弹幕设置',
    };
    return Dialog(
      key: const ValueKey('player-menu'),
      alignment: landscape ? Alignment.centerRight : Alignment.bottomCenter,
      insetPadding: compactEpisodes
          ? EdgeInsets.fromLTRB(
              6 + MediaQuery.paddingOf(context).left,
              6,
              6 + MediaQuery.paddingOf(context).right,
              6,
            )
          : const EdgeInsets.all(12),
      constraints: compactEpisodes ? const BoxConstraints(minWidth: 0) : null,
      backgroundColor: colors.surface,
      child: SizedBox(
        key: const ValueKey('player-menu-panel'),
        width: panelWidth,
        height: landscape ? size.height : size.height * .72,
        child: Column(
          children: [
            if (compactEpisodes)
              SizedBox(
                height: 32,
                child: Padding(
                  padding: const EdgeInsets.only(left: 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (widget.onAllSeasons != null)
                        Tooltip(
                          message: '查看全季',
                          child: TextButton.icon(
                            key: const ValueKey('menu-all-seasons'),
                            style: TextButton.styleFrom(
                              foregroundColor: colors.onSurfaceVariant,
                              minimumSize: const Size(0, 32),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              textStyle: const TextStyle(fontSize: 12),
                              iconSize: 17,
                            ),
                            onPressed: widget.onAllSeasons,
                            icon: const Icon(Icons.video_library_outlined),
                            label: const Text('查看全季', maxLines: 1),
                          ),
                        ),
                      IconButton(
                        tooltip: '关闭菜单',
                        constraints: const BoxConstraints.tightFor(
                          width: 32,
                          height: 32,
                        ),
                        padding: EdgeInsets.zero,
                        iconSize: 18,
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 4, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭菜单',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
            if (_busy) const LinearProgressIndicator(minHeight: 2),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 8,
                ),
                child: Text(
                  _error!,
                  style: const TextStyle(color: Color(0xFFFFB4A8)),
                ),
              ),
            if (!compactEpisodes &&
                widget.section == PlayerMenuSection.episodes &&
                widget.onAllSeasons != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18),
                child: OutlinedButton.icon(
                  key: const ValueKey('menu-all-seasons'),
                  onPressed: widget.onAllSeasons,
                  icon: const Icon(Icons.video_library_outlined),
                  label: const Text('查看全季'),
                ),
              ),
            Expanded(
              child: widget.section == PlayerMenuSection.episodes
                  ? PlayerEpisodeGrid(
                      episodes: widget.episodes,
                      currentIndex: widget.currentIndex,
                      keyPrefix: 'menu-episode',
                      dense: compactEpisodes,
                      onSelected: widget.onEpisode,
                    )
                  : SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(18, 4, 18, 20),
                      child: _settings(),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _settings() {
    final preferences = widget.preferences;
    final all = widget.section == PlayerMenuSection.settings;
    final colors = Theme.of(context).colorScheme;
    final helperStyle = TextStyle(
      fontSize: 13,
      color: colors.onSurfaceVariant,
      height: 1.5,
    );
    final qualities = {
      ...playbackQualities,
      ...widget.qualities.where((quality) => quality > 0),
    }.toList()..sort();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (all || widget.section == PlayerMenuSection.speed) ...[
          const Text('倍速'),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final speed in playbackSpeeds)
                ChoiceChip(
                  key: ValueKey('menu-speed-$speed'),
                  label: Text('${speed}x'),
                  selected: speed == preferences.speed,
                  onSelected: _busy
                      ? null
                      : (_) => _run(
                          () => widget.onPreferences(
                            preferences.copyWith(speed: speed),
                          ),
                        ),
                ),
            ],
          ),
          const SizedBox(height: 20),
        ],
        if (all || widget.section == PlayerMenuSection.quality) ...[
          const Text('清晰度'),
          const SizedBox(height: 8),
          Text(
            widget.local
                ? '本集正在播放本地原画，画质偏好用于后续在线播放。'
                : widget.actualQuality > 0
                ? '当前播放 ${widget.actualQuality}P'
                : '使用源站可用画质',
            style: helperStyle,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final quality in qualities)
                ChoiceChip(
                  key: ValueKey('menu-quality-$quality'),
                  label: Text(quality == 0 ? '自动（优先高清）' : '${quality}P'),
                  selected: quality == preferences.quality,
                  onSelected: _busy
                      ? null
                      : (_) => _run(
                          () => widget.onPreferences(
                            preferences.copyWith(quality: quality),
                          ),
                        ),
                ),
            ],
          ),
          if (preferences.quality > 0 &&
              !widget.qualities.contains(preferences.quality))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '已保存 ${preferences.quality}P 偏好，将重新获取片源；实际画质取决于本集提供的清晰度。',
                style: helperStyle,
              ),
            ),
          const SizedBox(height: 20),
        ],
        if ((all || widget.section == PlayerMenuSection.quality) &&
            widget.enhancement != null)
          VideoEnhancementSettings(
            controller: widget.enhancement!,
            busy: _busy,
            onChanged: (enhancement) => _run(
              () => widget.onPreferences(
                preferences.copyWith(enhancement: enhancement),
              ),
            ),
            onCompare: widget.onCompareEnhancement ?? () {},
          ),
        if ((all || widget.section == PlayerMenuSection.danmaku) &&
            widget.showDanmaku) ...[
          SwitchListTile.adaptive(
            key: const ValueKey('player-danmaku-enabled'),
            contentPadding: EdgeInsets.zero,
            title: const Text('弹幕'),
            subtitle: Text(widget.danmakuStatus),
            value: preferences.danmaku,
            onChanged: _busy
                ? null
                : (value) => _run(
                    () => widget.onPreferences(
                      preferences.copyWith(danmaku: value),
                    ),
                  ),
          ),
          const Text('弹幕字号'),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final size in DanmakuFontSize.values)
                ChoiceChip(
                  key: ValueKey('menu-danmaku-font-${size.name}'),
                  label: Text(
                    size == DanmakuFontSize.small
                        ? '${size.label}（默认）'
                        : size.label,
                  ),
                  selected: size == preferences.danmakuFontSize,
                  onSelected: _busy
                      ? null
                      : (_) => _run(
                          () => widget.onPreferences(
                            preferences.copyWith(danmakuFontSize: size),
                          ),
                        ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (widget.section == PlayerMenuSection.danmaku ||
              widget.mobile ||
              (!AppLayout.isTelevision(context) &&
                  defaultTargetPlatform == TargetPlatform.windows)) ...[
            const Text('弹幕速度（独立于视频倍速）'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final speed in danmakuSpeeds)
                  ChoiceChip(
                    key: ValueKey('menu-danmaku-speed-$speed'),
                    label: Text(
                      '${speed}x${speed == (widget.mobile ? 1.15 : 1) ? '（默认）' : ''}',
                    ),
                    selected:
                        speed ==
                        preferences.effectiveDanmakuSpeed(
                          mobile: widget.mobile,
                        ),
                    onSelected: _busy
                        ? null
                        : (_) => _run(
                            () => widget.onPreferences(
                              preferences.copyWith(danmakuSpeed: speed),
                            ),
                          ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
          ],
          const Text('弹幕不透明度（越低越透明）'),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final opacity in danmakuOpacities)
                ChoiceChip(
                  key: ValueKey('menu-danmaku-opacity-$opacity'),
                  label: Text('${(opacity * 100).round()}%'),
                  selected:
                      opacity ==
                      preferences.effectiveDanmakuOpacity(
                        mobile: widget.mobile,
                      ),
                  onSelected: _busy
                      ? null
                      : (_) => _run(
                          () => widget.onPreferences(
                            preferences.copyWith(danmakuOpacity: opacity),
                          ),
                        ),
                ),
            ],
          ),
          if (widget.onRetryDanmaku != null)
            TextButton.icon(
              key: const ValueKey('player-danmaku-retry'),
              onPressed: _busy ? null : widget.onRetryDanmaku,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('重试弹幕'),
            ),
          const SizedBox(height: 8),
        ],
        if (all && widget.mobile && widget.mobileReminders) ...[
          WatchReminderSettings(
            preferences: preferences.reminders,
            busy: _busy,
            onChanged: (value) => _run(
              () =>
                  widget.onPreferences(preferences.copyWith(reminders: value)),
            ),
          ),
        ],
        if (all && widget.showDanmaku) ...[
          const Text('播放线路'),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final route in HongguoPlaybackRoute.values)
                ChoiceChip(
                  key: ValueKey('menu-hongguo-route-${route.name}'),
                  label: Text(
                    route == HongguoPlaybackRoute.auto
                        ? '${route.label}（默认）'
                        : route.label,
                  ),
                  selected: route == preferences.hongguoRoute,
                  onSelected: _busy
                      ? null
                      : (_) => _run(
                          () => widget.onPreferences(
                            preferences.copyWith(hongguoRoute: route),
                          ),
                        ),
                ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        if (all) ...[
          SwitchListTile.adaptive(
            key: const ValueKey('player-preload-enabled'),
            contentPadding: EdgeInsets.zero,
            title: const Text('下一集预加载'),
            subtitle: Text(widget.local ? '本地播放不预取网络视频' : widget.preloadStatus),
            value: preferences.preload,
            onChanged: _busy
                ? null
                : (value) => _run(
                    () => widget.onPreferences(
                      preferences.copyWith(preload: value),
                    ),
                  ),
          ),
          const SizedBox(height: 8),
          SwitchListTile.adaptive(
            key: const ValueKey('player-auto-advance'),
            contentPadding: EdgeInsets.zero,
            title: const Text('自动连播'),
            subtitle: const Text('关闭后，播放结束停在当前集'),
            value: preferences.autoAdvance,
            onChanged: _busy
                ? null
                : (value) => _run(
                    () => widget.onPreferences(
                      preferences.copyWith(autoAdvance: value),
                    ),
                  ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const ValueKey('player-favorite'),
            onPressed: _busy ? null : () => _run(widget.onFavorite),
            icon: Icon(
              widget.favorite
                  ? Icons.bookmark_rounded
                  : Icons.bookmark_border_rounded,
            ),
            label: Text(widget.favorite ? '取消追剧' : '加入追剧'),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const ValueKey('player-diary-btn'),
            onPressed: () => DiaryService.showDiaryDialog(context),
            icon: const Icon(Icons.receipt_long_rounded),
            label: const Text('查看播放调试日记'),
          ),
          const SizedBox(height: 20),
          Text(
            widget.mobile
                ? '上下滑切集；长按画面临时 3 倍速，松开恢复。竖屏轻点暂停，横屏轻点显示控制；双击播放或暂停。'
                : '空格：播放 / 暂停\n左右键：后退 / 快进 5 秒\n长按右键或画面：临时 3 倍速\n上下键：音量 ±5%，M：静音\nF、F11、Ctrl+F：全屏\nEsc：先关闭菜单，再退出全屏',
            style: helperStyle.copyWith(height: 1.6),
          ),
        ],
      ],
    );
  }
}

class PlayerEpisodeGrid extends StatelessWidget {
  const PlayerEpisodeGrid({
    super.key,
    required this.episodes,
    required this.currentIndex,
    required this.onSelected,
    this.keyPrefix = 'play-episode',
    this.compact = false,
    this.dense = false,
    this.title = '选集',
    this.preserveScrollOnResize = false,
  });
  final List<Episode> episodes;
  final int currentIndex;
  final ValueChanged<int> onSelected;
  final String keyPrefix;
  final bool compact;
  final bool dense;
  final String title;
  final bool preserveScrollOnResize;
  @override
  Widget build(BuildContext context) => EpisodeBrowser(
    episodes: episodes,
    currentNumber: episodes.isEmpty
        ? null
        : episodes[currentIndex.clamp(0, episodes.length - 1)].number,
    onSelected: onSelected,
    keyPrefix: keyPrefix,
    compact: compact,
    compactHeader: dense,
    title: title,
    preserveScrollOnResize: preserveScrollOnResize,
    denseDesktop:
        dense ||
        (defaultTargetPlatform == TargetPlatform.windows &&
            !AppLayout.isTelevision(context)),
  );
}

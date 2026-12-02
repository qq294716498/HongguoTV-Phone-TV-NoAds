import 'danmaku_models.dart';
import 'tv_decoder_settings.dart';
import 'video_enhancement_preferences.dart';
import 'watch_reminder_models.dart';

const playbackQualities = [0, 1080, 720, 480, 360];

const playbackSpeeds = [.5, .75, 1.0, 1.25, 1.5, 2.0, 3.0];

const danmakuOpacities = [.2, .35, .5, .55, .65, .8, .95, 1.0];

const danmakuSpeeds = [.5, .75, 1.0, 1.15, 1.25, 1.5, 2.0];

enum HongguoPlaybackRoute {
  auto('自动'),
  b('线路 B'),
  hl('线路 HL'),
  lf('线路 LF');

  const HongguoPlaybackRoute(this.label);

  final String label;

  static HongguoPlaybackRoute parse(Object? value) => values.firstWhere(
    (route) => route.name == value,
    orElse: () => HongguoPlaybackRoute.auto,
  );
}

class PlaybackPreferences {
  const PlaybackPreferences({
    this.portraitVideoOffset = -.08,
    this.speed = 1,
    this.quality = 0,
    this.autoAdvance = true,
    this.danmaku = true,
    this.danmakuSpeed,
    this.danmakuOpacity,
    this.danmakuFontSize = DanmakuFontSize.small,
    this.danmakuDensity = DanmakuDensity.normal,
    this.hongguoRoute = HongguoPlaybackRoute.auto,
    this.reminders = const WatchReminderPreferences(),
    this.preload = true,
    this.tvTextureOutput = false,
    this.tvDecoderMode = TvDecoderMode.automatic,
    this.windowsVideoCompatibility = false,
    this.enhancement = const VideoEnhancementPreferences(),
  });

  final double portraitVideoOffset;
  final double speed;
  final int quality;
  final bool autoAdvance;
  final bool danmaku;
  final double? danmakuSpeed;
  final double? danmakuOpacity;
  final DanmakuFontSize danmakuFontSize;
  final DanmakuDensity danmakuDensity;
  final HongguoPlaybackRoute hongguoRoute;
  final WatchReminderPreferences reminders;

  final bool preload;
  final bool tvTextureOutput;
  final TvDecoderMode tvDecoderMode;
  final bool windowsVideoCompatibility;
  final VideoEnhancementPreferences enhancement;

  double effectiveDanmakuSpeed({required bool mobile}) =>
      danmakuSpeed ?? (mobile ? 1.15 : 1.0);

  double effectiveDanmakuOpacity({
    required bool mobile,
    bool television = false,
  }) =>
      danmakuOpacity ??
      (mobile
          ? .95
          : television
          ? .55
          : .62);

  PlaybackPreferences copyWith({
    double? portraitVideoOffset,
    double? speed,
    int? quality,
    bool? autoAdvance,
    bool? danmaku,
    double? danmakuSpeed,
    double? danmakuOpacity,
    DanmakuFontSize? danmakuFontSize,
    DanmakuDensity? danmakuDensity,
    HongguoPlaybackRoute? hongguoRoute,
    WatchReminderPreferences? reminders,
    bool? preload,
    bool? tvTextureOutput,
    TvDecoderMode? tvDecoderMode,
    bool? windowsVideoCompatibility,
    VideoEnhancementPreferences? enhancement,
  }) => PlaybackPreferences(
    portraitVideoOffset: portraitVideoOffset ?? this.portraitVideoOffset,
    speed: speed ?? this.speed,
    quality: quality ?? this.quality,
    autoAdvance: autoAdvance ?? this.autoAdvance,
    danmaku: danmaku ?? this.danmaku,
    danmakuSpeed: danmakuSpeed ?? this.danmakuSpeed,
    danmakuOpacity: danmakuOpacity ?? this.danmakuOpacity,
    danmakuFontSize: danmakuFontSize ?? this.danmakuFontSize,
    danmakuDensity: danmakuDensity ?? this.danmakuDensity,
    hongguoRoute: hongguoRoute ?? this.hongguoRoute,
    reminders: reminders ?? this.reminders,
    preload: preload ?? this.preload,
    tvTextureOutput: tvTextureOutput ?? this.tvTextureOutput,
    tvDecoderMode: tvDecoderMode ?? this.tvDecoderMode,
    windowsVideoCompatibility:
        windowsVideoCompatibility ?? this.windowsVideoCompatibility,
    enhancement: enhancement ?? this.enhancement,
  );

  Map<String, dynamic> toJson() => {
    'portraitVideoOffset': portraitVideoOffset,
    'speed': speed,
    'quality': quality,
    'autoAdvance': autoAdvance,
    'danmaku': danmaku,
    if (danmakuSpeed != null) 'danmakuSpeed': danmakuSpeed,
    if (danmakuOpacity != null) 'danmakuOpacity': danmakuOpacity,
    'danmakuFontSize': danmakuFontSize.name,
    'danmakuDensity': danmakuDensity.name,
    'hongguoRoute': hongguoRoute.name,
    'reminders': reminders.toJson(),
    'preload': preload,
    'tvTextureOutput': tvTextureOutput,
    'tvDecoderMode': tvDecoderMode.name,
    'windowsVideoCompatibility': windowsVideoCompatibility,
    'enhancement': enhancement.toJson(),
  };

  factory PlaybackPreferences.fromJson(Map<String, dynamic> value) {
    final speed = (value['speed'] as num? ?? 1).toDouble();
    final quality = value['quality'] as int? ?? 0;
    final autoAdvance = value['autoAdvance'] as bool? ?? true;
    final danmaku = value['danmaku'] as bool? ?? true;
    final preload = value['preload'] as bool? ?? true;
    if (!playbackSpeeds.contains(speed) || quality < 0 || quality > 4320) {
      throw const FormatException('播放偏好无效');
    }
    final offset = value['portraitVideoOffset'];
    return PlaybackPreferences(
      portraitVideoOffset: offset is num && offset.isFinite
          ? offset.toDouble().clamp(-.5, .5)
          : -.08,
      speed: speed,
      quality: quality,
      autoAdvance: autoAdvance,
      danmaku: danmaku,
      danmakuSpeed: danmakuSpeeds.contains(value['danmakuSpeed'])
          ? (value['danmakuSpeed'] as num).toDouble()
          : null,
      danmakuOpacity: danmakuOpacities.contains(value['danmakuOpacity'])
          ? (value['danmakuOpacity'] as num).toDouble()
          : null,
      danmakuFontSize: DanmakuFontSize.parse(value['danmakuFontSize']),
      danmakuDensity: DanmakuDensity.parse(value['danmakuDensity']),
      hongguoRoute: HongguoPlaybackRoute.parse(value['hongguoRoute']),
      reminders: WatchReminderPreferences.fromJson(value['reminders']),
      preload: preload,
      tvTextureOutput: value['tvTextureOutput'] as bool? ?? false,
      tvDecoderMode: TvDecoderMode.parse(value['tvDecoderMode']),
      windowsVideoCompatibility: value['windowsVideoCompatibility'] == true,
      enhancement: VideoEnhancementPreferences.fromJson(value['enhancement']),
    );
  }
}

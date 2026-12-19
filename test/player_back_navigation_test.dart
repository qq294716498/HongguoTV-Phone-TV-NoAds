import 'dart:async';

import 'package:duanju_app/app_theme.dart';
import 'package:duanju_app/local_store.dart';
import 'package:duanju_app/player_controls.dart';
import 'package:duanju_app/player_screen.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fixtures.dart';
import 'player_fixtures.dart';

void main() {
  setUp(mockPlayerDevice);

  Future<void> settle(WidgetTester tester) async {
    for (var index = 0; index < 24; index++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> gesture(WidgetTester tester, {bool cancel = false}) async {
    for (final call in [
      const MethodCall('startBackGesture', {
        'touchOffset': [0.0, 250.0],
        'progress': 0.0,
        'swipeEdge': 0,
      }),
      const MethodCall('updateBackGestureProgress', {
        'touchOffset': [50.0, 250.0],
        'progress': 0.5,
        'swipeEdge': 0,
      }),
      MethodCall(cancel ? 'cancelBackGesture' : 'commitBackGesture'),
    ]) {
      final reply = Completer<void>();
      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/backgesture',
        const StandardMethodCodec().encodeMethodCall(call),
        (_) => reply.complete(),
      );
      await tester.pump();
      await reply.future;
    }
    await settle(tester);
  }

  for (final fullscreen in [false, true]) {
    for (final predictive in [false, true]) {
      testWidgets(
        'phone back preserves stack fullscreen=$fullscreen predictive=$predictive',
        (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          tester.view.physicalSize = fullscreen
              ? const Size(960, 540)
              : const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          SharedPreferences.setMockInitialValues({});
          final store = LocalStore(await SharedPreferences.getInstance());
          final repository = RouteRepository();
          final platform = ScriptedPlayer();
          final detail = await repository.detail(FixtureRepository.free);
          final systemUiModes = <Object?>[];
          final messenger = tester.binding.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(SystemChannels.platform, (
            call,
          ) async {
            if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
              systemUiModes.add(call.arguments);
            }
            return null;
          });
          try {
            await tester.pumpWidget(
              MaterialApp(
                theme: AppTheme.dark,
                home: Builder(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => PlayerScreen(
                            detail: detail,
                            initialIndex: 0,
                            repository: repository,
                            store: store,
                            playerFactory: () =>
                                Player(platformPlayer: platform),
                            videoBuilder: (controls) => controls,
                          ),
                        ),
                      ),
                      child: const Text('打开合成视频'),
                    ),
                  ),
                ),
              ),
            );
            await tester.tap(find.text('打开合成视频'));
            await settle(tester);
            platform.videoSize(1920, 1080);
            await settle(tester);
            expect(
              tester
                  .widget<PlayerControls>(find.byType(PlayerControls))
                  .fullscreen,
              fullscreen,
            );
            expect(systemUiModes.last, 'SystemUiMode.edgeToEdge');
            if (fullscreen) {
              await tester.pump(const Duration(seconds: 5));
              await settle(tester);
              expect(systemUiModes.last, 'SystemUiMode.immersiveSticky');
              await tester.tap(find.byType(PlayerControls));
              await settle(tester);
              expect(systemUiModes.last, 'SystemUiMode.edgeToEdge');
            }
            if (predictive) {
              await gesture(tester, cancel: true);
              expect(find.byType(PlayerScreen), findsOneWidget);
              expect(platform.state.playing, isTrue);
              expect(
                tester
                    .widget<PlayerControls>(find.byType(PlayerControls))
                    .fullscreen,
                fullscreen,
              );
            }
            Future<void> back() async {
              if (predictive) {
                await gesture(tester);
              } else {
                await tester.binding.handlePopRoute();
                await settle(tester);
              }
            }

            if (fullscreen) {
              await back();
              expect(find.byType(PlayerScreen), findsOneWidget);
              expect(
                tester
                    .widget<PlayerControls>(find.byType(PlayerControls))
                    .fullscreen,
                isFalse,
              );
              expect(platform.disposed, isFalse);
              expect(platform.state.playing, isTrue);
            }
            await back();
            expect(find.byType(PlayerScreen), findsNothing);
            expect(find.text('打开合成视频'), findsOneWidget);
            expect(platform.disposed, isTrue);
            expect(repository.active, isEmpty);
            expect(tester.takeException(), isNull);
          } finally {
            await tester.pumpWidget(const SizedBox.shrink());
            await settle(tester);
            messenger.setMockMethodCallHandler(SystemChannels.platform, null);
            store.dispose();
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
            debugDefaultTargetPlatformOverride = null;
          }
        },
      );
    }
  }

  testWidgets(
    'fullscreen video pane stays full size while system bar insets toggle on tap',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const fullSize = Size(960, 540);
      const cutoutInsets = FakeViewPadding(
        left: 44,
        top: 28,
        right: 24,
        bottom: 20,
      );
      tester.view.physicalSize = fullSize;
      tester.view.devicePixelRatio = 1;
      tester.view.viewPadding = cutoutInsets;
      tester.view.padding = cutoutInsets;
      SharedPreferences.setMockInitialValues({});
      final store = LocalStore(await SharedPreferences.getInstance());
      final repository = RouteRepository();
      final platform = ScriptedPlayer();
      final detail = await repository.detail(FixtureRepository.free);
      final videoKey = GlobalKey();
      final systemUiModes = <Object?>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
          systemUiModes.add(call.arguments);
        }
        return null;
      });
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark,
            home: PlayerScreen(
              detail: detail,
              initialIndex: 0,
              repository: repository,
              store: store,
              playerFactory: () => Player(platformPlayer: platform),
              videoBuilder: (controls) => Stack(
                fit: StackFit.expand,
                children: [
                  SizedBox.expand(key: videoKey),
                  controls,
                ],
              ),
            ),
          ),
        );
        await settle(tester);
        platform.videoSize(1920, 1080);
        await settle(tester);
        final initialVideo = tester.getRect(find.byKey(videoKey));
        expect(initialVideo, Offset.zero & fullSize);
        expect(systemUiModes.last, 'SystemUiMode.edgeToEdge');
        final visibleHeader = tester.getRect(
          find.byKey(const ValueKey('player-header-title')),
        );
        expect(visibleHeader.left, greaterThanOrEqualTo(cutoutInsets.left));
        expect(visibleHeader.top, greaterThanOrEqualTo(cutoutInsets.top));

        await tester.pump(const Duration(seconds: 5));
        await settle(tester);
        expect(systemUiModes.last, 'SystemUiMode.immersiveSticky');
        tester.view.padding = FakeViewPadding.zero;
        await settle(tester);
        expect(tester.getRect(find.byKey(videoKey)), Offset.zero & fullSize);

        await tester.tap(find.byType(PlayerControls));
        await settle(tester);
        expect(systemUiModes.last, 'SystemUiMode.edgeToEdge');
        tester.view.padding = cutoutInsets;
        await settle(tester);
        expect(tester.getRect(find.byKey(videoKey)), Offset.zero & fullSize);
        final backButton = tester.getRect(find.byTooltip('退出全屏').first);
        expect(backButton.left, greaterThanOrEqualTo(cutoutInsets.left));
        expect(backButton.top, greaterThanOrEqualTo(cutoutInsets.top));
        final progress = tester.getRect(
          find.byKey(const ValueKey('player-progress')),
        );
        expect(
          progress.bottom,
          lessThanOrEqualTo(fullSize.height - cutoutInsets.bottom),
        );
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await settle(tester);
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
        store.dispose();
        tester.view.resetPadding();
        tester.view.resetViewPadding();
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}

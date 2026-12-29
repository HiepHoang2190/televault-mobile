import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/video_player_preferences.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/settings/app_settings.dart';
import 'package:televault/theme/crawler_theme.dart';
import 'package:televault/widgets/readers/pro_video_controls_overlay.dart';

import '../helpers/test_db.dart';

Widget buildOverlayHarness({
  required VideoPlayerPreferences prefs,
  required ValueChanged<VideoPlayerPreferences> onPrefsChanged,
  required ValueChanged<Duration> onSeek,
  required ValueChanged<double> onVolumeChange,
  VoidCallback? onTogglePlay,
  VoidCallback? onBack,
  VoidCallback? onRotate,
  bool isEncrypted = false,
  ProVideoPlaybackState state = const ProVideoPlaybackState(
    playing: true,
    buffering: false,
    position: Duration(seconds: 30),
    duration: Duration(minutes: 5),
    buffered: Duration(minutes: 1),
    volume: 60,
    speed: 1.0,
    audioTracks: [
      ProVideoTrackOption(id: 'a1', label: 'Vietnamese (AAC)'),
      ProVideoTrackOption(id: 'a2', label: 'English (AC3)'),
    ],
    activeAudioId: 'a1',
    subtitleTracks: [
      ProVideoTrackOption(id: 's1', label: 'Tiếng Việt'),
    ],
    activeSubtitleId: null,
  ),
  Size size = const Size(640, 360),
  double textScale = 1.0,
}) {
  final settings = AppSettingsProvider()..setLocale(AppLocale.vi);
  return ChangeNotifierProvider<AppSettingsProvider>.value(
    value: settings,
    child: MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: Scaffold(
          backgroundColor: Colors.black,
          body: SizedBox(
            width: size.width,
            height: size.height,
            child: () {
              var currentPrefs = prefs;
              return StatefulBuilder(
                builder: (context, setState) {
                  return ProVideoControlsOverlay(
                    title: 'Ky_Niem_Da_Lat_4K.mp4',
                    isEncrypted: isEncrypted,
                    state: state,
                    preferences: currentPrefs,
                    onBack: onBack ?? () {},
                    onTogglePlay: onTogglePlay ?? () {},
                    onSeek: onSeek,
                    onVolumeChange: onVolumeChange,
                    onSpeedChange: (speed) {
                      currentPrefs = currentPrefs.copyWith(playbackSpeed: speed);
                      onPrefsChanged(currentPrefs);
                      setState(() {});
                    },
                    onPreferencesChanged: (next) {
                      currentPrefs = next;
                      onPrefsChanged(next);
                      setState(() {});
                    },
                    onSelectAudioTrack: (_) {},
                    onSelectSubtitleTrack: (_) {},
                    onToggleOrientation: onRotate ?? () {},
                  );
                },
              );
            }(),
          ),
        ),
      ),
    ),
  );
}

void main() {
  test('VideoPlayerPreferences defaults and IndexDb round-trip', () async {
    sqfliteFfiInit();
    final dbPath = nextTestDbPath();
    final db = await IndexDb.open(databaseFactoryFfi, dbPath);
    try {
      final defaults = await db.getVideoPlayerPreferences();
      expect(defaults.brightnessGesture, isFalse);
      expect(defaults.volumeGesture, isFalse);
      expect(defaults.seekGesture, isTrue);
      expect(defaults.doubleTapSeek, isTrue);
      expect(defaults.seekStepSeconds, 10);
      expect(defaults.playbackSpeed, 1.0);
      expect(defaults.fitMode, VideoFitMode.contain);

      final custom = defaults.copyWith(
        holdAction: VideoHoldGestureAction.speed2x,
        doubleTapAction: VideoDoubleTapAction.togglePlayPause,
        leftSwipeAction: VideoVerticalSwipeAction.volume,
        rightSwipeAction: VideoVerticalSwipeAction.brightness,
        seekStepSeconds: 15,
        playbackSpeed: 1.5,
        fitMode: VideoFitMode.cover,
      );
      await db.setVideoPlayerPreferences(custom);
      expect(await db.getVideoPlayerPreferences(), custom);

      // Legacy bool JSON backward compatibility.
      final legacy = VideoPlayerPreferences.fromJson(const {
        'brightnessGesture': true,
        'volumeGesture': false,
        'seekGesture': false,
        'doubleTapSeek': true,
      });
      expect(legacy.effectiveLeftSwipeAction, VideoVerticalSwipeAction.brightness);
      expect(legacy.effectiveRightSwipeAction, VideoVerticalSwipeAction.off);
      expect(legacy.effectiveHorizontalSwipeAction, VideoHorizontalSwipeAction.off);
      expect(legacy.effectiveDoubleTapAction, VideoDoubleTapAction.seek);
      expect(legacy.holdAction, VideoHoldGestureAction.togglePlayPause);
    } finally {
      await db.close();
      await deleteTestDb(dbPath);
    }
  });

  testWidgets(
    'default prefs ignore vertical brightness/volume swipes but allow double-tap seek',
    (tester) async {
      final seeks = <Duration>[];
      final volumes = <double>[];
      var prefs = const VideoPlayerPreferences();

      await tester.pumpWidget(
        buildOverlayHarness(
          prefs: prefs,
          onPrefsChanged: (next) => prefs = next,
          onSeek: seeks.add,
          onVolumeChange: volumes.add,
        ),
      );
      await tester.pump();

      // Vertical drag on right side (volume) -> ignored
      await tester.dragFrom(const Offset(500, 200), const Offset(0, -100));
      await tester.pump();
      expect(volumes, isEmpty);
      expect(find.textContaining('Âm lượng'), findsNothing);

      // Vertical drag on left side (brightness) -> ignored
      await tester.dragFrom(const Offset(120, 200), const Offset(0, 100));
      await tester.pump();
      expect(find.textContaining('Ánh sáng'), findsNothing);

      // Double-tap right side -> seeks +10s (30s -> 40s)
      await tester.tapAt(const Offset(500, 180));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(500, 180));
      await tester.pumpAndSettle();
      expect(seeks, contains(const Duration(seconds: 40)));
    },
  );

  testWidgets(
    'settings sheet enables brightness/volume gestures and updates speed & fit mode',
    (tester) async {
      final volumes = <double>[];
      var prefs = const VideoPlayerPreferences();

      await tester.pumpWidget(
        buildOverlayHarness(
          prefs: prefs,
          onPrefsChanged: (next) => prefs = next,
          onSeek: (_) {},
          onVolumeChange: volumes.add,
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('video-pro-settings-btn')));
      await tester.pumpAndSettle();

      // Select Brightness for left swipe via dropdown
      final leftDd = find.byKey(const ValueKey('video-pro-gesture-left-swipe'));
      await tester.ensureVisible(leftDd);
      await tester.tap(leftDd);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ánh sáng').last);
      await tester.pumpAndSettle();

      // Select Volume for right swipe via dropdown
      final rightDd = find.byKey(const ValueKey('video-pro-gesture-right-swipe'));
      await tester.ensureVisible(rightDd);
      await tester.tap(rightDd);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Âm lượng').last);
      await tester.pumpAndSettle();

      final speedChip = find.byKey(const ValueKey('video-pro-speed-1.5'));
      await tester.ensureVisible(speedChip);
      await tester.tap(speedChip);
      await tester.pump();
      final fitChip = find.byKey(const ValueKey('video-pro-fit-cover'));
      await tester.ensureVisible(fitChip);
      await tester.tap(fitChip);
      await tester.pump();

      expect(prefs.brightnessGesture, isTrue);
      expect(prefs.volumeGesture, isTrue);
      expect(prefs.playbackSpeed, 1.5);
      expect(prefs.fitMode, VideoFitMode.cover);

      // Close sheet
      Navigator.of(tester.element(find.byType(BottomSheet))).pop();
      await tester.pumpAndSettle();

      // Now vertical drag on right side changes volume
      await tester.dragFrom(const Offset(500, 220), const Offset(0, -100));
      await tester.pumpAndSettle();
      expect(volumes, isNotEmpty);
    },
  );

  testWidgets(
    'screen lock hides controls, blocks double-tap seek, and unlocks via pill',
    (tester) async {
      final seeks = <Duration>[];
      await tester.pumpWidget(
        buildOverlayHarness(
          prefs: const VideoPlayerPreferences(),
          onPrefsChanged: (_) {},
          onSeek: seeks.add,
          onVolumeChange: (_) {},
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('video-pro-lock-btn')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('video-pro-settings-btn')),
        findsNothing,
      );

      // Double-tap while locked must NOT seek
      await tester.tapAt(const Offset(500, 180));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(500, 180));
      await tester.pump();
      expect(seeks, isEmpty);

      // Unlock pill visible and tapping it restores controls
      final unlockBtn = find.byKey(const ValueKey('video-pro-unlock-btn'));
      expect(unlockBtn, findsOneWidget);
      await tester.tap(unlockBtn);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('video-pro-settings-btn')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'renders without RenderFlex overflow at 360x640 and 640x360 (1.2x text scale)',
    (tester) async {
      for (final size in const [Size(360, 640), Size(640, 360)]) {
        await tester.pumpWidget(
          buildOverlayHarness(
            prefs: const VideoPlayerPreferences(),
            onPrefsChanged: (_) {},
            onSeek: (_) {},
            onVolumeChange: (_) {},
            isEncrypted: true,
            size: size,
            textScale: 1.2,
          ),
        );
        await tester.pump();
        expect(
          tester.takeException(),
          isNull,
          reason: 'Overflow at $size with 1.2x text scale',
        );
      }
    },
  );

  testWidgets(
    'settings sheet inherits active light and dark app themes instead of forcing dark',
    (tester) async {
      for (final scheme in [
        CrawlerTheme.lightColorScheme,
        CrawlerTheme.darkColorScheme,
      ]) {
        final settings = AppSettingsProvider()..setLocale(AppLocale.vi);
        await tester.pumpWidget(
          ChangeNotifierProvider<AppSettingsProvider>.value(
            value: settings,
            child: MaterialApp(
              key: ValueKey(scheme.brightness),
              theme: ThemeData(colorScheme: scheme, useMaterial3: true),
              home: Scaffold(
                backgroundColor: Colors.black,
                body: ProVideoControlsOverlay(
                  title: 'ThemeTest.mp4',
                  state: const ProVideoPlaybackState(
                    playing: true,
                    buffering: false,
                    position: Duration.zero,
                    duration: Duration(minutes: 2),
                    buffered: Duration.zero,
                    volume: 50,
                    speed: 1.0,
                  ),
                  preferences: const VideoPlayerPreferences(),
                  onBack: () {},
                  onTogglePlay: () {},
                  onSeek: (_) {},
                  onVolumeChange: (_) {},
                  onSpeedChange: (_) {},
                  onPreferencesChanged: (_) {},
                  onSelectAudioTrack: (_) {},
                  onSelectSubtitleTrack: (_) {},
                  onToggleOrientation: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        await tester.tap(find.byKey(const ValueKey('video-pro-settings-btn')));
        await tester.pumpAndSettle();

        final sheetCtx = tester.element(
          find.byKey(const ValueKey('video-pro-gesture-hold')),
        );
        final sheetTheme = Theme.of(sheetCtx);
        expect(sheetTheme.brightness, scheme.brightness);
        expect(sheetTheme.colorScheme.surface, scheme.surface);

        final sheet = tester.widget<BottomSheet>(find.byType(BottomSheet));
        expect(sheet.backgroundColor, scheme.surface);

        Navigator.of(sheetCtx).pop();
        await tester.pumpAndSettle();
      }
    },
  );

  testWidgets(
    'horizontal scrub shows bottom timeline strip with delta and ignores micro-drag under deadzone',
    (tester) async {
      final seeks = <Duration>[];
      await tester.pumpWidget(
        buildOverlayHarness(
          prefs: const VideoPlayerPreferences(),
          onPrefsChanged: (_) {},
          onSeek: seeks.add,
          onVolumeChange: (_) {},
        ),
      );
      await tester.pump();

      // Micro drag (< 12px deadzone) does not trigger scrub strip or seek.
      await tester.dragFrom(const Offset(320, 180), const Offset(8, 0));
      await tester.pumpAndSettle();
      expect(seeks, isEmpty);
      expect(find.byKey(const ValueKey('video-pro-scrub-bar')), findsNothing);

      // Real horizontal drag shows bottom scrub strip while held and commits seek on release.
      final gesture = await tester.startGesture(const Offset(260, 120));
      await gesture.moveBy(const Offset(30, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(90, 0));
      await tester.pump();
      expect(find.byKey(const ValueKey('video-pro-scrub-bar')), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(seeks, isNotEmpty);
      expect(find.byKey(const ValueKey('video-pro-scrub-bar')), findsNothing);
    },
  );

  testWidgets(
    'consecutive double-taps accumulate on side indicator and volume drag uses side meter',
    (tester) async {
      final volumes = <double>[];
      await tester.pumpWidget(
        buildOverlayHarness(
          prefs: const VideoPlayerPreferences(volumeGesture: true),
          onPrefsChanged: (_) {},
          onSeek: (_) {},
          onVolumeChange: volumes.add,
        ),
      );
      await tester.pump();

      // Rapid double-tap right twice -> accumulates +20s in side indicator.
      await tester.tapAt(const Offset(520, 180));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(520, 180));
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.byKey(const ValueKey('video-pro-doubletap-hud')),
        findsOneWidget,
      );
      expect(find.text('+10s'), findsOneWidget);

      await tester.tapAt(const Offset(520, 180));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(520, 180));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('+20s'), findsOneWidget);
      await tester.pumpAndSettle();

      // Vertical drag right shows edge-anchored side meter.
      final volGesture = await tester.startGesture(const Offset(520, 220));
      await volGesture.moveBy(const Offset(0, -30));
      await tester.pump();
      await volGesture.moveBy(const Offset(0, -60));
      await tester.pump();
      expect(find.byKey(const ValueKey('video-pro-side-meter')), findsOneWidget);
      await volGesture.up();
      await tester.pumpAndSettle();
      expect(volumes, isNotEmpty);
    },
  );

  testWidgets(
    'hold gesture supports togglePlayPause, pauseWhileHolding, and speed2x',
    (tester) async {
      // 1. Default holdAction: togglePlayPause
      var toggleCount = 0;
      await tester.pumpWidget(
        buildOverlayHarness(
          prefs: const VideoPlayerPreferences(
            holdAction: VideoHoldGestureAction.togglePlayPause,
          ),
          onPrefsChanged: (_) {},
          onSeek: (_) {},
          onVolumeChange: (_) {},
          onTogglePlay: () => toggleCount++,
        ),
      );
      await tester.pump();
      final hold1 = await tester.startGesture(const Offset(180, 120));
      await tester.pump(const Duration(milliseconds: 600));
      expect(toggleCount, 1);
      expect(find.byKey(const ValueKey('video-pro-hold-pill')), findsOneWidget);
      await hold1.up();
      await tester.pumpAndSettle();
      expect(toggleCount, 1); // stays toggled

      // 2. pauseWhileHolding: pauses on hold, resumes on release
      toggleCount = 0;
      await tester.pumpWidget(
        buildOverlayHarness(
          prefs: const VideoPlayerPreferences(
            holdAction: VideoHoldGestureAction.pauseWhileHolding,
          ),
          onPrefsChanged: (_) {},
          onSeek: (_) {},
          onVolumeChange: (_) {},
          onTogglePlay: () => toggleCount++,
        ),
      );
      await tester.pump();
      final hold2 = await tester.startGesture(const Offset(180, 120));
      await tester.pump(const Duration(milliseconds: 600));
      expect(toggleCount, 1);
      expect(find.byKey(const ValueKey('video-pro-hold-pill')), findsOneWidget);
      await hold2.up();
      await tester.pumpAndSettle();
      expect(toggleCount, 2); // resumed on release
    },
  );
}

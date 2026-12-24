/// The whole app, plus a window into what happens behind the screen.
///
/// Attach to a debug build with `flutter attach -t tool/trace/trace_main.dart`
/// and press R. It then answers `ext.natlu.*` calls over the debug connection.
/// Settings changed here are forgotten: the saved ones are only read.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io';
import 'dart:ui' show FrameTiming, PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:quran_tarteel/quran_tarteel.dart' as rq;
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/audio/quran_audio_service.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/core/highlighting_controller.dart';
import 'package:the_great_quran/main.dart' as app;
import 'package:the_great_quran/maglis/maglis_controller.dart';
import 'package:the_great_quran/maglis/network/maglis_platform.dart';
import 'package:the_great_quran/mushaf/mushaf_view.dart';
import 'package:the_great_quran/ui/onboarding_screen.dart';
import 'package:the_great_quran/ui/tracking_screen.dart';

final Stopwatch clock = Stopwatch()..start();
final List<({int ms, String text})> lines = [];

void note(String text) {
  lines.add((ms: clock.elapsedMilliseconds, text: text));
  if (lines.length > 20000) lines.removeRange(0, 5000);
}

/// Plays given sound into the app, [speed] times as fast as real, then silence.
class FileMicrophone extends RecordPlatform {
  static Uint8List sound = Uint8List(0);
  static bool opensBadly = false;
  static int speed = 1;
  final _states = StreamController<RecordState>.broadcast();
  StreamController<Uint8List>? _out;
  Timer? _timer;

  @override
  Future<bool> hasPermission(String id, {bool request = true}) async => true;

  @override
  Future<Stream<Uint8List>> startStream(String id, RecordConfig config) async {
    if (opensBadly) throw StateError('in use');
    // ignore: close_sinks
    final out = _out = StreamController<Uint8List>();
    const step = 1280; // 40 ms
    final played = Stopwatch()..start();
    int at = 0;
    bool told = false;
    _timer = Timer.periodic(const Duration(milliseconds: 40), (_) {
      while (at < played.elapsedMilliseconds * speed ~/ 40 * step) {
        final end = at + step;
        out.add(end <= sound.length
            ? Uint8List.sublistView(sound, at, end)
            : Uint8List(step));
        at = end;
        if (!told && at >= sound.length) {
          told = true;
          note('MIC sound over');
        }
      }
    });
    note('MIC open');
    _states.add(RecordState.record);
    return out.stream;
  }

  @override
  Future<String?> stop(String id) async {
    if (_timer != null) note('MIC closed');
    _timer?.cancel();
    _timer = null;
    unawaited(_out?.close());
    _out = null;
    _states.add(RecordState.stop);
    return null;
  }

  @override
  Stream<RecordState> onStateChanged(String id) => _states.stream;
  @override
  Future<bool> isRecording(String id) async => _timer != null;
  @override
  Future<bool> isPaused(String id) async => false;
  @override
  Future<void> create(String id) async {}
  @override
  Future<void> dispose(String id) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

TrackingScreen? get screen {
  TrackingScreen? found;
  void visit(Element e) {
    if (found != null) return;
    if (e.widget case final TrackingScreen s) {
      found = s;
    } else {
      e.visitChildren(visit);
    }
  }

  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  return found;
}

/// Tells when each word got its verdict and where the cursor went.
class Watcher {
  final HighlightingController ctrl;
  final Map<String, String> _known = {};
  (int, int?, int?)? _at;

  Watcher(this.ctrl) {
    ctrl.addListener(_look);
    ctrl.globalRevision.addListener(_look);
    ctrl.activeAyah.addListener(_look);
  }

  void _look() {
    final now = <String, String>{
      for (final w in ctrl.judgedWords())
        '${w.surah}:${w.ayah}:${w.wordInAyah}':
            '${w.verdict.name}${w.tajweedErrors?.isNotEmpty ?? false ? '/${w.tajweedErrors!.length}' : ''}',
    };
    now.forEach((k, v) {
      if (_known[k] != v) note('WORD $k $v');
    });
    final gone = _known.keys.where((k) => !now.containsKey(k)).length;
    if (gone > 0) note('CLEARED $gone');
    _known
      ..clear()
      ..addAll(now);
    final (s, a) = ctrl.recitationCoordinate;
    final lead = ctrl.getLeadWordIndex(
        surah: s, ayah: a ?? 0, totalWords: 999, isRecording: true);
    if (_at != (s, a, lead)) note('AT $s:$a:$lead');
    _at = (s, a, lead);
  }
}

Watcher? watcher;

Map<String, Object?> state() {
  final s = screen, a = AppState.instance, m = MaglisController.instance;
  final audio = QuranAudioService.instance;
  if (s != null && watcher?.ctrl != s.controller) {
    watcher = Watcher(s.controller);
  }
  return {
    'ready': s != null,
    'recording': s?.isRecording,
    'voice': s?.isVoiceSearching,
    'loading': s?.isLoadingEngine,
    'changing': s?.isChangingEngine,
    'fallback': a.isUsingFallback,
    'at': s == null
        ? null
        : '${s.controller.recitationCoordinate.$1}:${s.controller.recitationCoordinate.$2}',
    'words': s?.controller.judgedWords().length,
    'page': a.currentMushafPage.value,
    'mushaf': a.isMushafMode,
    'mode': a.currentMode.name,
    'dialog': !(app.QuranApp.navigatorKey.currentState?.canPop() ?? false)
        ? null
        : 'open',
    'banner': a.bannerNotifier.value?.id,
    'download': a.modelDownloadNotifier.value.loadedBytes,
    'audio': [
      audio.activeSurah,
      audio.activeAyah,
      audio.activeWordIndex,
      if (audio.isPlaying) 'playing',
      if (audio.isBuffering) 'buffering',
      if (audio.isPaused) 'paused',
    ].join(' '),
    'maglis': {
      'in': m.inSession,
      'starting': m.isStarting,
      'code': m.roomCode,
      'me': m.localPeerId,
      'people': m.participantCount,
      'trouble': m.hasTrouble,
      'reciter': m.activeReciterId,
      'local': m.isLocalReciting,
      'remote': m.isRemoteReciting,
      'muted': m.isMicMuted,
      'speaker': MaglisPlatform.isSpeakerOn,
    },
    'mb': ProcessInfo.currentRss >> 20,
    'ms': clock.elapsedMilliseconds,
  };
}

Future<Object?> act(Map<String, String> p) async {
  final s = screen!, a = AppState.instance, m = MaglisController.instance;
  final audio = QuranAudioService.instance;
  int n(String k) => int.parse(p[k]!);
  switch (p['do']) {
    case 'record':
      s.onToggleRecord();
    case 'voice':
      s.onVoiceSearchToggle();
    case 'choose':
      s.onSelectVoiceCandidate!(n('s'), n('a'));
    case 'select':
      s.controller.selectCoordinate(n('s'), n('a'));
      MushafProvider.instance.syncPositionAndPage(n('s'), n('a'));
    case 'clear':
      s.controller.clearSelection(surah: n('s'));
    case 'play':
      unawaited(audio.play(
          surah: n('s'), ayah: n('a'), continuous: p['on'] == 'true'));
    case 'word':
      unawaited(
          audio.playWord(surah: n('s'), ayah: n('a'), wordIndex: n('w')));
    case 'pause':
      await audio.pause();
    case 'resume':
      await audio.resume();
    case 'stop':
      await audio.stop();
    case 'mushaf':
      a.setMushafMode(p['on'] == 'true');
    case 'rules':
      a.setTajweedConfig(p['on'] == 'true'
          ? const rq.TajweedConfig()
          : AppState.defaultTajweedConfig);
    case 'mode':
      a.setMode(AppMode.values.byName(p['to']!));
    case 'fallback':
      a.forceFallbackNotifier.value = p['on'] == 'true';
    case 'badmic':
      FileMicrophone.opensBadly = p['on'] == 'true';
    case 'start':
      return m.startSession(
          page: a.currentMushafPage.value,
          surah: a.lastSurah,
          ayah: a.lastAyah);
    case 'join':
      return (await m.verifyAndJoinRoom(
              code: p['code']!, page: 1, surah: 1, ayah: 1))
          .name;
    case 'leave':
      await m.leaveSession();
    case 'mute':
      await m.setMicMuted(p['on'] == 'true');
    case 'speaker':
      await MaglisPlatform.setUserSpeaker(p['on'] == 'true');
    case 'answer': // The dialog on top: true agrees, false closes it.
      app.QuranApp.navigatorKey.currentState!.pop(p['on'] == 'true');
    case 'retry':
      m.retryConnections();
    default:
      throw ArgumentError(p['do']);
  }
  return 'ok';
}

void _serve(String name, FutureOr<Object?> Function(Map<String, String> p) f) =>
    registerExtension('ext.natlu.$name', (_, params) async {
      try {
        return ServiceExtensionResponse.result(
            jsonEncode({'value': await f(params)}));
      } catch (e, st) {
        return ServiceExtensionResponse.result(
            jsonEncode({'error': '$e', 'stack': '$st'}));
      }
    });

Future<void> main() async {
  final show = debugPrint;
  debugPrint = (message, {wrapWidth}) {
    note('LOG $message');
    show(message, wrapWidth: wrapWidth);
  };
  final realMicrophone = RecordPlatform.instance;
  _serve('state', (_) => state());
  _serve('do', act);
  _serve('log', (p) {
    final from = int.parse(p['from'] ?? '0');
    return [
      for (final l in lines)
        if (l.ms >= from) [l.ms, l.text],
    ];
  });
  _serve('sound', (p) {
    FileMicrophone.sound = base64Decode(p['pcm']!);
    return FileMicrophone.sound.length;
  });
  _serve('mic', (p) {
    FileMicrophone.speed = int.parse(p['speed'] ?? '1');
    RecordPlatform.instance =
        p['real'] == 'true' ? realMicrophone : FileMicrophone();
    return '${RecordPlatform.instance.runtimeType}';
  });
  _serve('words', (_) => [
        for (final w in screen!.controller.judgedWords())
          [
            w.surah,
            w.ayah,
            w.wordInAyah,
            w.verdict.name,
            for (final rq.ReciterError e in w.tajweedErrors ?? const [])
              '${e.expectedRule?.runtimeType ?? 'letter'} want ${e.expectedPh}'
                  ' ${e.expectedDuration ?? ''} got ${e.predictedPh}'
                  ' ${e.actualDuration ?? ''}',
          ],
      ]);

  WidgetsFlutterBinding.ensureInitialized();
  final onError = FlutterError.onError;
  FlutterError.onError = (d) {
    note('ERROR ${d.exceptionAsString()}\n${d.stack}');
    onError?.call(d);
  };
  // This tool wakes Flutter up before the app does, so these come here.
  PlatformDispatcher.instance.onError = (e, st) {
    note('ERROR uncaught: $e\n$st');
    return true;
  };
  // What keeps the app's own thread busy, and which pictures came late.
  int last = clock.elapsedMilliseconds;
  Timer.periodic(const Duration(milliseconds: 50), (_) {
    final now = clock.elapsedMilliseconds;
    if (now - last > 250) note('STALL ${now - last - 50} ms');
    last = now;
  });
  WidgetsBinding.instance.addTimingsCallback((List<FrameTiming> frames) {
    for (final f in frames) {
      if (f.totalSpan.inMilliseconds > 100) {
        note('FRAME build ${f.buildDuration.inMilliseconds}'
            ' raster ${f.rasterDuration.inMilliseconds} ms');
      }
    }
  });

  final prefs = await SharedPreferences.getInstance();
  // ignore: invalid_use_of_visible_for_testing_member
  SharedPreferences.setMockInitialValues({
    for (final key in prefs.getKeys())
      if (prefs.get(key) case final Object value) key: value,
    OnboardingScreen.doneKey: true,
    if (const bool.hasEnvironment('OFFLINE'))
      'recites_offline': const bool.fromEnvironment('OFFLINE'),
  });
  note('START ${defaultTargetPlatform.name}');
  app.main();
}

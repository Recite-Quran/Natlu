import 'package:flutter_test/flutter_test.dart';
import 'package:quran_tarteel/quran_tarteel.dart'
    show MatchingStrictness;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/core/app_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final app = AppState.instance;
  late SharedPreferences prefs;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  /// Opens the app with only [saved] on the device.
  Future<void> openWith(Map<String, Object> saved) async {
    await prefs.clear();
    for (final MapEntry(:key, :value) in saved.entries) {
      await switch (value) {
        final bool v => prefs.setBool(key, v),
        final int v => prefs.setInt(key, v),
        final double v => prefs.setDouble(key, v),
        final String v => prefs.setString(key, v),
        _ => prefs.setStringList(key, (value as List).cast<String>()),
      };
    }
    await app.load();
  }

  test('everything the reader sets is there at the next opening', () async {
    await openWith({});
    app
      ..setLanguage(AppLanguage.fr)
      ..setTheme(AppTheme.sepia)
      ..setMushafMode(false)
      ..setMode(AppMode.tajweed)
      ..setTajweedConfig(
        AppState.defaultTajweedConfig.copyWith(checkMadd: true),
      )
      ..setAutoScrollSpeed(5)
      ..setHasChosenAutoScrollSpeed(true)
      ..setFontSize(36, persistImmediately: true)
      ..toggleBlurMode();
    await app.setTajweedColors(true);
    await app.setMatchingStrictness(MatchingStrictness.strict);
    await app.saveMushafPage(300);
    await app.saveLastPosition(18, 40);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    final saved = {for (final key in prefs.getKeys()) key: prefs.get(key)!};

    await openWith({});
    expect(app.isMushafMode, isTrue);
    expect((app.lastSurah, app.lastAyah), (1, 1));

    await openWith(saved);
    expect(app.lang, AppLanguage.fr);
    expect(app.theme, AppTheme.sepia);
    expect(app.isMushafMode, isFalse);
    expect(app.currentMode, AppMode.tajweed);
    expect(app.tajweedConfig.checkMadd, isTrue);
    expect(app.tajweedConfig.checkTashkeel, isFalse);
    expect(app.autoScrollSpeed, 5);
    expect(app.hasChosenAutoScrollSpeed, isTrue);
    expect(app.fontSize, 36);
    expect(app.isBlurMode, isTrue);
    expect(app.isTajweedColorsOn, isTrue);
    expect(app.matchingStrictness, MatchingStrictness.strict);
    expect(app.currentMushafPage.value, 300);
    expect((app.lastSurah, app.lastAyah), (18, 40));
  });

  group('tajweed', () {
    test('is off for a new reader, and for one who never set it', () async {
      await openWith({'theme': 'black', 'last_mushaf_page': 20});
      expect(app.currentMode, AppMode.wordChecker);
      expect(app.tajweedConfig, AppState.defaultTajweedConfig);
      expect(app.tajweedConfig.isAnyCheckEnabled, isFalse);
    });

    test('stays as readers of version 1.2 left it', () async {
      // Rules were chosen; the mode was on already and so was never saved.
      await openWith({
        'tajweed_has_custom_config': true,
        'tajweed_check_tashkeel': true,
        'tajweed_check_ghunnah': true,
      });
      expect(app.currentMode, AppMode.tajweed);
      expect(app.tajweedConfig.checkGhunnah, isTrue);

      // Turned off and on again, with the rule it came with.
      await openWith({'app_mode': 'tajweed'});
      expect(app.currentMode, AppMode.tajweed);
      expect(
        app.tajweedConfig,
        AppState.defaultTajweedConfig.copyWith(checkTashkeel: true),
      );

      // Turned off, with rules kept for later.
      await openWith({
        'app_mode': 'wordChecker',
        'tajweed_check_madd': true,
      });
      expect(app.currentMode, AppMode.wordChecker);
      expect(app.tajweedConfig.checkMadd, isTrue);
    });
  });

  test('weaker listening banner alternates via its own pref key and migrates legacy seen id', () async {
    await openWith({
      'seen_banner_ids': ['other_banner', 'weaker_listening'],
    });
    await Future<void>.delayed(Duration.zero);
    expect(prefs.getBool('weaker_listening_skip_next'), isTrue);
    expect(prefs.getStringList('seen_banner_ids'), ['other_banner']);

    // Migrated skip flag suppresses the first call and flips to false.
    app.showWeakerListeningBanner();
    await Future<void>.delayed(Duration.zero);
    expect(app.currentBanner, isNull);
    expect(prefs.getBool('weaker_listening_skip_next'), isFalse);

    // Next call shows the banner and flips the dedicated flag back to true.
    app.showWeakerListeningBanner();
    await Future<void>.delayed(Duration.zero);
    expect(app.currentBanner?.id, 'weaker_listening');
    expect(prefs.getBool('weaker_listening_skip_next'), isTrue);
    expect(prefs.getStringList('seen_banner_ids'), ['other_banner']);

    // Calling while another banner is visible must NOT flip the flag.
    app.showWeakerListeningBanner();
    await Future<void>.delayed(Duration.zero);
    expect(prefs.getBool('weaker_listening_skip_next'), isTrue);
    app.dismissBanner();
  });

  test('existing weaker_listening_skip_next wins over stale legacy seen id and cleans it up', () async {
    await openWith({
      'weaker_listening_skip_next': false,
      'seen_banner_ids': ['keep_me', 'weaker_listening'],
    });
    await Future<void>.delayed(Duration.zero);
    expect(prefs.getBool('weaker_listening_skip_next'), isFalse);
    expect(prefs.getStringList('seen_banner_ids'), ['keep_me']);

    app.showWeakerListeningBanner();
    await Future<void>.delayed(Duration.zero);
    expect(app.currentBanner?.id, 'weaker_listening');
    expect(prefs.getBool('weaker_listening_skip_next'), isTrue);
    app.dismissBanner();
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/core/app_state.dart';
import 'package:the_great_quran/l10n/l10n.dart';

Map<String, dynamic> texts(AppLanguage language) =>
    (jsonDecode(File('lib/l10n/app_${language.name}.arb').readAsStringSync())
          as Map<String, dynamic>)
      ..removeWhere((key, _) => key.startsWith('@'));

void main() {
  final ar = lookupAppLocalizations(AppLanguage.ar.locale);
  final en = lookupAppLocalizations(AppLanguage.en.locale);

  test('every language has every text', () {
    final keys = texts(AppLanguage.en).keys.toSet();
    for (final language in AppLanguage.values) {
      final own = texts(language);
      expect(own.keys.toSet(), keys, reason: language.name);
      expect(own.values, everyElement(isNot(isEmpty)), reason: language.name);
      expect(AppLocalizations.supportedLocales, contains(language.locale));
    }
  });

  test('Arabic counts use the right form', () {
    String verses(int count) => ar.digits(ar.versesCount(count));
    expect(verses(1), 'آية واحدة');
    expect(verses(2), 'آيتان');
    expect(verses(3), '٣ آيات');
    expect(verses(10), '١٠ آيات');
    expect(verses(11), '١١ آية');
    expect(verses(100), '١٠٠ آية');
    expect(verses(286), '٢٨٦ آية');
    expect(ar.digits(ar.adviceHoldLonger(2)), contains('حركتين'));
    expect(ar.digits(ar.adviceHoldLonger(6)), contains('٦ حركات'));
  });

  test('digits and surah names follow the language', () {
    expect(ar.digits(ar.percent(50)), '٥٠٪');
    expect(en.digits(en.percent(50)), '50%');
    expect(ar.surahName(112), 'الإخلاص');
    expect(en.surahName(112), 'Al-Ikhlas');
    expect(en.surahName(0), '');
  });

  test('Persian, Bengali and Urdu digits, and right-to-left speeds', () {
    AppLocalizations of(AppLanguage l) => lookupAppLocalizations(l.locale);
    expect(of(AppLanguage.fa).digits(205), '۲۰۵');
    expect(of(AppLanguage.bn).digits(205), '২০৫');
    expect(of(AppLanguage.ur).digits(205), '205');
    expect(of(AppLanguage.ur).surahName(112), 'الإخلاص');
    expect(of(AppLanguage.fa).speed(3), '۱٫۵×');
    expect(of(AppLanguage.ur).speed(3), '1.5×');
    for (final typed in ['12345', '١٢٣٤٥', '۱۲۳۴۵', '১২৩৪৫', '१२३४५']) {
      expect(QuranTypography.toWesternDigits(typed), '12345');
    }
    final ru = of(AppLanguage.ru);
    expect(ru.versesCount(1), '1 аят');
    expect(ru.versesCount(3), '3 аята');
    expect(ru.versesCount(11), '11 аятов');
    expect(ru.versesCount(286), '286 аятов');
  });

  testWidgets('the device decides until the reader chooses', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final app = AppState.instance;
    void device(String code) {
      tester.platformDispatcher.localeTestValue = Locale(code);
      app.onDeviceLanguageChanged();
    }
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);

    device('tr');
    await app.load();
    expect(app.lang, AppLanguage.tr);
    device('zh');
    expect(app.lang, AppLanguage.ar, reason: 'not spoken by the app');
    device('fr');
    expect(app.lang, AppLanguage.fr);
    app.setLanguage(AppLanguage.ur);
    device('de');
    expect(app.lang, AppLanguage.ur);
    await tester.pump();
    await app.load();
    expect(app.lang, AppLanguage.ur, reason: 'kept after a restart');
  });

  testWidgets('a widget reads the language of its app', (tester) async {
    for (final (language, cancel) in [
      (AppLanguage.ar, 'إلغاء'),
      (AppLanguage.en, 'Cancel'),
    ]) {
      late String shown;
      await tester.pumpWidget(
        Localizations(
          locale: language.locale,
          delegates: AppLocalizations.localizationsDelegates,
          child: Builder(
            builder: (context) {
              shown = context.l10n.cancel;
              return const SizedBox();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(shown, cancel);
    }
  });
}

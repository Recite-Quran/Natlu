import 'package:flutter/widgets.dart';

import '../core/app_state.dart';
import '../core/surah_names.dart';
import 'generated/app_localizations.dart';

export 'app_language.dart';
export 'generated/app_localizations.dart';

/// The texts outside the widget tree, such as the system media controls.
AppLocalizations get appL10n =>
    lookupAppLocalizations(AppState.instance.lang.locale);

extension L10nContext on BuildContext {
  /// The app's texts in the current language: `context.l10n.cancel`.
  AppLocalizations get l10n => AppLocalizations.of(this) ?? appL10n;
}

extension L10nFormat on AppLocalizations {
  AppLanguage get language => AppLanguage.byCode(localeName)!;

  /// [value] with the digits this language reads; text around them is kept.
  String digits(Object value) {
    final int shift = language.zero - 0x30;
    return String.fromCharCodes([
      for (final c in '$value'.codeUnits)
        c >= 0x30 && c <= 0x39 ? c + shift : c,
    ]);
  }

  String surahName(int surah) =>
      language.isRtl ? SurahNames.arabic(surah) : SurahNames.english(surah);

  /// `1.5x`, in Arabic `١٫٥×`. The Latin `x` must not reach right-to-left
  /// text, where it would jump to the wrong side.
  String speed(int index) {
    final label = digits(AppState.speedLabels[index]);
    if (!language.isRtl) return label;
    return (label.startsWith(RegExp('[0-9]')) ? label : label.replaceAll('.', '٫'))
        .replaceAll('x', '×');
  }
}

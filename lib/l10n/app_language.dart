import 'package:flutter/widgets.dart';

import 'generated/app_localizations.dart';

/// The languages a reader can choose, in the order the picker lists them.
/// To add one: a line here, and its `app_<code>.arb` beside the others.
enum AppLanguage {
  ar('العربية', isRtl: true, zero: 0x0660),
  en('English'),
  id('Bahasa Indonesia'),
  ms('Bahasa Melayu'),
  ur('اردو', isRtl: true),
  fa('فارسی', isRtl: true, zero: 0x06F0),
  tr('Türkçe'),
  bn('বাংলা', zero: 0x09E6),
  hi('हिन्दी'),
  fr('Français'),
  es('Español'),
  pt('Português'),
  de('Deutsch'),
  ru('Русский');

  /// Its own name for itself, as the language picker shows it.
  final String nativeName;

  /// Written from right to left. These readers also know the surahs by their
  /// Arabic names.
  final bool isRtl;

  /// The character of its digit zero; the other nine follow it.
  final int zero;

  const AppLanguage(this.nativeName, {this.isRtl = false, this.zero = 0x30});

  TextDirection get direction => isRtl ? TextDirection.rtl : TextDirection.ltr;

  Locale get locale => Locale(name);

  /// The language with this code, if the app speaks it.
  static AppLanguage? byCode(String? code) => values.asNameMap()[code];

  /// The language of the device, or Arabic when the app does not speak it.
  static AppLanguage get ofDevice =>
      byCode(WidgetsBinding.instance.platformDispatcher.locale.languageCode) ??
      ar;
}

/// A message that finds its words when it is shown, in the language of then.
/// Services and state hold these instead of finished text.
typedef L10nText = String Function(AppLocalizations l10n);

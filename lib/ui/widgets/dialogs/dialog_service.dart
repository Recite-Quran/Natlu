import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:quran_tarteel/quran_tarteel.dart'
    show ReciterError, VoiceSearchResult;
import '../../../audio/quran_audio_service.dart';
import '../../../core/app_state.dart';
import '../../../core/highlighting_controller.dart';
import 'app_alert_dialogs.dart';
import 'app_picker_dialogs.dart';
import 'error_detail_dialog.dart';
import 'voice_search_dialog.dart';
import '../../feature_hints.dart';
import '../../meeting_screen.dart';
import 'settings_sheet.dart';
import 'surah_picker_sheet.dart';
import 'tajweed_rules_dialog.dart';
import 'dialog_base.dart';

export 'app_alert_dialogs.dart' show PermissionReason;
export 'package:quran_tarteel/quran_tarteel.dart' show VoiceSearchResult;
export 'audio_download_dialog.dart' show AudioDownloadDialog;
export 'tajweed_rules_dialog.dart' show TajweedRulesDialog;
export 'dialog_base.dart';

/// Centralized Dialog Service facade.
abstract final class DialogService {
  static Color get barrierColor => DialogTokens.barrierColor;

  static void showTajweedError(
    BuildContext context, {
    required String word,
    required List<ReciterError> errors,
    int? surah,
    int? ayah,
    int? wordIndex,
  }) {
    ErrorDetailDialog.show(
      context,
      word: word,
      errors: errors,
      surah: surah,
      ayah: ayah,
      wordIndex: wordIndex,
    );
  }

  static Future<bool?> showVoiceSearch(
    BuildContext context, {
    required VoidCallback onStop,
    ValueListenable<bool>? isLoading,
    ValueListenable<VoiceSearchResult?>? searchResultNotifier,
    void Function(int surah, int ayah)? onSelectCandidate,
    ValueChanged<bool>? onHoldChanged,
  }) {
    return VoiceSearchDialog.show(
      context,
      onStop: onStop,
      isLoading: isLoading,
      searchResultNotifier: searchResultNotifier,
      onSelectCandidate: onSelectCandidate,
      onHoldChanged: onHoldChanged,
    );
  }

  static Future<void> showThemeSelection(
    BuildContext context, {
    required VoidCallback onThemeSelected,
    bool barrierDismissible = false,
    bool allowDone = false,
  }) {
    return showDialog<void>(
      context: context,
      barrierColor: barrierColor,
      barrierDismissible: barrierDismissible,
      builder: (ctx) => ThemeSelectionDialog(
        onThemeSelected: onThemeSelected,
        showDoneAction: allowDone,
      ),
    );
  }

  static Future<bool> showModelDownload(BuildContext context) async {
    return await showDialog<bool>(
          context: context,
          barrierColor: barrierColor,
          // A tap beside it is no answer.
          barrierDismissible: false,
          builder: (ctx) => const ModelDownloadDialog(),
        ) ??
        false;
  }

  static Future<void> showPermission(
    BuildContext context, {
    required PermissionReason reason,
  }) {
    return showDialog<void>(
      context: context,
      barrierColor: barrierColor,
      barrierDismissible: true,
      builder: (ctx) => PermissionDialog(reason: reason),
    );
  }

  static Future<void> showSpeedSelection(
    BuildContext context, {
    VoidCallback? onSpeedSelected,
  }) {
    return showDialog<void>(
      context: context,
      barrierColor: barrierColor,
      barrierDismissible: true,
      builder: (ctx) => SpeedSelectionDialog(
        onSpeedSelected: () {
          onSpeedSelected?.call();
          if (ctx.mounted && Navigator.of(ctx).canPop()) {
            Navigator.of(ctx).pop();
          }
        },
      ),
    );
  }

  static Future<void> showSettings(BuildContext context) {
    return AppSheets.show<void>(context, builder: (_) => const SettingsSheet());
  }

  static Future<void> showTajweedSettings(
    BuildContext context, {
    FeatureHint? about,
  }) => TajweedRulesDialog.show(context, about: about);

  static Future<void> showMaglisEntry(
    BuildContext context, {
    String? initialCode,
  }) {
    return MeetingScreen.open(context, initialCode: initialCode);
  }

  static Future<void> showCommunity(BuildContext context) async {
    final uri = Uri.parse('https://t.me/Recite_Quraan1');
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
  }

  static Future<void> showSurahPicker(
    BuildContext context, {
    required int current,
    int? currentAyah,
    required bool isRecording,
    required bool isVoiceSearching,
    bool showLayoutToggle = true,
    required VoidCallback onToggleRecord,
    required VoidCallback onVoiceSearchToggle,
    required void Function(int surah, {int? ayah}) onPick,
  }) {
    return AppSheets.show<void>(
      context,
      builder: (_) => SurahPickerSheet(
        current: current,
        currentAyah: currentAyah,
        isRecording: isRecording,
        isVoiceSearching: isVoiceSearching,
        showLayoutToggle: showLayoutToggle,
        onToggleRecord: onToggleRecord,
        onVoiceSearchToggle: onVoiceSearchToggle,
        onPick: onPick,
      ),
    );
  }
}

/// Centralized Quran User Interaction Service.
abstract final class QuranInteractionService {
  static Future<void> selectAyah({
    required int surah,
    required int ayah,
    required HighlightingController controller,
    VoidCallback? onTap,
  }) async {
    if (controller.isRemoteReciting) {
      return;
    }
    if (controller.isAudioActive) {
      unawaited(QuranAudioService.instance.stop());
      controller.clearAudio();
    }
    controller.setCoordinate(
      surah,
      ayah,
      preserveOtherSurahStates: true,
      clearTargetSurah: false,
    );
    onTap?.call();
  }

  static void handleWordTap({
    required BuildContext context,
    required int surah,
    required int ayah,
    required int wordIndex,
    required String wordText,
    required HighlightingController controller,
    bool isRecording = false,
    VoidCallback? onAyahTap,
  }) {
    final bool isAlreadySelected =
        controller.targetSurah == surah && controller.activeAyah.value == ayah;

    final bool isYellow = controller.isWordYellow(
      ayah,
      wordIndex,
      surah: surah,
    );
    final errors = isYellow
        ? controller.wordErrors(surah, ayah, wordIndex)
        : null;
    final bool hasYellowError = errors != null && errors.isNotEmpty;

    if (hasYellowError) {
      final bool isIdle = !isRecording && !controller.isRemoteReciting;
      if (isIdle && !isAlreadySelected) {
        selectAyah(
          surah: surah,
          ayah: ayah,
          controller: controller,
          onTap: onAyahTap,
        );
        return;
      }

      AppState.instance.markTajweedWordClicked();
      unawaited(FeatureHints.instance.used(FeatureHint.yellowWord));
      DialogService.showTajweedError(
        context,
        word: wordText,
        errors: errors,
        surah: surah,
        ayah: ayah,
        wordIndex: wordIndex,
      );
      return;
    }

    final bool isRemoteListener = controller.isRemoteReciting;
    if (!isAlreadySelected && !isRemoteListener) {
      selectAyah(
        surah: surah,
        ayah: ayah,
        controller: controller,
        onTap: onAyahTap,
      );
      return;
    }

    unawaited(FeatureHints.instance.used(FeatureHint.playWord));
    QuranAudioService.instance.playWord(
      surah: surah,
      ayah: ayah,
      wordIndex: wordIndex,
    );
  }

  static Future<void> toggleAyahAudio({
    required int surah,
    required int ayah,
    required HighlightingController controller,
    required bool isRecording,
    VoidCallback? onTap,
  }) async {
    unawaited(FeatureHints.instance.used(FeatureHint.playAyah));
    onTap?.call();
    await QuranAudioService.instance.toggleAyah(
      surah: surah,
      ayah: ayah,
      continuous: !isRecording && !controller.isRemoteReciting,
    );
  }

  static Color resolveWordDisplayColor({
    required int ayah,
    required int wordIndex,
    required HighlightingController controller,
    required AppState app,
    required ThemeColors colors,
    int? surah,
    bool isBlurEffective = false,
  }) {
    if (wordIndex < 0) return colors.text;
    final int s =
        surah ??
        (controller.targetSurah != 0
            ? controller.targetSurah
            : AppState.instance.lastSurah);

    if (isBlurEffective && !controller.isWordRead(ayah, wordIndex, surah: s)) {
      return Colors.transparent;
    }

    return colors.text;
  }
}

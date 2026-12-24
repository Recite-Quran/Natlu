import 'dart:async';

import 'package:flutter/material.dart';
import 'package:quran_tarteel/quran_tarteel.dart'
    show MatchingStrictness, TajweedConfig;
import '../../../core/app_state.dart';
import '../../../l10n/l10n.dart';
import '../../design/ui_style.dart';
import 'dialog_base.dart';

typedef _Rule = ({
  String key,

  /// The letter or mark the rule is about.
  String sign,
  L10nText name,
  bool supportedOnFallback,
});

class TajweedRulesDialog extends StatefulWidget {
  const TajweedRulesDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog<void>(
      context: context,
      barrierColor: DialogTokens.barrierColor,
      // Larger letters would push the rules out of view.
      builder: (_) => MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.4,
        child: const TajweedRulesDialog(),
      ),
    );
  }

  @override
  State<TajweedRulesDialog> createState() => _TajweedRulesDialogState();
}

class _TajweedRulesDialogState extends State<TajweedRulesDialog> {
  late TajweedConfig _config;

  late MatchingStrictness _strictness;

  static final List<_Rule> _rules = [
    (
      key: 'checkTashkeel',
      sign: 'بَ',
      name: (l) => l.ruleTashkeel,
      supportedOnFallback: false,
    ),
    (
      key: 'checkMadd',
      sign: 'آ',
      name: (l) => l.ruleMadd,
      supportedOnFallback: true,
    ),
    (
      key: 'checkShaddah',
      sign: 'بّ',
      name: (l) => l.ruleShaddah,
      supportedOnFallback: true,
    ),
    (
      key: 'checkGhunnah',
      sign: 'ن',
      name: (l) => l.ruleGhunnah,
      supportedOnFallback: true,
    ),
    (
      key: 'checkLetterSwap',
      sign: 'ض',
      name: (l) => l.ruleLetters,
      supportedOnFallback: true,
    ),
    (
      key: 'checkQalqalah',
      sign: 'ق',
      name: (l) => l.ruleQalqalah,
      supportedOnFallback: false,
    ),
  ];

  @override
  void initState() {
    super.initState();
    _config = AppState.instance.tajweedConfig;
    _strictness = AppState.instance.matchingStrictness;
  }

  static List<_Rule> _visibleRulesFor(bool isUsingFallback) => isUsingFallback
      ? _rules.where((r) => r.supportedOnFallback).toList(growable: false)
      : _rules;

  bool _isChecked(String key) => switch (key) {
    'checkMadd' => _config.checkMadd,
    'checkTashkeel' => _config.checkTashkeel,
    'checkGhunnah' => _config.checkGhunnah,
    'checkShaddah' => _config.checkShaddah,
    'checkQalqalah' => _config.checkQalqalah,
    _ => _config.checkLetterSwap,
  };

  void _toggle(String key) {
    setState(() {
      _config = switch (key) {
        'checkMadd' => _config.copyWith(checkMadd: !_config.checkMadd),
        'checkTashkeel' => _config.copyWith(
          checkTashkeel: !_config.checkTashkeel,
        ),
        'checkGhunnah' => _config.copyWith(checkGhunnah: !_config.checkGhunnah),
        'checkShaddah' => _config.copyWith(checkShaddah: !_config.checkShaddah),
        'checkQalqalah' => _config.copyWith(
          checkQalqalah: !_config.checkQalqalah,
        ),
        _ => _config.copyWith(checkLetterSwap: !_config.checkLetterSwap),
      };
    });
  }

  bool _allSelectedFor(
    List<_Rule> rules,
  ) => rules.every((r) => _isChecked(r.key));

  void _toggleAll(bool isUsingFallback) {
    final visibleRules = _visibleRulesFor(isUsingFallback);
    setState(() {
      final selectAll = !_allSelectedFor(visibleRules);
      _config = _config.copyWith(
        checkMadd: selectAll,
        checkTashkeel: isUsingFallback ? _config.checkTashkeel : selectAll,
        checkGhunnah: selectAll,
        checkShaddah: selectAll,
        checkQalqalah: isUsingFallback ? _config.checkQalqalah : selectAll,
        checkLetterSwap: selectAll,
      );
    });
  }

  void _onDone(bool isUsingFallback) {
    final app = AppState.instance;
    final bool isOn = app.currentMode == AppMode.tajweed;
    final bool sameRules = _config == app.tajweedConfig;
    final bool sameWords = _strictness == app.matchingStrictness;
    app.setTajweedConfig(_config);
    unawaited(app.setMatchingStrictness(_strictness));
    // With the rules left as they were, tajweed that is on stays on, and a
    // change to the word checking alone does not switch it on.
    if (!sameRules || (!isOn && sameWords)) {
      final bool hasAnyVisibleCheck = _visibleRulesFor(
        isUsingFallback,
      ).any((r) => _isChecked(r.key));
      app.setMode(hasAnyVisibleCheck ? AppMode.tajweed : AppMode.wordChecker);
    }
    Navigator.of(context).pop();
  }

  void _onTurnOff() {
    final app = AppState.instance;
    app.setMode(AppMode.wordChecker);
    Navigator.of(context).pop();
  }

  Widget _buildStrictness(ThemeColors c, AppLocalizations l10n) {
    final int selected = _strictness == MatchingStrictness.strict ? 1 : 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.strictnessTitle,
                style: UiType.rowTitle(c.textSecondary),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: AppSegmentedPillSelector(
                labels: [l10n.strictnessGeneral, l10n.strictnessStrict],
                selected: selected,
                c: c,
                height: 38,
                onSelected: (i) => setState(
                  () => _strictness = i == 1
                      ? MatchingStrictness.strict
                      : MatchingStrictness.general,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        // As tall as the longer hint, so the choice never moves the rules.
        IndexedStack(
          index: selected,
          children: [
            for (final hint in [
              l10n.strictnessGeneralHint,
              l10n.strictnessStrictHint,
            ])
              Text(hint, style: UiType.caption(c.textSecondary, size: 12.5)),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final l10n = context.l10n;
    final bool isOn = app.currentMode == AppMode.tajweed;

    return ValueListenableBuilder<bool>(
      valueListenable: app.isUsingFallbackNotifier,
      builder: (context, isUsingFallback, _) {
        final rules = _visibleRulesFor(isUsingFallback);
        final selectAll = TextButton(
          onPressed: () => _toggleAll(isUsingFallback),
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 36),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          child: Text(
            _allSelectedFor(rules) ? l10n.deselectAll : l10n.selectAll,
            style: UiType.button(c.primary, size: 13.5),
          ),
        );
        return AppDialog(
          title: isUsingFallback ? l10n.tajweedTitle : l10n.checkTitle,
          trailing: isUsingFallback ? selectAll : null,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Only the primary engine can match strictly.
              if (!isUsingFallback) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: _buildStrictness(c, l10n),
                ),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 24, end: 16),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.tajweedTitle,
                          style: UiType.rowTitle(c.textSecondary),
                        ),
                      ),
                      selectAll,
                    ],
                  ),
                ),
              ],
              for (final rule in rules)
                _RuleRow(
                  name: rule.name(l10n),
                  notice: rule.key == 'checkQalqalah'
                      ? l10n.ruleQalqalahNotice
                      : null,
                  sign: rule.sign,
                  checked: _isChecked(rule.key),
                  onTap: () => _toggle(rule.key),
                ),
            ],
          ),
          primaryAction: AppDialogActionItem(
            label: l10n.done,
            onPressed: () => _onDone(isUsingFallback),
          ),
          secondaryAction: isOn
              ? AppDialogActionItem(
                  label: l10n.tajweedTurnOff,
                  isDestructive: true,
                  onPressed: _onTurnOff,
                )
              : AppDialogActionItem(
                  label: l10n.cancel,
                  onPressed: () => Navigator.of(context).pop(),
                ),
        );
      },
    );
  }
}

/// A rule to tick, with its letter.
class _RuleRow extends StatelessWidget {
  final String name;
  final String? notice;
  final String sign;
  final bool checked;
  final VoidCallback onTap;

  const _RuleRow({
    required this.name,
    this.notice,
    required this.sign,
    required this.checked,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppState.instance.colors;
    return Semantics(
      checked: checked,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 40),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 3),
            child: Row(
              children: [
                UiCheck(checked),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        name,
                        style: UiType.body(c.text, size: 14.5, height: 1.3),
                      ),
                      if (notice != null)
                        Text(
                          notice!,
                          style: UiType.caption(
                            c.warning,
                            size: 11.5,
                            height: 1.3,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                ExcludeSemantics(
                  child: SizedBox(
                    width: 28,
                    child: Text(
                      sign,
                      textAlign: TextAlign.center,
                      textScaler: TextScaler.noScaling,
                      style: UiType.display(
                        checked ? c.primary : c.textSecondary,
                        size: 19,
                        height: 1.5,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

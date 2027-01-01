import 'dart:async';

import 'package:flutter/material.dart';
import 'package:quran_tarteel/quran_tarteel.dart'
    show MatchingStrictness, TajweedConfig;
import '../../../core/app_state.dart';
import '../../../l10n/l10n.dart';
import '../../design/ui_style.dart';
import '../../feature_hints.dart';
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

  /// The choice that [about] is about wears its gold ring.
  static Future<void> show(BuildContext context, {FeatureHint? about}) {
    return showDialog<void>(
      context: context,
      barrierColor: DialogTokens.barrierColor,
      // Larger letters would push the rules out of view.
      builder: (_) => MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.4,
        child: HintPointerHost(hint: about, child: const TajweedRulesDialog()),
      ),
    );
  }

  @override
  State<TajweedRulesDialog> createState() => _TajweedRulesDialogState();
}

class _TajweedRulesDialogState extends State<TajweedRulesDialog> {
  // Nothing is applied before it is saved.
  late bool _isOn;
  late TajweedConfig _config;
  late MatchingStrictness _strictness;
  late bool _hasTeacher;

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
    final app = AppState.instance;
    _isOn = app.currentMode == AppMode.tajweed;
    _config = app.tajweedConfig;
    _strictness = app.matchingStrictness;
    _hasTeacher = app.teacherNotifier.value;
  }

  static List<_Rule> _visibleRulesFor(bool isUsingFallback) => [
    for (final rule in _rules)
      if (isUsingFallback
          ? rule.supportedOnFallback
          : rule.key != 'checkQalqalah' ||
                AppState.instance.canCheckQalqalah())
        rule,
  ];

  bool _isChecked(String key) => switch (key) {
    'checkMadd' => _config.checkMadd,
    'checkTashkeel' => _config.checkTashkeel,
    'checkGhunnah' => _config.checkGhunnah,
    'checkShaddah' => _config.checkShaddah,
    'checkQalqalah' => _config.checkQalqalah,
    _ => _config.checkLetterSwap,
  };

  void _check(String key, bool on) => _config = switch (key) {
    'checkMadd' => _config.copyWith(checkMadd: on),
    'checkTashkeel' => _config.copyWith(checkTashkeel: on),
    'checkGhunnah' => _config.copyWith(checkGhunnah: on),
    'checkShaddah' => _config.copyWith(checkShaddah: on),
    'checkQalqalah' => _config.copyWith(checkQalqalah: on),
    _ => _config.copyWith(checkLetterSwap: on),
  };

  /// The teacher comes and goes with tajweed. After that he can be chosen by
  /// himself.
  void _setTajweed(bool on) {
    if (on != _isOn) _hasTeacher = on;
    _isOn = on;
  }

  /// Tajweed is on while a rule is ticked. A tap on a rule turns it on too.
  void _toggle(String key, List<_Rule> rules) => setState(() {
    _check(key, !_isOn || !_isChecked(key));
    _setTajweed(rules.any((r) => _isChecked(r.key)));
  });

  /// The rules chosen before come back. The first time these are all of them
  /// but Qalqalah, which only works in a slow recitation.
  void _switch(bool on, List<_Rule> rules) => setState(() {
    _setTajweed(on);
    if (!on || rules.any((r) => _isChecked(r.key))) return;
    for (final rule in rules) {
      _check(rule.key, rule.key != 'checkQalqalah');
    }
  });

  /// The teacher has a wrong word repeated.
  void _setTeacher(bool on) {
    unawaited(FeatureHints.instance.used(FeatureHint.teacher));
    setState(() => _hasTeacher = on);
  }

  void _save() {
    final app = AppState.instance;
    app.setTajweedConfig(_config);
    unawaited(app.setMatchingStrictness(_strictness));
    unawaited(app.setTeacher(_hasTeacher));
    app.setMode(_isOn ? AppMode.tajweed : AppMode.wordChecker);
    Navigator.of(context).pop();
  }

  /// Two ways to correct, and what the chosen one does in words. These take the
  /// height of the longer one of [hints], so a choice moves nothing.
  static Widget _choice(
    ThemeColors c,
    String title, {
    required List<String> labels,
    required List<String> hints,
    required int selected,
    required ValueChanged<int> onSelected,
    Set<FeatureHint> glow = const {},
  }) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              flex: 5,
              child: Text(title, style: UiType.rowTitle(c.text)),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 6,
              child: HintGlow(
                hints: glow,
                radius: UiRadius.sm,
                child: AppSegmentedPillSelector(
                  labels: labels,
                  selected: selected,
                  c: c,
                  height: 38,
                  onSelected: onSelected,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        IndexedStack(
          index: selected,
          children: [
            for (final hint in hints)
              Text(hint, style: UiType.caption(c.textSecondary, size: 12.5)),
          ],
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final c = app.colors;
    final l10n = context.l10n;

    return ValueListenableBuilder<bool>(
      valueListenable: app.isUsingFallbackNotifier,
      builder: (context, isUsingFallback, _) {
        final rules = _visibleRulesFor(isUsingFallback);
        final onOff = Semantics(
          label: l10n.tajweedTitle,
          child: Switch(
            value: _isOn,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onChanged: (on) => _switch(on, rules),
          ),
        );
        return AppDialog(
          title: isUsingFallback ? l10n.tajweedTitle : l10n.checkTitle,
          trailing: isUsingFallback ? onOff : null,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Only the primary engine can match strictly.
              if (!isUsingFallback) ...[
                _choice(
                  c,
                  l10n.strictnessTitle,
                  labels: [l10n.strictnessGeneral, l10n.strictnessStrict],
                  hints: [
                    l10n.strictnessGeneralHint,
                    l10n.strictnessStrictHint,
                  ],
                  selected: _strictness == MatchingStrictness.strict ? 1 : 0,
                  onSelected: (i) {
                    unawaited(
                      FeatureHints.instance.used(FeatureHint.wordStrictness),
                    );
                    setState(
                      () => _strictness = i == 1
                          ? MatchingStrictness.strict
                          : MatchingStrictness.general,
                    );
                  },
                  glow: const {FeatureHint.wordStrictness},
                ),
                const SizedBox(height: 10),
              ],
              _choice(
                c,
                l10n.onMistakeTitle,
                labels: [l10n.onMistakeGoOn, l10n.onMistakeRepeat],
                hints: [l10n.onMistakeGoOnHint, l10n.onMistakeRepeatHint],
                selected: _hasTeacher ? 1 : 0,
                onSelected: (i) => _setTeacher(i == 1),
                glow: const {FeatureHint.teacher},
              ),
              const SizedBox(height: 10),
              const UiDivider(indent: 24, endIndent: 24),
              const SizedBox(height: 6),
              if (!isUsingFallback) ...[
                Padding(
                  // The switch keeps 4 around itself.
                  padding: const EdgeInsetsDirectional.only(start: 24, end: 20),
                  child: Row(
                    children: [
                      Expanded(
                        child: ExcludeSemantics(
                          child: Text(
                            l10n.tajweedTitle,
                            style: UiType.rowTitle(c.text),
                          ),
                        ),
                      ),
                      onOff,
                    ],
                  ),
                ),
                const SizedBox(height: 2),
              ],
              // A tap on what is dimmed turns it on.
              AnimatedOpacity(
                opacity: _isOn ? 1 : 0.5,
                duration: UiMotion.fast,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final rule in rules)
                      _RuleRow(
                        name: rule.name(l10n),
                        notice: rule.key == 'checkQalqalah'
                            ? l10n.ruleQalqalahNotice
                            : null,
                        sign: rule.sign,
                        checked: _isChecked(rule.key),
                        onTap: () => _toggle(rule.key, rules),
                      ),
                  ],
                ),
              ),
            ],
          ),
          primaryAction: AppDialogActionItem(
            label: l10n.save,
            onPressed: _save,
          ),
          secondaryAction: AppDialogActionItem(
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

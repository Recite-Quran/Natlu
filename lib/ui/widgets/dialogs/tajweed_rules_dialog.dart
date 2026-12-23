import 'package:flutter/material.dart';
import 'package:quran_tarteel/quran_tarteel.dart' show TajweedConfig;
import '../../../core/app_state.dart';
import '../../../l10n/l10n.dart';
import '../../design/ui_style.dart';
import '../quran_words.dart';
import 'dialog_base.dart';

typedef _Rule = ({
  String key,
  L10nText name,
  L10nText? notice,
  bool supportedOnFallback,
});

class TajweedRulesDialog extends StatefulWidget {
  const TajweedRulesDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog<void>(
      context: context,
      barrierColor: DialogTokens.barrierColor,
      builder: (_) => const TajweedRulesDialog(),
    );
  }

  @override
  State<TajweedRulesDialog> createState() => _TajweedRulesDialogState();
}

class _TajweedRulesDialogState extends State<TajweedRulesDialog> {
  late TajweedConfig _config;

  /// A word of the Quran that shows each rule: surah, verse, word, length.
  static const Map<String, (int, int, int, int)> _examples = {
    'checkTashkeel': (1, 1, 0, 1),
    'checkMadd': (1, 7, 8, 1),
    'checkShaddah': (1, 2, 2, 1),
    'checkGhunnah': (114, 6, 2, 1),
    'checkLetterSwap': (1, 6, 1, 1),
    'checkQalqalah': (112, 1, 3, 1),
  };

  static final List<_Rule> _rules = [
    (
      key: 'checkTashkeel',
      name: (l) => l.ruleTashkeel,
      notice: null,
      supportedOnFallback: true,
    ),
    (
      key: 'checkMadd',
      name: (l) => l.ruleMadd,
      notice: null,
      supportedOnFallback: true,
    ),
    (
      key: 'checkShaddah',
      name: (l) => l.ruleShaddah,
      notice: null,
      supportedOnFallback: true,
    ),
    (
      key: 'checkGhunnah',
      name: (l) => l.ruleGhunnah,
      notice: null,
      supportedOnFallback: true,
    ),
    (
      key: 'checkLetterSwap',
      name: (l) => l.ruleLetters,
      notice: null,
      supportedOnFallback: true,
    ),
    (
      key: 'checkQalqalah',
      name: (l) => l.ruleQalqalah,
      notice: (l) => l.ruleQalqalahNotice,
      supportedOnFallback: false,
    ),
  ];

  @override
  void initState() {
    super.initState();
    _config = AppState.instance.tajweedConfig;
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
        checkTashkeel: selectAll,
        checkGhunnah: selectAll,
        checkShaddah: selectAll,
        checkQalqalah: isUsingFallback ? _config.checkQalqalah : selectAll,
        checkLetterSwap: selectAll,
      );
    });
  }

  void _onDone(bool isUsingFallback) {
    final app = AppState.instance;
    app.setTajweedConfig(_config);
    final hasAnyVisibleCheck = _visibleRulesFor(
      isUsingFallback,
    ).any((r) => _isChecked(r.key));
    if (!hasAnyVisibleCheck) {
      app.setMode(AppMode.wordChecker);
    } else {
      app.setMode(AppMode.tajweed);
    }
    Navigator.of(context).pop();
  }

  void _onTurnOff() {
    final app = AppState.instance;
    app.setMode(AppMode.wordChecker);
    Navigator.of(context).pop();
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
        return AppDialog(
          pinned: true,
          title: l10n.tajweedTitle,
          subtitle: l10n.tajweedSubtitle,
          content: ListView(
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            children: [
              _RuleRow(
                title: _allSelectedFor(rules)
                    ? l10n.deselectAll
                    : l10n.selectAll,
                titleColor: c.primary,
                checked: _allSelectedFor(rules),
                onTap: () => _toggleAll(isUsingFallback),
              ),
              for (final rule in rules) ...[
                const UiDivider(indent: 64, endIndent: 24),
                _RuleRow(
                  title: rule.name(l10n),
                  notice: rule.notice?.call(l10n),
                  example: DialogTokens.isTight(context)
                      ? null
                      : _examples[rule.key],
                  checked: _isChecked(rule.key),
                  onTap: () => _toggle(rule.key),
                ),
              ],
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

class _RuleRow extends StatelessWidget {
  final String title;
  final Color? titleColor;
  final String? notice;
  final (int, int, int, int)? example;
  final bool checked;
  final VoidCallback onTap;

  const _RuleRow({
    required this.title,
    this.titleColor,
    this.notice,
    this.example,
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
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
            child: Row(
              children: [
                UiCheck(checked),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: UiType.body(
                          titleColor ?? c.text,
                          size: 15.5,
                          height: 1.4,
                        ),
                      ),
                      if (notice != null)
                        Text(
                          notice!,
                          style: UiType.caption(c.warning, size: 12),
                        ),
                    ],
                  ),
                ),
                if (example case (final s, final a, final w, final n)?)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(start: 12),
                    child: QuranWords(
                      s,
                      a,
                      start: w,
                      count: n,
                      size: 24,
                      color: checked ? c.primary : c.muted,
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

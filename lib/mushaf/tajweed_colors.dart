import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:qvp_flutter/qvp_flutter.dart';

import '../core/app_state.dart';

/// Isolated controller for optional Dar al-Maarifa tajweed colours on
/// [QvpLayer.base].
///
/// When [AppState.isTajweedColorsOn] is `false`, nothing is loaded, no `.qvl`
/// files are read, and [sync] returns immediately without touching the page.
/// Recitation verdicts and hifz hiding live on [QvpLayer.theme] above it.
class TajweedColors {
  static const String _asset = 'assets/tajweed/dar-al-maarifa.qtd';

  /// Dark-theme overrides for the 8 Dar al-Maarifa legend hues (`0xRRGGBBAA`),
  /// calibrated against [AppState]'s `#191815` charcoal paper.
  static const Map<int, Color> _darkPalette = {
    0x9A1040FF: Color(0xFFE06388), // madd-lazim
    0xFF1F3AFF: Color(0xFFEF6B6B), // madd-wajib
    0xFF7A1AFF: Color(0xFFE89852), // madd-jaiz
    0xE8B830FF: Color(0xFFD9B85B), // madd-2
    0xA5A3A4FF: Color(0xFF7A766E), // silent / idgham / iqlab
    0x5E996EFF: Color(0xFF6EB482), // ghunnah
    0x264F86FF: Color(0xFF7BA3D6), // raa-tafkheem
    0x12A8F0FF: Color(0xFF5CBBE8), // qalqalah
  };

  QvpTajweed? _scheme;
  Future<void>? _loading;
  final Expando<bool> _pending = Expando();
  static final Expando<bool> _attached = Expando();
  static final Expando<(bool, bool)> _state = Expando();

  bool get isLoaded => _scheme != null && !_scheme!.isDisposed;

  static String formatLetterKey(int pageNumber) =>
      '${pageNumber.toString().padLeft(3, '0')}.qvl';

  /// Attaches pre-read `.qvl` bytes to a freshly decoded page and paints them.
  /// Re-checks [AppState.isTajweedColorsOn] after the async read finishes so a
  /// toggle OFF mid-decode leaves the page completely untouched.
  void attachOnDecode(QvpPage page, Uint8List? qvl) {
    if (page.isDisposed || !AppState.instance.isTajweedColorsOn || !isLoaded) {
      return;
    }
    final ok = qvl != null && qvl.isNotEmpty && page.attachLetters(qvl);
    _attached[page] = ok;
    if (ok) _apply(page);
  }

  /// Applies or clears tajweed colours on [page] (`ms: 0`, so no ticker runs
  /// and no layout changes).
  void sync(
    QvpPage page, {
    required QvpEngine engine,
    required Future<Uint8List?> Function(String name) read,
  }) {
    if (page.isDisposed) return;
    final prev = _state[page];
    if (!AppState.instance.isTajweedColorsOn) {
      if (prev != null && prev.$1) {
        page.batch(() => page.clearLayer(QvpLayer.base));
        _state[page] = (false, false);
      }
      return;
    }
    if (_attached[page] == false) return;
    if (!isLoaded || _attached[page] == null) {
      unawaited(_prepareAndApply(page, engine: engine, read: read));
      return;
    }
    _apply(page);
  }

  Future<void> _ensureLoaded(QvpEngine engine) {
    if (isLoaded) return Future.value();
    return _loading ??= _loadScheme(engine).whenComplete(() {
      _loading = null;
    });
  }

  Future<void> _loadScheme(QvpEngine engine) async {
    try {
      final data = await rootBundle.load(_asset);
      _scheme = engine.loadTajweed(Uint8List.sublistView(data));
    } catch (e) {
      if (kDebugMode) debugPrint('Error loading tajweed scheme: $e');
    }
  }

  Future<void> _prepareAndApply(
    QvpPage page, {
    required QvpEngine engine,
    required Future<Uint8List?> Function(String name) read,
  }) async {
    final pageNumber = page.page;
    if (_pending[page] == true) return;
    _pending[page] = true;
    try {
      final bool needScheme = !isLoaded;
      final bool needLetters = _attached[page] == null;
      final results = await Future.wait<Object?>([
        if (needScheme) _ensureLoaded(engine),
        if (needLetters) read(formatLetterKey(pageNumber)),
      ]);
      if (page.isDisposed || !AppState.instance.isTajweedColorsOn || !isLoaded) {
        return;
      }
      final qvl = needLetters
          ? results[needScheme ? 1 : 0] as Uint8List?
          : null;
      page.batch(() {
        if (needLetters) {
          final ok = qvl != null && qvl.isNotEmpty && page.attachLetters(qvl);
          _attached[page] = ok;
        }
        if (_attached[page] == true) _apply(page);
      });
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Error applying tajweed for page $pageNumber: $e');
      }
      if (_attached[page] == null && isLoaded) {
        _attached[page] = false;
      }
    } finally {
      _pending[page] = null;
    }
  }

  void _apply(QvpPage page) {
    final tajweed = _scheme;
    if (tajweed == null || tajweed.isDisposed) return;
    final bool isDark = AppState.instance.isDarkMode;
    final prev = _state[page];
    if (prev == (true, isDark)) return;
    page.batch(() {
      if (prev != null && prev.$1) page.clearLayer(QvpLayer.base);
      if (isDark) {
        for (final cls in tajweed.classes) {
          page.styleTajweed(
            tajweed,
            classIndex: cls.index,
            color: _darkPalette[cls.color],
            ms: 0,
            layer: QvpLayer.base,
          );
        }
      } else {
        page.styleTajweed(tajweed, ms: 0, layer: QvpLayer.base);
      }
    });
    _state[page] = (true, isDark);
  }
}

import 'package:flutter/material.dart';

import '../../core/app_state.dart';
import 'ui_style.dart';

/// Builds and caches Material 3 [ThemeData] instances for each [AppTheme].
class AppThemeBuilder {
  AppThemeBuilder._();

  static final Map<AppTheme, ThemeData> _themeCache = {};

  static ThemeData themeFor(AppTheme theme, ThemeColors c, bool isDark) {
    return _themeCache.putIfAbsent(
      theme,
      () => ThemeData(
        useMaterial3: true,
        brightness: isDark ? Brightness.dark : Brightness.light,
        scaffoldBackgroundColor: c.bg,
        fontFamily: UiFont.display,
        fontFamilyFallback: UiFont.fallback,
        tooltipTheme: TooltipThemeData(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: isDark ? c.surfaceVariant : c.text,
            borderRadius: BorderRadius.circular(UiRadius.xs),
          ),
          textStyle: UiType.caption(
            isDark ? c.text : Colors.white,
            size: 12.5,
            weight: FontWeight.w500,
          ),
        ),
        hoverColor: c.primary.withValues(alpha: 0.05),
        focusColor: c.primary.withValues(alpha: 0.08),
        splashColor: c.primary.withValues(alpha: 0.10),
        highlightColor: c.primary.withValues(alpha: 0.08),
        textSelectionTheme: TextSelectionThemeData(
          cursorColor: c.primary,
          selectionColor: c.primary.withValues(alpha: 0.25),
          selectionHandleColor: c.primary,
        ),
        colorScheme: ColorScheme(
          brightness: isDark ? Brightness.dark : Brightness.light,
          primary: c.primary,
          onPrimary: c.onPrimary,
          secondary: c.primary,
          onSecondary: c.onPrimary,
          error: c.error,
          onError: Colors.white,
          surface: c.surface,
          onSurface: c.text,
          surfaceContainerHighest: c.surfaceHigh,
          outline: c.border,
          outlineVariant: c.border.withValues(alpha: 0.6),
          onSurfaceVariant: c.textSecondary,
        ),
        appBarTheme: AppBarTheme(
          backgroundColor: c.bg,
          foregroundColor: c.text,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          centerTitle: false,
          titleTextStyle: TextStyle(
            fontFamily: UiFont.display,
            fontFamilyFallback: UiFont.fallback,
            fontSize: 19,
            fontWeight: FontWeight.w600,
            color: c.text,
          ),
          iconTheme: IconThemeData(color: c.text),
        ),
        cardTheme: CardThemeData(
          color: c.surface,
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(UiRadius.lg),
            side: BorderSide(color: c.border, width: 1),
          ),
        ),
        dialogTheme: DialogThemeData(
          backgroundColor: c.surface,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(UiRadius.dialog),
          ),
        ),
        bottomSheetTheme: BottomSheetThemeData(
          backgroundColor: c.surface,
          modalBackgroundColor: c.surface,
          elevation: 0,
          modalElevation: 0,
          dragHandleColor: c.muted.withValues(alpha: 0.35),
          dragHandleSize: const Size(36, 4),
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(UiRadius.sheet)),
          ),
        ),
        dividerTheme: DividerThemeData(
          color: c.border.withValues(alpha: 0.7),
          thickness: 0.8,
          space: 1,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: c.surfaceHigh,
          hintStyle: TextStyle(
            fontFamily: UiFont.display,
            fontFamilyFallback: UiFont.fallback,
            fontSize: 13.5,
            fontWeight: FontWeight.w400,
            color: c.muted,
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(UiRadius.md),
            borderSide: BorderSide.none,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(UiRadius.md),
            borderSide: BorderSide.none,
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(UiRadius.md),
            borderSide: BorderSide(color: c.primary, width: 1.6),
          ),
          prefixIconColor: c.muted,
          suffixIconColor: c.muted,
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: c.primary,
            foregroundColor: c.onPrimary,
            elevation: 0,
            minimumSize: const Size(0, 50),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            textStyle: const TextStyle(
              fontFamily: UiFont.display,
              fontFamilyFallback: UiFont.fallback,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
            shape: UiRadius.buttonShape,
            backgroundBuilder: (context, states, child) =>
                states.contains(WidgetState.disabled)
                ? child ?? const SizedBox.shrink()
                : Ink(
                    decoration: ShapeDecoration(
                      shape: UiRadius.buttonShape,
                      gradient: UiFill.accent(c.primary),
                    ),
                    child: child,
                  ),
          ),
        ),
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            backgroundColor: c.primary,
            foregroundColor: c.onPrimary,
            elevation: 0,
            shadowColor: Colors.transparent,
            minimumSize: const Size(0, 50),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            textStyle: const TextStyle(
              fontFamily: UiFont.display,
              fontFamilyFallback: UiFont.fallback,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
            shape: UiRadius.buttonShape,
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(
            foregroundColor: c.primary,
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            textStyle: const TextStyle(
              fontFamily: UiFont.display,
              fontFamilyFallback: UiFont.fallback,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
            shape: UiRadius.buttonShape,
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: c.text,
            minimumSize: const Size(0, 50),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            side: BorderSide(color: c.border, width: 1),
            textStyle: const TextStyle(
              fontFamily: UiFont.display,
              fontFamilyFallback: UiFont.fallback,
              fontSize: 14.5,
              fontWeight: FontWeight.w600,
            ),
            shape: UiRadius.buttonShape,
          ),
        ),
        iconButtonTheme: IconButtonThemeData(
          style: IconButton.styleFrom(
            foregroundColor: c.textSecondary,
            highlightColor: c.primary.withValues(alpha: 0.10),
          ),
        ),
        chipTheme: ChipThemeData(
          backgroundColor: c.surfaceHigh,
          selectedColor: c.primary.withValues(alpha: 0.16),
          labelStyle: TextStyle(
            fontFamily: UiFont.display,
            fontFamilyFallback: UiFont.fallback,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: c.textSecondary,
          ),
          side: BorderSide.none,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          showCheckmark: false,
        ),
        snackBarTheme: SnackBarThemeData(
          behavior: SnackBarBehavior.floating,
          backgroundColor: isDark ? c.surfaceVariant : c.text,
          elevation: 0,
          contentTextStyle: TextStyle(
            fontFamily: UiFont.display,
            fontFamilyFallback: UiFont.fallback,
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: isDark ? c.text : Colors.white,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(UiRadius.md),
          ),
        ),
        progressIndicatorTheme: ProgressIndicatorThemeData(
          color: c.primary,
          linearTrackColor: c.primary.withValues(alpha: 0.14),
          circularTrackColor: c.primary.withValues(alpha: 0.14),
        ),
        switchTheme: SwitchThemeData(
          thumbColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? c.onPrimary
                : c.muted,
          ),
          trackColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? c.primary
                : c.surfaceVariant,
          ),
          trackOutlineColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? Colors.transparent
                : c.border,
          ),
        ),
        sliderTheme: SliderThemeData(
          activeTrackColor: c.primary,
          inactiveTrackColor: c.primary.withValues(alpha: 0.16),
          thumbColor: c.primary,
          overlayColor: c.primary.withValues(alpha: 0.14),
          trackHeight: 4,
        ),
        scrollbarTheme: ScrollbarThemeData(
          thumbColor: WidgetStateProperty.all(c.muted.withValues(alpha: 0.30)),
          radius: const Radius.circular(999),
          thickness: WidgetStateProperty.all(4),
        ),
        listTileTheme: ListTileThemeData(
          iconColor: c.textSecondary,
          textColor: c.text,
          titleTextStyle: TextStyle(
            fontFamily: UiFont.display,
            fontFamilyFallback: UiFont.fallback,
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: c.text,
          ),
          subtitleTextStyle: TextStyle(
            fontFamily: UiFont.display,
            fontFamilyFallback: UiFont.fallback,
            fontSize: 12.5,
            fontWeight: FontWeight.w400,
            color: c.muted,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(UiRadius.md),
          ),
        ),
        pageTransitionsTheme: const PageTransitionsTheme(
          builders: {
            TargetPlatform.android: SoftSlidePageTransitionsBuilder(),
            TargetPlatform.fuchsia: SoftSlidePageTransitionsBuilder(),
            TargetPlatform.linux: SoftSlidePageTransitionsBuilder(),
            TargetPlatform.windows: SoftSlidePageTransitionsBuilder(),
            TargetPlatform.macOS: SoftSlidePageTransitionsBuilder(),
            TargetPlatform.iOS: SoftSlidePageTransitionsBuilder(),
          },
        ),
      ),
    );
  }
}

/// Gentle fade + short slide used for all pushed routes, giving the app the
/// calm, native feel of WhatsApp / Google Meet instead of a harsh default.
class SoftSlidePageTransitionsBuilder extends PageTransitionsBuilder {
  const SoftSlidePageTransitionsBuilder();

  static final Animatable<double> _fadeCurve = CurveTween(
    curve: Curves.easeOutCubic,
  );
  static final Animatable<Offset> _slideLtr = Tween<Offset>(
    begin: const Offset(0.04, 0),
    end: Offset.zero,
  ).chain(CurveTween(curve: Curves.easeOutCubic));
  static final Animatable<Offset> _slideRtl = Tween<Offset>(
    begin: const Offset(-0.04, 0),
    end: Offset.zero,
  ).chain(CurveTween(curve: Curves.easeOutCubic));

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    return FadeTransition(
      opacity: animation.drive(_fadeCurve),
      child: SlideTransition(
        position: animation.drive(isRtl ? _slideRtl : _slideLtr),
        child: child,
      ),
    );
  }
}

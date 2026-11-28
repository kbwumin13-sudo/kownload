import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'liquid_glass.dart';

/// Cross-platform (Web / Windows / Linux / Android / iOS) Liquid Glass theme
/// synchronized with kownload's finalized macOS 26/27 V3 aesthetic.
class GopeedTheme {
  static ThemeData _build(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final p = LiquidPalette(dark: dark);
    final base = ThemeData(
      useMaterial3: false,
      brightness: brightness,
      colorScheme: ColorScheme.fromSeed(
        seedColor: p.accent,
        brightness: brightness,
      ).copyWith(
        primary: p.accent,
        secondary: p.accent,
        surface: p.canvasElevated,
        onSurface: p.text,
        error: p.danger,
      ),
    );

    final inputBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide(color: p.hairline, width: 0.7),
    );

    return base.copyWith(
      scaffoldBackgroundColor: p.canvas,
      canvasColor: p.canvasElevated,
      primaryColor: p.accent,
      dividerColor: p.hairline,
      hintColor: p.secondary,
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      hoverColor: p.hoverFill,
      cupertinoOverrideTheme: CupertinoThemeData(
        brightness: brightness,
        primaryColor: p.accent,
      ),
      textTheme: base.textTheme.copyWith(
        titleLarge:
            LiquidType.display(p.text).copyWith(fontWeight: FontWeight.w600),
        titleMedium: LiquidType.title(p.text),
        titleSmall: LiquidType.rowTitle(p.text),
        bodyLarge: TextStyle(fontSize: 13.5, height: 1.35, color: p.text),
        bodyMedium: TextStyle(fontSize: 13, height: 1.35, color: p.text),
        bodySmall: LiquidType.meta(p.secondary),
      ),
      appBarTheme: AppBarTheme(
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: Colors.transparent,
        foregroundColor: p.text,
        centerTitle: false,
        titleTextStyle: LiquidType.title(p.text).copyWith(fontSize: 15.5),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: p.cardGlass,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: p.hairline, width: 0.65),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.canvasElevated,
        elevation: 16,
        shadowColor: Colors.black.withValues(alpha: dark ? .42 : .12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: p.border, width: 0.65),
        ),
        titleTextStyle: LiquidType.title(p.text).copyWith(fontSize: 15.5),
        contentTextStyle: TextStyle(fontSize: 13, height: 1.45, color: p.text),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
            (states) => Colors.white),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return p.accent;
          return (dark ? Colors.white : Colors.black)
              .withValues(alpha: dark ? .18 : .14);
        }),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return p.accent;
          return Colors.transparent;
        }),
        side: BorderSide(color: p.tertiary, width: 1.2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
      inputDecorationTheme: InputDecorationTheme(
        isDense: true,
        filled: true,
        fillColor: p.field,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        border: inputBorder,
        enabledBorder: inputBorder,
        focusedBorder: inputBorder.copyWith(
          borderSide: BorderSide(color: p.accent, width: 1.35),
        ),
        labelStyle: TextStyle(fontSize: 12.5, color: p.secondary),
        hintStyle: TextStyle(fontSize: 12.5, color: p.tertiary),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: p.accent,
          foregroundColor: Colors.white,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: p.text,
          side: BorderSide(color: p.border, width: 0.7),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: p.accent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: p.accent,
        linearTrackColor: p.hairline,
      ),
    );
  }

  static final light = _build(Brightness.light);
  static final dark = _build(Brightness.dark);
}

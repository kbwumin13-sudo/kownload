import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'mac_widgets.dart';

ThemeData macTheme(Brightness brightness) {
  final c = MacColors(brightness == Brightness.dark);
  final base = ThemeData(
      brightness: brightness,
      useMaterial3: false,
      platform: TargetPlatform.macOS,
      fontFamily: '.AppleSystemUIFont',
      visualDensity: VisualDensity.standard,
      colorScheme:
          ColorScheme.fromSeed(seedColor: c.accent, brightness: brightness)
              .copyWith(
                  primary: c.accent,
                  secondary: c.accent,
                  surface: c.surface,
                  onSurface: c.text));
  final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(9),
      borderSide: BorderSide(color: c.border, width: .5));
  return base.copyWith(
    scaffoldBackgroundColor: Colors.transparent,
    primaryColor: c.accent,
    canvasColor: c.surface,
    dividerColor: c.border,
    textTheme: base.textTheme
        .copyWith(
            bodyMedium: TextStyle(
                fontFeatures: const [FontFeature.tabularFigures()],
                fontSize: 13,
                height: 1.3,
                letterSpacing: -0.05,
                color: c.text),
            bodyLarge: TextStyle(
                fontFeatures: const [FontFeature.tabularFigures()],
                fontSize: 13.5,
                height: 1.3,
                letterSpacing: -0.08,
                color: c.text),
            titleMedium: TextStyle(
                fontFeatures: const [FontFeature.tabularFigures()],
                fontSize: 14.5,
                letterSpacing: -0.18,
                fontWeight: FontWeight.w600,
                color: c.text),
            titleLarge: TextStyle(
                fontFeatures: const [FontFeature.tabularFigures()],
                fontSize: 18,
                letterSpacing: -0.35,
                fontWeight: FontWeight.w600,
                color: c.text),
            labelLarge: const TextStyle(
                fontFeatures: [FontFeature.tabularFigures()],
                fontSize: 12,
                letterSpacing: -0.05,
                fontWeight: FontWeight.w500))
        .apply(
            fontFamily: '.AppleSystemUIFont',
            bodyColor: c.text,
            displayColor: c.text),
    cupertinoOverrideTheme:
        CupertinoThemeData(brightness: brightness, primaryColor: c.accent),
    appBarTheme: AppBarTheme(
        elevation: 0,
        backgroundColor: c.background,
        foregroundColor: c.text,
        centerTitle: false,
        titleTextStyle: TextStyle(
            fontFeatures: const [FontFeature.tabularFigures()],
            fontSize: 14,
            letterSpacing: -0.15,
            fontWeight: FontWeight.w600,
            color: c.text),
        toolbarHeight: 46),
    iconTheme: IconThemeData(color: c.secondary, size: 16),
    iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
            minimumSize: const Size(28, 28), padding: const EdgeInsets.all(5))),
    inputDecorationTheme: InputDecorationTheme(
        isDense: true,
        filled: true,
        fillColor: c.field,
        contentPadding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
        border: border,
        enabledBorder: border,
        focusedBorder: border.copyWith(
            borderSide: BorderSide(color: c.accent, width: 1.5)),
        labelStyle: TextStyle(
            fontFeatures: const [FontFeature.tabularFigures()],
            fontSize: 12,
            color: c.secondary),
        hintStyle: TextStyle(
            fontFeatures: const [FontFeature.tabularFigures()],
            fontSize: 12,
            color: c.secondary)),
    dialogTheme: DialogThemeData(
        backgroundColor: c.surface,
        elevation: 16,
        shadowColor: Colors.black.withValues(alpha: c.dark ? .45 : .14),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: c.border, width: .5)),
        titleTextStyle: TextStyle(
            fontFeatures: const [FontFeature.tabularFigures()],
            fontSize: 16,
            letterSpacing: -0.25,
            fontWeight: FontWeight.w600,
            color: c.text),
        contentTextStyle: TextStyle(
            fontFeatures: const [FontFeature.tabularFigures()],
            fontSize: 13,
            height: 1.4,
            color: c.text)),
    cardTheme: CardThemeData(
        elevation: 0,
        color: c.surface,
        margin: const EdgeInsets.symmetric(vertical: 4),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(color: c.border, width: .5))),
    listTileTheme: ListTileThemeData(
        dense: true,
        minVerticalPadding: 8,
        iconColor: c.secondary,
        textColor: c.text,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 2)),
    textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
            foregroundColor: c.accent,
            textStyle: const TextStyle(
                fontFamily: '.AppleSystemUIFont',
                fontFeatures: [FontFeature.tabularFigures()],
                fontSize: 13),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(9)))),
    outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
            foregroundColor: c.text,
            minimumSize: const Size(28, 28),
            side: BorderSide(color: c.border, width: .5),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(9)))),
    elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
            backgroundColor: c.accent,
            foregroundColor: c.primaryText,
            elevation: 0,
            minimumSize: const Size(28, 28),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(9)))),
    tabBarTheme: TabBarThemeData(
        labelColor: c.accent,
        unselectedLabelColor: c.secondary,
        indicatorSize: TabBarIndicatorSize.label,
        labelStyle: const TextStyle(
            fontFeatures: [FontFeature.tabularFigures()],
            fontSize: 12,
            fontWeight: FontWeight.w500)),
    tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 500),
        decoration: BoxDecoration(
          color: (c.dark ? const Color(0xff2c2d32) : const Color(0xff1d1d1f))
              .withValues(alpha: .94),
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
              color: Colors.white.withValues(alpha: .12), width: 0.5),
        ),
        textStyle: const TextStyle(
            fontFeatures: [FontFeature.tabularFigures()],
            fontFamily: '.AppleSystemUIFont',
            fontSize: 11.5,
            color: Colors.white)),
    progressIndicatorTheme:
        ProgressIndicatorThemeData(color: c.accent, linearTrackColor: c.border),
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
  );
}

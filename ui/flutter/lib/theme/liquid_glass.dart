import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../macos/mac_appearance.dart';
import 'apple_motion.dart';

/// Shared macOS 26/27 Liquid Glass design tokens used across macOS, Web,
/// Windows, Linux, and mobile surfaces — aligned with the finalized V3
/// desktop aesthetic (miji-level translucency + Apple minimalism).
class LiquidPalette {
  final bool dark;
  final bool highContrast;
  final bool reduceTransparency;

  const LiquidPalette({
    required this.dark,
    this.highContrast = false,
    this.reduceTransparency = false,
  });

  static LiquidPalette of(
    BuildContext context, {
    bool reduceTransparency = false,
  }) {
    final theme = Theme.of(context);
    final mq = MediaQuery.maybeOf(context);
    return LiquidPalette(
      dark: theme.brightness == Brightness.dark,
      highContrast: mq?.highContrast ?? false,
      reduceTransparency:
          reduceTransparency || MacAppearance.state.value.reduceTransparency,
    );
  }

  /// Primary Apple system blue / semantic accents.
  Color get accent => dark ? const Color(0xFF0A84FF) : const Color(0xFF007AFF);
  Color get accentSoft => accent.withValues(alpha: dark ? .20 : .10);
  Color get success => dark ? const Color(0xFF26B67C) : const Color(0xFF14835C);
  Color get warning => dark ? const Color(0xFFFFB340) : const Color(0xFFD98200);
  Color get danger => dark ? const Color(0xFFFF453A) : const Color(0xFFD92D20);
  Color get indigo => dark ? const Color(0xFF5E5CE6) : const Color(0xFF5856D6);
  Color get teal => dark ? const Color(0xFF40C8E0) : const Color(0xFF32ADE6);

  /// Clean, airy V3 canvas & sheer layered material surfaces.
  Color get canvas => dark ? const Color(0xFF121316) : const Color(0xFFF5F6F8);
  Color get canvasElevated =>
      dark ? const Color(0xFF1B1C20) : const Color(0xFFFFFFFF);

  Color get solid => dark ? const Color(0xff1b1c20) : const Color(0xfff5f5f7);
  Color get surface => reduceTransparency
      ? solid
      : Colors.white.withValues(alpha: dark ? .052 : .64);
  Color get cardGlass => reduceTransparency
      ? solid
      : (dark ? const Color(0xff1e222c) : Colors.white)
          .withValues(alpha: dark ? .72 : .78);
  Color get glassFill => reduceTransparency
      ? solid
      : (dark ? const Color(0xff161920) : const Color(0xfffafcff))
          .withValues(alpha: dark ? .58 : .66);

  Color get field => dark
      ? Colors.white.withValues(alpha: .055)
      : Colors.black.withValues(alpha: .035);

  Color get hoverFill => dark
      ? Colors.white.withValues(alpha: .065)
      : Colors.black.withValues(alpha: .042);

  Color get glassHighlight => dark
      ? Colors.white.withValues(alpha: highContrast ? .32 : .13)
      : Colors.white.withValues(alpha: highContrast ? .95 : .82);

  Color get border => (dark ? Colors.white : Colors.black)
      .withValues(alpha: highContrast ? .34 : (dark ? .10 : .075));
  Color get subtleBorder => (dark ? Colors.white : Colors.black)
      .withValues(alpha: highContrast ? .26 : (dark ? .08 : .055));
  Color get hairline => (dark ? Colors.white : Colors.black)
      .withValues(alpha: highContrast ? .28 : (dark ? .09 : .065));

  Color get text => dark ? const Color(0xFFF3F4F6) : const Color(0xFF1C1C1E);
  Color get secondary =>
      dark ? const Color(0xFF9EA2AC) : const Color(0xFF5D606A);
  Color get tertiary =>
      dark ? const Color(0xFF6E727D) : const Color(0xFF8C909B);
}

/// Optical-size typography helpers following Apple's UI Typography guidelines.
class LiquidType {
  const LiquidType._();

  static TextStyle display(Color color, {String? fontFamily}) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 20,
        height: 1.2,
        letterSpacing: -0.35,
        fontWeight: FontWeight.w600,
        color: color,
      );

  static TextStyle title(Color color, {String? fontFamily}) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 15,
        height: 1.25,
        letterSpacing: -0.2,
        fontWeight: FontWeight.w600,
        color: color,
      );

  static TextStyle sectionLabel(Color color, {String? fontFamily}) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 11.5,
        height: 1.3,
        letterSpacing: 0.05,
        fontWeight: FontWeight.w500,
        color: color,
      );

  static TextStyle rowTitle(Color color, {String? fontFamily}) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 13.5,
        height: 1.25,
        letterSpacing: -0.1,
        fontWeight: FontWeight.w500,
        color: color,
      );

  static TextStyle meta(Color color, {String? fontFamily}) => TextStyle(
        fontFamily: fontFamily,
        fontSize: 11.5,
        height: 1.35,
        letterSpacing: 0.02,
        fontWeight: FontWeight.w400,
        color: color,
      );

  static TextStyle numeric(
    Color color, {
    double size = 11.5,
    String? fontFamily,
    FontWeight weight = FontWeight.w400,
  }) =>
      TextStyle(
        fontFamily: fontFamily,
        fontSize: size,
        height: 1.25,
        letterSpacing: 0.02,
        fontWeight: weight,
        color: color,
        fontFeatures: const [FontFeature.tabularFigures()],
      );
}

/// Subtle, restrained atmospheric canvas behind cross-platform Liquid Glass
/// sidebars, bars, and grouped surfaces so translucency reads softly without
/// visual noise.
class LiquidCanvasBackdrop extends StatelessWidget {
  final Widget child;
  const LiquidCanvasBackdrop({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final p = LiquidPalette.of(context);
    final glow = p.dark
        ? Color.alphaBlend(
            const Color(0xFF25324D).withValues(alpha: .22), p.canvas)
        : Color.alphaBlend(
            const Color(0xFFDFE9FA).withValues(alpha: .42), p.canvas);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: const Alignment(-0.85, -0.95),
          radius: 1.35,
          colors: [glow, p.canvas],
        ),
      ),
      child: child,
    );
  }
}

/// Cross-platform Liquid Glass container.
///
/// On Web/Windows/Linux/Mobile, applies a real [BackdropFilter] blur when
/// [blurSigma] > 0 and transparency is allowed. Inside macOS native glass
/// windows, pass [blurSigma] = 0 so specular refraction borders & subtle
/// translucency layer cleanly over AppKit's NSGlassEffectView without double-blur.
class LiquidGlassBox extends StatelessWidget {
  final Widget child;
  final double radius;
  final double blurSigma;
  final EdgeInsetsGeometry? padding;
  final Color? fill;
  final Color? borderColor;
  final bool elevated;
  final bool reduceTransparency;

  const LiquidGlassBox({
    super.key,
    required this.child,
    this.radius = 14,
    this.blurSigma = 22,
    this.padding,
    this.fill,
    this.borderColor,
    this.elevated = false,
    this.reduceTransparency = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = LiquidPalette.of(context, reduceTransparency: reduceTransparency);
    final useBlur = !p.reduceTransparency && blurSigma > 0;
    final tint = p.reduceTransparency
        ? p.solid
        : fill ?? (elevated ? p.cardGlass : p.glassFill);
    final decoration = BoxDecoration(
      borderRadius: BorderRadius.circular(radius),
      color: tint,
      border: Border.all(
        color: borderColor ?? (p.dark ? p.border : p.glassHighlight),
        width: 0.5,
      ),
      boxShadow: elevated
          ? [
              BoxShadow(
                color: Colors.black.withValues(alpha: p.dark ? .28 : .06),
                blurRadius: 20,
                spreadRadius: -4,
                offset: const Offset(0, 8),
              ),
              BoxShadow(
                color: Colors.black.withValues(alpha: p.dark ? .12 : .03),
                blurRadius: 4,
                offset: const Offset(0, 1.5),
              ),
            ]
          : null,
    );

    Widget box = Container(
      padding: padding,
      decoration: decoration,
      foregroundDecoration: glassRim(radius, p.dark),
      child: child,
    );

    if (useBlur) {
      box = ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
          child: box,
        ),
      );
    }

    return box;
  }
}

/// Quiet, unboxed Apple-style file icon for Web / Windows / Linux / Mobile.
/// Matches the calm silhouette of macOS Finder icons without boxed badges.
class LiquidFileGlyph extends StatelessWidget {
  final String name;
  final bool isFolder;
  final bool isBitTorrent;
  final double size;
  final Color? color;

  const LiquidFileGlyph({
    super.key,
    required this.name,
    this.isFolder = false,
    this.isBitTorrent = false,
    this.size = 28,
    this.color,
  });

  static String _ext(String name) {
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return '';
    final ext = name.substring(dot + 1).toLowerCase();
    return ext.length <= 8 ? ext : '';
  }

  @override
  Widget build(BuildContext context) {
    final p = LiquidPalette.of(context);
    final ext = _ext(name);

    IconData icon;
    Color defaultTint;

    if (isFolder) {
      icon = CupertinoIcons.folder_fill;
      defaultTint = p.dark ? const Color(0xFF5AC8FA) : const Color(0xFF3DA6F5);
    } else if (isBitTorrent || ext == 'torrent') {
      icon = CupertinoIcons.arrow_2_circlepath_circle;
      defaultTint = p.secondary;
    } else if (const {'zip', 'rar', '7z', 'tar', 'gz', 'bz2', 'xz', 'zst'}
        .contains(ext)) {
      icon = CupertinoIcons.archivebox;
      defaultTint = p.secondary;
    } else if (const {
      'dmg',
      'iso',
      'img',
      'pkg',
      'exe',
      'msi',
      'deb',
      'rpm',
      'apk',
      'ipa'
    }.contains(ext)) {
      icon = CupertinoIcons.cube_box;
      defaultTint = p.secondary;
    } else if (const {'mp4', 'mkv', 'mov', 'avi', 'webm', 'flv', 'wmv', 'm4v'}
        .contains(ext)) {
      icon = CupertinoIcons.play_rectangle;
      defaultTint = p.secondary;
    } else if (const {'mp3', 'flac', 'wav', 'aac', 'm4a', 'ogg', 'wma'}
        .contains(ext)) {
      icon = CupertinoIcons.music_note_2;
      defaultTint = p.secondary;
    } else if (const {
      'jpg',
      'jpeg',
      'png',
      'gif',
      'webp',
      'svg',
      'heic',
      'bmp',
      'tiff'
    }.contains(ext)) {
      icon = CupertinoIcons.photo;
      defaultTint = p.secondary;
    } else if (const {
      'pdf',
      'doc',
      'docx',
      'txt',
      'md',
      'rtf',
      'csv',
      'xls',
      'xlsx',
      'ppt',
      'pptx'
    }.contains(ext)) {
      icon = CupertinoIcons.doc_text;
      defaultTint = p.secondary;
    } else {
      icon = CupertinoIcons.doc;
      defaultTint = p.secondary;
    }

    return SizedBox(
      width: size,
      height: size,
      child: Center(
        child: Icon(
          icon,
          size: size * 0.82,
          color: color ?? defaultTint,
        ),
      ),
    );
  }
}

/// Restrained Apple-style capsule button matching macOS V3's `MacButton`.
class LiquidPillButton extends StatelessWidget {
  final Widget child;
  final VoidCallback? onPressed;
  final bool primary;
  final double height;
  final EdgeInsetsGeometry? padding;
  final IconData? icon;

  const LiquidPillButton({
    super.key,
    required this.child,
    required this.onPressed,
    this.primary = false,
    this.height = 30,
    this.padding,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final p = LiquidPalette.of(context);
    final enabled = onPressed != null;
    final fg = primary ? Colors.white : (enabled ? p.text : p.tertiary);
    final bg = primary
        ? (enabled ? p.accent : p.accent.withValues(alpha: .42))
        : (p.dark
            ? Colors.white.withValues(alpha: .075)
            : Colors.black.withValues(alpha: .048));
    final border = primary ? Colors.white.withValues(alpha: .16) : p.hairline;

    return ApplePressable(
      radius: 999,
      pressedScale: 0.96,
      onPressed: onPressed,
      hoverColor: primary ? Colors.white.withValues(alpha: .08) : p.hoverFill,
      child: Container(
        height: height,
        padding: padding ?? const EdgeInsets.symmetric(horizontal: 13),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: border, width: 0.6),
        ),
        child: DefaultTextStyle.merge(
          style: TextStyle(
            fontSize: 12.5,
            height: 1.15,
            letterSpacing: -0.05,
            fontWeight: primary ? FontWeight.w500 : FontWeight.w500,
            color: fg,
          ),
          child: IconTheme.merge(
            data: IconThemeData(size: 13.5, color: fg),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon),
                  const SizedBox(width: 5),
                ],
                child,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Quiet empty state aligned with V3 macOS minimalism (unboxed glyph, calm copy).
class LiquidEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;

  const LiquidEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final p = LiquidPalette.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 28, color: p.tertiary),
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style: LiquidType.rowTitle(p.text).copyWith(fontSize: 14),
            ),
            if (message != null && message!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                message!,
                textAlign: TextAlign.center,
                style: LiquidType.meta(p.secondary),
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: 14),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

/// Soft Liquid Glass icon badge kept for backward compatibility.
class LiquidIconBadge extends StatelessWidget {
  final Widget icon;
  final Color tint;
  final double size;
  final double radius;
  final bool inverted;

  const LiquidIconBadge({
    super.key,
    required this.icon,
    required this.tint,
    this.size = 36,
    this.radius = 10,
    this.inverted = false,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: inverted
              ? [
                  Colors.white.withValues(alpha: .26),
                  Colors.white.withValues(alpha: .14),
                ]
              : [
                  tint.withValues(alpha: dark ? .24 : .15),
                  tint.withValues(alpha: dark ? .12 : .07),
                ],
        ),
        border: Border.all(
          color: inverted
              ? Colors.white.withValues(alpha: .32)
              : tint.withValues(alpha: dark ? .30 : .20),
          width: 0.6,
        ),
      ),
      child: icon,
    );
  }
}

/// Compact macOS-style keyboard shortcut keycap pill kept for compatibility.
class LiquidKeycap extends StatelessWidget {
  final String label;
  final bool dark;

  const LiquidKeycap(this.label, {super.key, required this.dark});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
      decoration: BoxDecoration(
        color: (dark ? Colors.white : Colors.black)
            .withValues(alpha: dark ? .09 : .055),
        borderRadius: BorderRadius.circular(5),
        border: Border.all(
          color: (dark ? Colors.white : Colors.black)
              .withValues(alpha: dark ? .14 : .08),
          width: 0.5,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontFamily: '.AppleSystemUIFont',
          fontSize: 10.5,
          height: 1.2,
          fontWeight: FontWeight.w500,
          color: dark ? const Color(0xFFB4B6C0) : const Color(0xFF565963),
        ),
      ),
    );
  }
}

/// Inner highlight confined to the upper edge of a glass surface.
BoxDecoration glassRim(double radius, bool dark) => BoxDecoration(
      borderRadius: BorderRadius.circular(radius),
      gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withValues(alpha: dark ? .24 : .92),
            const Color(0x00ffffff)
          ],
          stops: const [0, 1],
          transform: const _TopEdge()),
    );

class _TopEdge extends GradientTransform {
  const _TopEdge();
  @override
  Matrix4 transform(Rect bounds, {TextDirection? textDirection}) =>
      Matrix4.diagonal3Values(
          1, 1 / (bounds.height < 1 ? 1 : bounds.height), 1);
}

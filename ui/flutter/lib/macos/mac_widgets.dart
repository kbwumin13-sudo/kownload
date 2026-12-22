import 'dart:async';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../theme/apple_motion.dart';
import '../theme/liquid_glass.dart';
import 'mac_appearance.dart';
import 'mac_glass.dart';

class MacColors {
  final bool dark;
  final bool highContrast;
  const MacColors(this.dark, {this.highContrast = false});
  static MacColors of(BuildContext context) =>
      MacColors(Theme.of(context).brightness == Brightness.dark,
          highContrast: MediaQuery.maybeOf(context)?.highContrast ?? false);

  bool get reduceTransparency => MacAppearance.state.value.reduceTransparency;

  LiquidPalette get palette => LiquidPalette(
      dark: dark,
      highContrast: highContrast,
      reduceTransparency: reduceTransparency);
  Color get background => palette.solid;
  Color get surface => dark ? const Color(0xff1e2026) : Colors.white;
  Color get cardGlass => palette.cardGlass;
  Color get inspectorSurface => palette.cardGlass;
  Color get surfaceGlass => palette.surface;
  Color get sidebar => dark ? const Color(0xff1a1b1e) : const Color(0xffeceef2);
  Color get text => dark ? const Color(0xfff3f3f6) : const Color(0xff1d1d1f);
  Color get secondary =>
      dark ? const Color(0xffa7a8b2) : const Color(0xff52535a);
  Color get border => (dark ? Colors.white : Colors.black)
      .withValues(alpha: highContrast ? .34 : (dark ? .10 : .085));
  Color get hairline => (dark ? Colors.white : Colors.black)
      .withValues(alpha: highContrast ? .30 : (dark ? .095 : .08));
  Color get specular => dark
      ? Colors.white.withValues(alpha: highContrast ? .34 : .16)
      : Colors.white.withValues(alpha: highContrast ? .92 : .54);
  Color get hoverFill =>
      (dark ? Colors.white : Colors.black).withValues(alpha: dark ? .07 : .05);
  Color get accent => palette.accent;
  Color get success => palette.success;
  Color get warning => palette.warning;
  Color get danger => palette.danger;
  Color get primaryFill => accent;
  Color get primaryText => Colors.white;
  Color get selection => accent.withValues(alpha: dark ? .20 : .10);

  /// Sheer tint layered over AppKit's native `NSGlassEffectView` so the
  /// underlying desktop refracts cleanly like Spotlight / Miji.
  Color get panelTint => palette.glassFill;
  Color get separator => hairline;
  Color get field => (dark ? Colors.white : Colors.black)
      .withValues(alpha: highContrast ? .11 : (dark ? .06 : .045));
}

class MacToolbar extends StatelessWidget {
  final String title;
  final List<Widget> actions;
  final Widget? leading;
  final Widget? bottom;
  final double height;
  const MacToolbar(
      {super.key,
      required this.title,
      this.actions = const [],
      this.leading,
      this.bottom,
      this.height = MacMetrics.toolbarHeight});
  @override
  Widget build(BuildContext context) {
    final c = MacColors.of(context);
    return Container(
        decoration: BoxDecoration(
            color: Colors.transparent,
            border: Border(bottom: BorderSide(color: c.border, width: .5))),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
              height: height,
              child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Row(children: [
                    if (leading != null) ...[
                      leading!,
                      const SizedBox(width: 8)
                    ],
                    Expanded(
                        child: title.isEmpty
                            ? const SizedBox.shrink()
                            : Text(title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 13.5,
                                    letterSpacing: -0.1,
                                    fontWeight: FontWeight.w600,
                                    color: c.text))),
                    ...actions.expand((w) => [const SizedBox(width: 8), w]),
                  ]))),
          if (bottom != null)
            Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: bottom!),
        ]));
  }
}

class MacPage extends StatelessWidget {
  final String title;
  final Widget child;
  final List<Widget> actions;
  final Widget? leading;
  final Widget? bottom;
  final double headerHeight;
  const MacPage(
      {super.key,
      required this.title,
      required this.child,
      this.actions = const [],
      this.leading,
      this.bottom,
      this.headerHeight = MacMetrics.toolbarHeight});
  @override
  Widget build(BuildContext context) => Material(
      color: Colors.transparent,
      child: Column(children: [
        MacToolbar(
            title: title,
            actions: actions,
            leading: leading,
            bottom: bottom,
            height: headerHeight),
        Expanded(child: child)
      ]));
}

/// Liquid Glass button with immediate pointer-down scale depression, subtle
/// specular rim, and spring release.
class MacButton extends StatefulWidget {
  final Widget child;
  final VoidCallback? onPressed;
  final bool primary;
  final IconData? icon;
  final bool pill;
  final double height;
  const MacButton(
      {super.key,
      required this.child,
      this.onPressed,
      this.primary = false,
      this.icon,
      this.pill = false,
      this.height = MacMetrics.controlHeight});
  @override
  State<MacButton> createState() => _MacButtonState();
}

class _MacButtonState extends State<MacButton> {
  bool hover = false;
  bool focused = false;
  bool pressed = false;

  @override
  Widget build(BuildContext context) {
    final c = MacColors.of(context);
    final reduced = AppleMotion.reduced(context);
    final foreground = widget.primary ? c.primaryText : c.text;
    final enabled = widget.onPressed != null;
    final radius = widget.pill ? 999.0 : MacMetrics.controlRadius;

    final baseFill = widget.primary && enabled
        ? c.primaryFill
        : enabled
            ? c.cardGlass
            : c.field;
    final resolvedFill = !enabled
        ? baseFill
        : pressed
            ? Color.alphaBlend(
                (widget.primary ? Colors.black : c.text)
                    .withValues(alpha: widget.primary ? .12 : .08),
                baseFill)
            : hover
                ? Color.alphaBlend(
                    (widget.primary ? Colors.white : c.text)
                        .withValues(alpha: widget.primary ? .10 : .045),
                    baseFill)
                : baseFill;

    Widget button = SizedBox(
      height: widget.height,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => hover = true),
        onExit: (_) => setState(() {
          hover = false;
          pressed = false;
        }),
        child: Listener(
          onPointerDown: enabled ? (_) => setState(() => pressed = true) : null,
          onPointerUp: enabled ? (_) => setState(() => pressed = false) : null,
          onPointerCancel:
              enabled ? (_) => setState(() => pressed = false) : null,
          child: AnimatedContainer(
            duration: pressed
                ? AppleMotion.instant
                : AppleMotion.duration(context, AppleMotion.fast),
            curve: AppleMotion.snappy,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(radius),
              gradient: widget.primary && enabled
                  ? LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color.alphaBlend(
                            Colors.white.withValues(alpha: pressed ? .04 : .14),
                            resolvedFill),
                        resolvedFill,
                      ],
                    )
                  : null,
              color: widget.primary && enabled ? null : resolvedFill,
              border: Border.all(
                color: focused
                    ? c.accent
                    : widget.primary && enabled
                        ? Colors.white.withValues(alpha: .20)
                        : (hover && enabled ? c.specular : c.border),
                width: focused ? 1.5 : .5,
              ),
              boxShadow: enabled
                  ? [
                      BoxShadow(
                        color: (widget.primary ? c.accent : Colors.black)
                            .withValues(
                                alpha: widget.primary
                                    ? (pressed ? .16 : .24)
                                    : (c.dark ? .14 : .045)),
                        blurRadius: widget.primary ? (hover ? 10 : 7) : 3,
                        offset: Offset(0, widget.primary ? 2 : 1),
                      ),
                    ]
                  : null,
            ),
            child: TextButton(
              onPressed: widget.onPressed,
              onFocusChange: (value) => setState(() => focused = value),
              style: TextButton.styleFrom(
                foregroundColor: foreground,
                disabledForegroundColor: c.secondary.withValues(alpha: .42),
                backgroundColor: Colors.transparent,
                shadowColor: Colors.transparent,
                minimumSize: Size(28, widget.height),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                padding:
                    EdgeInsets.symmetric(horizontal: widget.pill ? 14 : 11),
                textStyle: const TextStyle(
                    fontFamily: '.AppleSystemUIFont',
                    fontSize: 12,
                    letterSpacing: -0.05,
                    height: 1.15),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(radius)),
              ),
              child: DefaultTextStyle.merge(
                style: TextStyle(
                    fontFamily: '.AppleSystemUIFont',
                    fontSize: 12,
                    height: 1.15,
                    letterSpacing: -0.05,
                    fontWeight: FontWeight.w500,
                    color: enabled
                        ? foreground
                        : c.secondary.withValues(alpha: .42)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (widget.icon != null) ...[
                    Icon(widget.icon,
                        size: 13.5,
                        color: enabled
                            ? foreground
                            : c.secondary.withValues(alpha: .42)),
                    const SizedBox(width: 5),
                  ],
                  widget.child,
                ]),
              ),
            ),
          ),
        ),
      ),
    );

    if (!reduced) {
      button = AnimatedScale(
        scale: (enabled && pressed) ? 0.965 : 1.0,
        duration: pressed ? AppleMotion.instant : AppleMotion.fast,
        curve: pressed ? Curves.easeOutCubic : AppleMotion.snappy,
        child: button,
      );
    }
    // Scale the artwork inside a stable, accessible control footprint.
    return SizedBox(height: widget.height, child: button);
  }
}

/// Compact popup appearance shared with native forms. Selection remains owned
/// by the caller, including browser/profile identities.
class MacPopupField<T> extends StatelessWidget {
  final T? value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?>? onChanged;
  final String hint;
  const MacPopupField(
      {super.key,
      this.value,
      required this.items,
      this.onChanged,
      this.hint = '请选择'});
  @override
  Widget build(BuildContext context) {
    final c = MacColors.of(context);
    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
          color: c.field,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: c.border, width: c.highContrast ? 1 : .6)),
      child: DropdownButtonHideUnderline(
          child: DropdownButton<T>(
        value: value,
        items: items,
        onChanged: onChanged,
        isExpanded: true,
        isDense: true,
        borderRadius: BorderRadius.circular(10),
        hint: Text(hint, style: TextStyle(color: c.secondary, fontSize: 13)),
        icon: Icon(CupertinoIcons.chevron_up_chevron_down,
            size: 11, color: c.secondary),
        style: TextStyle(
            fontFamily: '.AppleSystemUIFont',
            fontSize: 13,
            fontWeight: FontWeight.w400,
            height: 1.15,
            color: c.text),
      )),
    );
  }
}

class MacSearchField extends StatefulWidget {
  final TextEditingController controller;
  final String hint;
  final ValueChanged<String>? onChanged;
  final FocusNode? focusNode;
  final bool prominent;
  const MacSearchField(
      {super.key,
      required this.controller,
      this.hint = '搜索',
      this.onChanged,
      this.focusNode,
      this.prominent = false});

  @override
  State<MacSearchField> createState() => _MacSearchFieldState();
}

class _MacSearchFieldState extends State<MacSearchField> {
  FocusNode? _ownedFocus;
  bool _focused = false;

  FocusNode get _focus => widget.focusNode ?? (_ownedFocus ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChange);
    _focused = _focus.hasFocus;
  }

  @override
  void didUpdateWidget(covariant MacSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _ownedFocus)?.removeListener(_onFocusChange);
      _focus.addListener(_onFocusChange);
      _focused = _focus.hasFocus;
    }
  }

  void _onFocusChange() {
    if (mounted && _focused != _focus.hasFocus) {
      setState(() => _focused = _focus.hasFocus);
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChange);
    _ownedFocus?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = MacColors.of(context);
    final prominent = widget.prominent;
    return AnimatedContainer(
      duration: AppleMotion.duration(context, AppleMotion.fast),
      curve: AppleMotion.snappy,
      height: prominent ? 34 : MacMetrics.controlHeight,
      decoration: BoxDecoration(
        color: prominent ? (_focused ? c.cardGlass : c.field) : c.cardGlass,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: _focused ? c.accent.withValues(alpha: .65) : c.border,
          width: _focused ? 1.1 : .6,
        ),
      ),
      child: CupertinoTextField(
        controller: widget.controller,
        focusNode: _focus,
        onChanged: widget.onChanged,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        prefix: Padding(
            padding: const EdgeInsets.only(left: 11),
            child: MacSymbol('magnifyingglass',
                fallback: CupertinoIcons.search,
                size: prominent ? 14.5 : 13,
                weight: 'regular',
                color: _focused ? c.accent : c.secondary)),
        placeholder: widget.hint,
        placeholderStyle: TextStyle(
            fontFamily: '.AppleSystemUIFont',
            fontSize: prominent ? 13.5 : 12.5,
            letterSpacing: -0.1,
            fontWeight: FontWeight.w400,
            color: c.secondary),
        style: TextStyle(
            fontFamily: '.AppleSystemUIFont',
            fontSize: prominent ? 13.5 : 12.5,
            letterSpacing: -0.1,
            fontWeight: FontWeight.w400,
            color: c.text),
        cursorColor: c.accent,
        decoration: const BoxDecoration(color: Colors.transparent),
        clearButtonMode: OverlayVisibilityMode.editing,
      ),
    );
  }
}

class MacEmptyState extends StatelessWidget {
  final IconData icon;
  final String? symbol;
  final String title;
  final String? message;
  final Widget? action;
  const MacEmptyState(
      {super.key,
      required this.icon,
      this.symbol,
      required this.title,
      this.message,
      this.action});
  @override
  Widget build(BuildContext context) {
    final c = MacColors.of(context);
    return Center(
        child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              MacSymbol(symbol ?? _symbolForIcon(icon),
                  fallback: icon,
                  size: 28,
                  weight: 'light',
                  color: c.secondary.withValues(alpha: .55)),
              const SizedBox(height: 12),
              Text(title,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 14,
                      letterSpacing: -0.15,
                      fontWeight: FontWeight.w600,
                      color: c.text)),
              if (message != null) ...[
                const SizedBox(height: 5),
                Text(message!,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 12, color: c.secondary, height: 1.45))
              ],
              if (action != null) ...[const SizedBox(height: 16), action!],
            ])));
  }

  static String _symbolForIcon(IconData icon) {
    if (icon == CupertinoIcons.search) return 'magnifyingglass';
    if (icon == CupertinoIcons.exclamationmark_circle ||
        icon == Icons.error_outline) {
      return 'exclamationmark.triangle';
    }
    if (icon == CupertinoIcons.square_stack ||
        icon == CupertinoIcons.square_stack_3d_up) {
      return 'puzzlepiece.extension';
    }
    return 'tray.and.arrow.down';
  }
}

class MacHoldDelete extends StatefulWidget {
  final Future<void> Function() onConfirm;
  const MacHoldDelete({super.key, required this.onConfirm});
  @override
  State<MacHoldDelete> createState() => _MacHoldDeleteState();
}

class _MacHoldDeleteState extends State<MacHoldDelete>
    with SingleTickerProviderStateMixin {
  late final AnimationController progress = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 950),
      animationBehavior: AnimationBehavior.preserve,
      reverseDuration: AppleMotion.fast);
  bool busy = false;
  int? pointer;
  Timer? deadline;
  void _cancel() {
    if (busy) return;
    pointer = null;
    deadline?.cancel();
    deadline = null;
    progress.reverse();
  }

  void _start() {
    if (busy || deadline != null) return;
    progress.forward(from: 0);
    deadline = Timer(progress.duration!, _confirm);
  }

  Future<void> _confirm() async {
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
    busy = true;
    try {
      await widget.onConfirm();
    } finally {
      if (mounted) {
        busy = false;
        _cancel();
      }
    }
  }

  @override
  void dispose() {
    deadline?.cancel();
    progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final danger = MacColors.of(context).danger;
    return Focus(
        onFocusChange: (focused) {
          if (!focused) _cancel();
        },
        onKeyEvent: (_, event) {
          if (event.logicalKey != LogicalKeyboardKey.space) {
            return KeyEventResult.ignored;
          }
          if (event is KeyDownEvent) _start();
          if (event is KeyUpEvent) _cancel();
          return KeyEventResult.handled;
        },
        child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onExit: (_) => _cancel(),
            child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (e) {
                  if (e.buttons == 1 && pointer == null) {
                    pointer = e.pointer;
                    _start();
                  }
                },
                onPointerUp: (e) {
                  if (pointer == e.pointer) _cancel();
                },
                onPointerCancel: (_) => _cancel(),
                child: ClipRRect(
                    borderRadius: BorderRadius.circular(9),
                    child: SizedBox(
                        width: 118,
                        height: 32,
                        child: Stack(fit: StackFit.expand, children: [
                          ColoredBox(color: danger.withValues(alpha: .08)),
                          Align(
                              alignment: Alignment.centerLeft,
                              child: SizeTransition(
                                  axis: Axis.horizontal,
                                  sizeFactor: progress,
                                  child: SizedBox(
                                      width: 118,
                                      height: 32,
                                      child: ColoredBox(
                                          color:
                                              danger.withValues(alpha: .28))))),
                          Center(
                              child: Text('按住删除',
                                  style: TextStyle(
                                      color: danger,
                                      fontWeight: FontWeight.w600))),
                        ]))))));
  }
}

OverlayEntry? _feedback;
Timer? _feedbackDismiss;
void macHud(BuildContext context, String message) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  final c = MacColors.of(context);
  _feedbackDismiss?.cancel();
  _feedback?.remove();
  _feedback = OverlayEntry(
      builder: (context) => Positioned(
          bottom: 24,
          left: 16,
          right: 16,
          child: IgnorePointer(
              child: Center(
                  child: TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0, end: 1),
                      duration: AppleMotion.fast,
                      builder: (_, value, child) =>
                          Opacity(opacity: value, child: child),
                      child: Material(
                          color: Colors.transparent,
                          child: LiquidGlassBox(
                              radius: 999,
                              fill: c.cardGlass,
                              elevated: true,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 9),
                              child: Text(message,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      color: c.text, fontSize: 12)))))))));
  overlay.insert(_feedback!);
  _feedbackDismiss = Timer(const Duration(milliseconds: 1450), () {
    _feedback?.remove();
    _feedback = null;
  });
}

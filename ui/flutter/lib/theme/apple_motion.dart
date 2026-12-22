import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

/// Apple WWDC Fluid Interfaces motion tokens and physics primitives.
///
/// Mirrors Apple's designer-friendly (dampingRatio, response) spring model,
/// uses real interruptible [SpringSimulation] controllers where retargeting
/// matters, and degrades cleanly to short cross-fades under Reduce Motion.
class AppleMotion {
  const AppleMotion._();

  static const Duration instant = Duration(milliseconds: 85);
  static const Duration fast = Duration(milliseconds: 180);
  static const Duration medium = Duration(milliseconds: 280);
  static const Duration slow = Duration(milliseconds: 360);

  /// Smooth deceleration matching Apple's critically damped UI settles.
  static const Curve easeOut = Cubic(0.22, 1.0, 0.36, 1.0);

  /// Responsive curve for interactive toggles, pills, and press release.
  static const Curve snappy = Cubic(0.20, 0.90, 0.30, 1.0);

  /// Gentle overshoot reserved for completion confirmation & drop highlights.
  static const Curve gentleBounce = Cubic(0.34, 1.32, 0.64, 1.0);

  static const Tolerance springTolerance = Tolerance(
    distance: 0.001,
    velocity: 0.001,
  );

  /// Converts Apple's (dampingRatio, response) pair into a Flutter SpringDescription.
  static SpringDescription spring({
    double dampingRatio = 1.0,
    double response = 0.32,
  }) {
    final stiffness = math.pow(2 * math.pi / response, 2).toDouble();
    final damping = 4 * math.pi * dampingRatio / response;
    return SpringDescription(mass: 1.0, stiffness: stiffness, damping: damping);
  }

  /// Critically damped default spring (no overshoot, graceful settle).
  static final SpringDescription smoothSpring =
      spring(dampingRatio: 1.0, response: 0.34);

  /// Snappy critically damped spring for pills, buttons, and small disclosures.
  static final SpringDescription snappySpring =
      spring(dampingRatio: 0.94, response: 0.25);

  /// Tactile spring for physical press-release rebound (subtle, crisp bounce).
  static final SpringDescription tactileSpring =
      spring(dampingRatio: 0.78, response: 0.24);

  /// Slight overshoot reserved for momentum-like or celebratory feedback.
  static final SpringDescription bouncySpring =
      spring(dampingRatio: 0.82, response: 0.34);

  static final lensPosition = spring(dampingRatio: .90, response: .28);
  static final lensWidth = spring(dampingRatio: .95, response: .28);

  static bool reduced(BuildContext context) {
    return MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  }

  static Duration duration(BuildContext context, Duration normal,
      {Duration reducedDuration = const Duration(milliseconds: 110)}) {
    return reduced(context) ? reducedDuration : normal;
  }

  static Curve curve(BuildContext context, [Curve normal = easeOut]) {
    return reduced(context) ? Curves.easeOut : normal;
  }
}

/// Immediate pointer-down tactile feedback + desktop Liquid Glass hover surface.
///
/// Uses an interruptible [SpringSimulation] so rapid repeated taps preserve
/// natural momentum rather than resetting a fixed-duration tween.
class ApplePressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onPressed;
  final double pressedScale;
  final double radius;
  final Color? hoverColor;
  final Color? pressedColor;
  final BorderSide? hoverBorder;
  final EdgeInsetsGeometry? padding;
  final MouseCursor? cursor;
  final bool enableHover;
  final VoidCallback? onHoverChanged;

  const ApplePressable({
    super.key,
    required this.child,
    this.onPressed,
    this.pressedScale = 0.965,
    this.radius = 10,
    this.hoverColor,
    this.pressedColor,
    this.hoverBorder,
    this.padding,
    this.cursor,
    this.enableHover = true,
    this.onHoverChanged,
  });

  @override
  State<ApplePressable> createState() => _ApplePressableState();
}

class _ApplePressableState extends State<ApplePressable>
    with SingleTickerProviderStateMixin {
  late final AnimationController _scaleController;
  bool _hovered = false;
  bool _pressed = false;
  bool _showFocus = false;

  bool get _enabled => widget.onPressed != null;

  @override
  void initState() {
    super.initState();
    _scaleController = AnimationController.unbounded(
      vsync: this,
      value: 1.0,
    );
  }

  @override
  void dispose() {
    _scaleController.dispose();
    super.dispose();
  }

  void _animateScaleTo(double target, {required bool pressing}) {
    if (!mounted) return;
    final reduced = AppleMotion.reduced(context);
    if (reduced) {
      _scaleController.value = 1.0;
      return;
    }
    final spring = pressing
        ? AppleMotion.spring(dampingRatio: 1.0, response: 0.14)
        : AppleMotion.tactileSpring;
    final sim = SpringSimulation(
      spring,
      _scaleController.value,
      target,
      _scaleController.velocity,
      tolerance: AppleMotion.springTolerance,
    );
    _scaleController.animateWith(sim);
  }

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
    _animateScaleTo(
      value && _enabled ? widget.pressedScale : 1.0,
      pressing: value,
    );
  }

  @override
  Widget build(BuildContext context) {
    final reduced = AppleMotion.reduced(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final defaultHover = (dark ? Colors.white : Colors.black)
        .withValues(alpha: dark ? .085 : .05);
    final defaultPressed = (dark ? Colors.white : Colors.black)
        .withValues(alpha: dark ? .14 : .09);

    final bg = !_enabled
        ? Colors.transparent
        : _pressed
            ? (widget.pressedColor ?? defaultPressed)
            : (_hovered && widget.enableHover)
                ? (widget.hoverColor ?? defaultHover)
                : Colors.transparent;

    Widget content = AnimatedContainer(
      duration: _pressed
          ? AppleMotion.instant
          : AppleMotion.duration(context, AppleMotion.fast),
      curve: AppleMotion.snappy,
      padding: widget.padding,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(widget.radius),
        border: (_hovered &&
                widget.enableHover &&
                _enabled &&
                widget.hoverBorder != null)
            ? Border.fromBorderSide(widget.hoverBorder!)
            : Border.all(color: Colors.transparent, width: 0.5),
      ),
      child: widget.child,
    );

    if (!reduced) {
      content = AnimatedBuilder(
        animation: _scaleController,
        builder: (context, child) {
          final scale = _scaleController.value.clamp(0.85, 1.08);
          if ((scale - 1.0).abs() < 0.0005) return child!;
          return Transform.scale(
            scale: scale,
            alignment: Alignment.center,
            child: child,
          );
        },
        child: content,
      );
    }

    if (_enabled && _showFocus) {
      content = DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(widget.radius),
          border: Border.all(
              color: Theme.of(context).colorScheme.primary, width: 2),
        ),
        child: content,
      );
    }

    final activate = CallbackAction<Intent>(onInvoke: (_) {
      widget.onPressed?.call();
      return null;
    });
    return Semantics(
      button: true,
      enabled: _enabled,
      onTap: widget.onPressed,
      child: FocusableActionDetector(
        enabled: _enabled,
        actions: {
          ActivateIntent: activate,
          ButtonActivateIntent: activate,
        },
        onShowFocusHighlight: (value) => setState(() => _showFocus = value),
        child: MouseRegion(
          cursor: widget.cursor ??
              (_enabled ? SystemMouseCursors.click : SystemMouseCursors.basic),
          onEnter: (_) {
            if (!_hovered) {
              setState(() => _hovered = true);
              widget.onHoverChanged?.call();
            }
          },
          onExit: (_) {
            if (_hovered || _pressed) {
              final wasPressed = _pressed;
              setState(() {
                _hovered = false;
                _pressed = false;
              });
              if (wasPressed) _animateScaleTo(1.0, pressing: false);
              widget.onHoverChanged?.call();
            }
          },
          child: GestureDetector(
            excludeFromSemantics: true,
            behavior: HitTestBehavior.opaque,
            onTapDown: _enabled ? (_) => _setPressed(true) : null,
            onTapUp: _enabled ? (_) => _setPressed(false) : null,
            onTapCancel: _enabled ? () => _setPressed(false) : null,
            onTap: widget.onPressed,
            child: content,
          ),
        ),
      ),
    );
  }
}

/// Interactive hover container for task rows and list cards.
class AppleHoverSurface extends StatefulWidget {
  final Widget Function(BuildContext context, bool hovered) builder;
  final MouseCursor cursor;

  const AppleHoverSurface({
    super.key,
    required this.builder,
    this.cursor = SystemMouseCursors.basic,
  });

  @override
  State<AppleHoverSurface> createState() => _AppleHoverSurfaceState();
}

class _AppleHoverSurfaceState extends State<AppleHoverSurface> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: widget.cursor,
      onEnter: (_) {
        if (!_hovered) setState(() => _hovered = true);
      },
      onExit: (_) {
        if (_hovered) setState(() => _hovered = false);
      },
      child: widget.builder(context, _hovered),
    );
  }
}

/// An item descriptor for [AppleSegmentedControl].
class AppleSegmentItem<T> {
  final T value;
  final Widget child;
  final String? tooltip;

  const AppleSegmentItem({
    required this.value,
    required this.child,
    this.tooltip,
  });
}

/// macOS 26/27 Liquid Glass segmented control with an interruptible
/// [SpringSimulation] sliding pill and velocity-coupled subtle liquid stretch.
class AppleSegmentedControl<T> extends StatefulWidget {
  final List<AppleSegmentItem<T>> items;
  final T selectedValue;
  final ValueChanged<T> onChanged;
  final double height;
  final EdgeInsetsGeometry itemPadding;
  final double radius;
  final Color? trackColor;
  final Color? pillColor;
  final Color? pillBorderColor;
  final Color? selectedForeground;
  final Color? unselectedForeground;
  final bool compact;

  const AppleSegmentedControl({
    super.key,
    required this.items,
    required this.selectedValue,
    required this.onChanged,
    this.height = 30,
    this.itemPadding = const EdgeInsets.symmetric(horizontal: 13),
    this.radius = 999,
    this.trackColor,
    this.pillColor,
    this.pillBorderColor,
    this.selectedForeground,
    this.unselectedForeground,
    this.compact = false,
  });

  @override
  State<AppleSegmentedControl<T>> createState() =>
      _AppleSegmentedControlState<T>();
}

class _AppleSegmentedControlState<T> extends State<AppleSegmentedControl<T>>
    with TickerProviderStateMixin {
  final GlobalKey _trackKey = GlobalKey();
  final Map<T, GlobalKey> _itemKeys = {};
  late final AnimationController _leftController;
  late final AnimationController _widthController;
  Rect? _targetRect;
  bool _measured = false;
  T? _hoveredValue;

  GlobalKey _keyFor(T value) => _itemKeys.putIfAbsent(value, () => GlobalKey());

  @override
  void initState() {
    super.initState();
    _leftController = AnimationController.unbounded(vsync: this, value: 0);
    _widthController = AnimationController.unbounded(vsync: this, value: 0);
    _scheduleMeasure(animate: false);
  }

  @override
  void didUpdateWidget(covariant AppleSegmentedControl<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final selectionChanged = oldWidget.selectedValue != widget.selectedValue;
    _scheduleMeasure(animate: selectionChanged && _measured);
  }

  @override
  void dispose() {
    _leftController.dispose();
    _widthController.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppleMotion.reduced(context)) _scheduleMeasure(animate: false);
  }

  void _scheduleMeasure({required bool animate}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _measureSelected(animate: animate);
    });
  }

  void _measureSelected({required bool animate}) {
    final trackBox = _trackKey.currentContext?.findRenderObject() as RenderBox?;
    final itemBox = _itemKeys[widget.selectedValue]
        ?.currentContext
        ?.findRenderObject() as RenderBox?;
    if (trackBox == null ||
        itemBox == null ||
        !trackBox.hasSize ||
        !itemBox.hasSize) {
      return;
    }
    final offset = itemBox.localToGlobal(Offset.zero, ancestor: trackBox);
    final next = offset & itemBox.size;
    final reduced = AppleMotion.reduced(context);

    final changed = _targetRect == null ||
        (_targetRect!.left - next.left).abs() > 0.4 ||
        (_targetRect!.width - next.width).abs() > 0.4 ||
        (_targetRect!.height - next.height).abs() > 0.4;
    if (!changed &&
        _measured &&
        !(reduced &&
            (_leftController.isAnimating || _widthController.isAnimating))) {
      return;
    }

    final prevMeasured = _measured;
    _targetRect = next;
    _measured = true;

    final targetLeft = next.left - 2.5;
    final targetWidth = next.width;

    if (!prevMeasured || !animate || reduced) {
      _leftController.value = targetLeft;
      _widthController.value = targetWidth;
      setState(() {});
      return;
    }

    final leftSim = SpringSimulation(
      AppleMotion.lensPosition,
      _leftController.value,
      targetLeft,
      _leftController.velocity,
      tolerance: const Tolerance(distance: .04, velocity: .08),
    );
    final widthSim = SpringSimulation(
      AppleMotion.lensWidth,
      _widthController.value,
      targetWidth,
      _widthController.velocity,
      tolerance: const Tolerance(distance: .04, velocity: .08),
    );
    _leftController.animateWith(leftSim);
    _widthController.animateWith(widthSim);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final trackColor = widget.trackColor ??
        (dark
            ? Colors.white.withValues(alpha: .065)
            : Colors.black.withValues(alpha: .048));
    final trackBorder = dark
        ? Colors.white.withValues(alpha: .09)
        : Colors.black.withValues(alpha: .055);
    final pillColor = widget.pillColor ??
        (dark
            ? Colors.white.withValues(alpha: .165)
            : Colors.white.withValues(alpha: .90));
    final pillBorder = widget.pillBorderColor ??
        (dark
            ? Colors.white.withValues(alpha: .24)
            : Colors.white.withValues(alpha: .96));
    final selectedFg = widget.selectedForeground ??
        (dark ? const Color(0xFFF5F5F7) : const Color(0xFF1D1D1F));
    final unselectedFg = widget.unselectedForeground ??
        (dark ? const Color(0xFFA8A8B2) : const Color(0xFF57575C));

    final pillRadius =
        widget.radius >= 999 ? 999.0 : (widget.radius - 2).clamp(4.0, 999.0);

    return Container(
      key: _trackKey,
      height: widget.height,
      padding: const EdgeInsets.all(2.5),
      decoration: BoxDecoration(
        color: trackColor,
        borderRadius: BorderRadius.circular(widget.radius),
        border: Border.all(color: trackBorder, width: 0.5),
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          if (_targetRect != null)
            AnimatedBuilder(
              animation: Listenable.merge([_leftController, _widthController]),
              builder: (context, _) {
                final velocity =
                    (_leftController.velocity.abs() / 1400).clamp(0.0, 1.0);
                final stretchX = 1 + velocity * .048;
                final squeezeY = 1 - velocity * .028;
                final width = math.max(0.0, _widthController.value);
                return Positioned(
                  left: _leftController.value,
                  top: _targetRect!.top - 2.5,
                  width: width,
                  height: _targetRect!.height,
                  child: IgnorePointer(
                    child: Transform(
                      alignment: Alignment.center,
                      transform: Matrix4.diagonal3Values(stretchX, squeezeY, 1),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: pillColor,
                          borderRadius: BorderRadius.circular(pillRadius),
                          border: Border.all(color: pillBorder, width: 0.5),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black
                                  .withValues(alpha: dark ? .20 : .06),
                              blurRadius: 6,
                              offset: const Offset(0, 1.5),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final item in widget.items)
                _buildItem(
                  context,
                  item,
                  selected: item.value == widget.selectedValue,
                  selectedFg: selectedFg,
                  unselectedFg: unselectedFg,
                  pillRadius: pillRadius,
                  dark: dark,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildItem(
    BuildContext context,
    AppleSegmentItem<T> item, {
    required bool selected,
    required Color selectedFg,
    required Color unselectedFg,
    required double pillRadius,
    required bool dark,
  }) {
    final hovered = _hoveredValue == item.value && !selected;
    Widget child = Semantics(
      selected: selected,
      button: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hoveredValue = item.value),
        onExit: (_) {
          if (_hoveredValue == item.value) {
            setState(() => _hoveredValue = null);
          }
        },
        child: AnimatedContainer(
          key: _keyFor(item.value),
          duration: AppleMotion.duration(context, AppleMotion.fast),
          curve: AppleMotion.snappy,
          height: double.infinity,
          decoration: BoxDecoration(
            color: hovered
                ? (dark
                    ? Colors.white.withValues(alpha: .06)
                    : Colors.black.withValues(alpha: .035))
                : Colors.transparent,
            borderRadius: BorderRadius.circular(pillRadius),
          ),
          child: TextButton(
            onPressed: () => widget.onChanged(item.value),
            style: ButtonStyle(
              padding: WidgetStatePropertyAll(widget.itemPadding),
              minimumSize: const WidgetStatePropertyAll(Size.zero),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
              overlayColor: const WidgetStatePropertyAll(Colors.transparent),
              shadowColor: const WidgetStatePropertyAll(Colors.transparent),
              side: WidgetStateProperty.resolveWith((states) {
                if (states.contains(WidgetState.focused)) {
                  return BorderSide(
                    color: Theme.of(context).colorScheme.primary,
                    width: 1.5,
                  );
                }
                return BorderSide.none;
              }),
              splashFactory: NoSplash.splashFactory,
              shape: WidgetStatePropertyAll(RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(pillRadius))),
            ),
            child: AnimatedDefaultTextStyle(
              duration: AppleMotion.duration(context, AppleMotion.fast),
              curve: AppleMotion.easeOut,
              style:
                  (Theme.of(context).textTheme.bodyMedium ?? const TextStyle())
                      .copyWith(
                fontSize: widget.compact ? 11.5 : 12.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                letterSpacing: -0.05,
                color: selected ? selectedFg : unselectedFg,
              ),
              child: IconTheme.merge(
                data: IconThemeData(
                  size: 14,
                  color: selected ? selectedFg : unselectedFg,
                ),
                child: item.child,
              ),
            ),
          ),
        ),
      ),
    );
    if (item.tooltip != null) {
      child = Tooltip(message: item.tooltip!, child: child);
    }
    return child;
  }
}

/// Smooths discrete download progress updates without an independent animation.
class AppleSmoothProgress extends StatelessWidget {
  final double value;
  final double height;
  final Color? color;
  final Color? trackColor;
  final bool highlighted;

  const AppleSmoothProgress({
    super.key,
    required this.value,
    this.height = 3.0,
    this.color,
    this.trackColor,
    this.highlighted = false,
  });

  @override
  Widget build(BuildContext context) {
    final progress = value.isFinite ? value.clamp(0.0, 1.0).toDouble() : 0.0;
    final reduced = AppleMotion.reduced(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fill = color ??
        (highlighted
            ? Colors.white
            : (dark ? const Color(0xFF0A84FF) : const Color(0xFF007AFF)));
    final track = trackColor ??
        (highlighted
            ? Colors.white.withValues(alpha: .26)
            : (dark
                ? Colors.white.withValues(alpha: .10)
                : Colors.black.withValues(alpha: .075)));
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: progress),
      duration: reduced ? Duration.zero : AppleMotion.fast,
      curve: AppleMotion.easeOut,
      builder: (context, animated, child) => ClipRRect(
        borderRadius: BorderRadius.circular(height / 2),
        child: SizedBox(
          height: height,
          child: Stack(
            fit: StackFit.expand,
            children: [
              child!,
              Align(
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: animated,
                  heightFactor: 1,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: fill,
                      borderRadius: BorderRadius.circular(height / 2),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      child: ColoredBox(color: track),
    );
  }
}

/// SF Symbols `replace`-style icon & control morph (scale + opacity) for
/// pause/play, paste/clear, and status transitions.
class AppleSymbolMorph extends StatelessWidget {
  final Widget child;

  const AppleSymbolMorph({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final reduced = AppleMotion.reduced(context);
    return AnimatedSwitcher(
      duration: AppleMotion.duration(context, AppleMotion.fast),
      switchInCurve: AppleMotion.snappy,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (widget, animation) {
        if (reduced) {
          return FadeTransition(opacity: animation, child: widget);
        }
        return FadeTransition(
          opacity: animation,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.76, end: 1.0).animate(animation),
            child: widget,
          ),
        );
      },
      child: child,
    );
  }
}

/// Direction-aware Apple tab/view transition (subtle horizontal glide + fade)
/// preserving spatial continuity when switching segmented views.
class AppleDirectionalSwitcher extends StatelessWidget {
  final int index;
  final Widget child;
  final double slideFactor;

  const AppleDirectionalSwitcher({
    super.key,
    required this.index,
    required this.child,
    this.slideFactor = 0.028,
  });

  @override
  Widget build(BuildContext context) {
    return _AppleDirectionalSwitcherBody(
      index: index,
      slideFactor: slideFactor,
      child: child,
    );
  }
}

class _AppleDirectionalSwitcherBody extends StatefulWidget {
  final int index;
  final Widget child;
  final double slideFactor;

  const _AppleDirectionalSwitcherBody({
    required this.index,
    required this.child,
    required this.slideFactor,
  });

  @override
  State<_AppleDirectionalSwitcherBody> createState() =>
      _AppleDirectionalSwitcherBodyState();
}

class _AppleDirectionalSwitcherBodyState
    extends State<_AppleDirectionalSwitcherBody> {
  int _direction = 1;

  @override
  void didUpdateWidget(covariant _AppleDirectionalSwitcherBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index != oldWidget.index) {
      _direction = widget.index > oldWidget.index ? 1 : -1;
    }
  }

  @override
  Widget build(BuildContext context) {
    final reduced = AppleMotion.reduced(context);
    return AnimatedSwitcher(
      duration:
          AppleMotion.duration(context, const Duration(milliseconds: 220)),
      switchInCurve: AppleMotion.easeOut,
      switchOutCurve: Curves.easeIn,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: Alignment.topLeft,
        children: [
          ...previousChildren,
          if (currentChild != null) currentChild,
        ],
      ),
      transitionBuilder: (child, animation) {
        if (reduced) {
          return FadeTransition(opacity: animation, child: child);
        }
        final isIncoming = child.key == widget.child.key;
        final offsetX = isIncoming
            ? _direction * widget.slideFactor
            : -_direction * widget.slideFactor * 0.6;
        return FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: Offset(offsetX, 0),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        );
      },
      child: widget.child,
    );
  }
}

/// Smooth height + opacity disclosure container for inline errors, optional
/// controls, and expandable diagnostic details.
class AppleAnimatedCollapse extends StatelessWidget {
  final bool expanded;
  final Widget child;
  final AlignmentGeometry alignment;
  final Duration duration;

  const AppleAnimatedCollapse({
    super.key,
    required this.expanded,
    required this.child,
    this.alignment = Alignment.topCenter,
    this.duration = AppleMotion.medium,
  });

  @override
  Widget build(BuildContext context) {
    final reduced = AppleMotion.reduced(context);
    if (reduced) {
      return expanded ? child : const SizedBox.shrink();
    }
    return AnimatedSize(
      duration: duration,
      curve: AppleMotion.easeOut,
      alignment: alignment,
      clipBehavior: Clip.hardEdge,
      child: AnimatedOpacity(
        opacity: expanded ? 1.0 : 0.0,
        duration: AppleMotion.fast,
        curve: AppleMotion.easeOut,
        child: expanded
            ? child
            : const SizedBox(width: double.infinity, height: 0),
      ),
    );
  }
}

/// Subtle vertical cross-fade switcher for status labels, icons, and badges.
class AppleStatusSwitcher extends StatelessWidget {
  final Widget child;
  final double slideOffset;

  const AppleStatusSwitcher({
    super.key,
    required this.child,
    this.slideOffset = 0.14,
  });

  @override
  Widget build(BuildContext context) {
    final reduced = AppleMotion.reduced(context);
    return AnimatedSwitcher(
      duration: AppleMotion.duration(context, AppleMotion.fast),
      switchInCurve: AppleMotion.easeOut,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (widget, animation) {
        if (reduced) {
          return FadeTransition(opacity: animation, child: widget);
        }
        return FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: Offset(0, slideOffset),
              end: Offset.zero,
            ).animate(animation),
            child: widget,
          ),
        );
      },
      child: child,
    );
  }
}

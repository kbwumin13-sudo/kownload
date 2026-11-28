import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../routes/app_pages.dart';
import '../../../views/responsive_builder.dart';
import '../controllers/home_controller.dart';
import '../../../../macos/mac_shell.dart';
import '../../../../theme/apple_motion.dart';
import '../../../../theme/liquid_glass.dart';
import '../../../../util/util.dart';
import '../../../../macos/mac_navigation.dart';

class HomeView extends GetView<HomeController> {
  const HomeView({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return GetRouterOutlet.builder(builder: (context, delegate, currentRoute) {
      final contentRoute = Util.isMacos() && currentRoute != null
          ? macContentRoute(currentRoute)
          : currentRoute;
      switch (contentRoute?.uri.path) {
        case Routes.EXTENSION:
          controller.currentIndex.value = 1;
          break;
        case Routes.SETTING:
          controller.currentIndex.value = 2;
          break;
        default:
          controller.currentIndex.value = 0;
          break;
      }

      if (Util.isMacos()) {
        return MacShell(
            selectedIndex: controller.currentIndex.value,
            child: GetRouterOutlet.pickPages(
              pickPages: (config) => macContentRoute(config)
                  .currentTreeBranch
                  .skip(2)
                  .take(2)
                  .toList(),
              emptyPage: (_) => Get.routeTree.matchRoute(Routes.TASK).route!,
            ));
      }

      final palette = LiquidPalette.of(context);
      final isNarrow = ResponsiveBuilder.isNarrow(context);
      final selectedIndex = controller.currentIndex.value;

      void selectDestination(int index) {
        controller.currentIndex.value = index;
        switch (index) {
          case 0:
            delegate.offAndToNamed(Routes.TASK);
            break;
          case 1:
            delegate.offAndToNamed(Routes.EXTENSION);
            break;
          case 2:
            delegate.offAndToNamed(Routes.SETTING);
            break;
        }
      }

      final destinations = <(IconData, IconData, String)>[
        (
          CupertinoIcons.arrow_down_circle,
          CupertinoIcons.arrow_down_circle_fill,
          'task'.tr,
        ),
        (
          CupertinoIcons.square_grid_2x2,
          CupertinoIcons.square_grid_2x2_fill,
          'extensions'.tr,
        ),
        (
          CupertinoIcons.gear,
          CupertinoIcons.gear_solid,
          'setting'.tr,
        ),
      ];

      return LiquidCanvasBackdrop(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          extendBody: isNarrow,
          body: Row(
            children: [
              if (!isNarrow)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 0, 12),
                  child: SizedBox(
                    width: 184,
                    child: LiquidGlassBox(
                      radius: 18,
                      blurSigma: 24,
                      elevated: false,
                      borderColor: palette.hairline,
                      padding: const EdgeInsets.fromLTRB(10, 18, 10, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(10, 0, 10, 20),
                            child: Text(
                              'kownload',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: LiquidType.title(palette.text).copyWith(
                                fontSize: 15.5,
                                letterSpacing: -0.3,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          for (var i = 0; i < destinations.length; i++)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 3),
                              child: _LiquidNavItem(
                                icon: selectedIndex == i
                                    ? destinations[i].$2
                                    : destinations[i].$1,
                                label: destinations[i].$3,
                                selected: selectedIndex == i,
                                palette: palette,
                                onTap: () => selectDestination(i),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: GetRouterOutlet(initialRoute: Routes.TASK),
              ),
            ],
          ),
          bottomNavigationBar: isNarrow
              ? SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
                    child: LiquidGlassBox(
                      radius: 999,
                      blurSigma: 26,
                      elevated: true,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 5, vertical: 4),
                      child: Row(
                        children: [
                          for (var i = 0; i < destinations.length; i++)
                            Expanded(
                              child: _LiquidBottomNavItem(
                                icon: selectedIndex == i
                                    ? destinations[i].$2
                                    : destinations[i].$1,
                                label: destinations[i].$3,
                                selected: selectedIndex == i,
                                palette: palette,
                                onTap: () => selectDestination(i),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                )
              : null,
        ),
      );
    });
  }
}

class _LiquidNavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final LiquidPalette palette;
  final VoidCallback onTap;

  const _LiquidNavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final selectedBg = palette.dark
        ? Colors.white.withValues(alpha: .11)
        : Colors.black.withValues(alpha: .065);
    return Semantics(
      selected: selected,
      button: true,
      child: ApplePressable(
        radius: 9,
        pressedScale: 0.975,
        hoverColor: selected ? Colors.transparent : palette.hoverFill,
        onPressed: onTap,
        child: AnimatedContainer(
          duration: AppleMotion.duration(context, AppleMotion.fast),
          curve: AppleMotion.snappy,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            color: selected ? selectedBg : Colors.transparent,
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: 16,
                color: selected ? palette.accent : palette.secondary,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    letterSpacing: -0.05,
                    fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                    color: selected ? palette.text : palette.secondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LiquidBottomNavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final LiquidPalette palette;
  final VoidCallback onTap;

  const _LiquidBottomNavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final selectedBg = palette.dark
        ? Colors.white.withValues(alpha: .13)
        : Colors.white.withValues(alpha: .72);
    return Semantics(
      selected: selected,
      button: true,
      child: ApplePressable(
        radius: 999,
        pressedScale: 0.95,
        enableHover: false,
        onPressed: onTap,
        child: AnimatedContainer(
          duration: AppleMotion.duration(context, AppleMotion.fast),
          curve: AppleMotion.snappy,
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: selected ? selectedBg : Colors.transparent,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 17,
                color: selected ? palette.accent : palette.secondary,
              ),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  letterSpacing: -0.05,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? palette.accent : palette.secondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

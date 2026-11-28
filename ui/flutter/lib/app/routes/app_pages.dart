import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../theme/apple_motion.dart';

import '../modules/create/bindings/create_binding.dart';
import '../modules/create/views/create_view.dart';
import '../modules/extension/bindings/extension_binding.dart';
import '../modules/extension/views/extension_view.dart';
import '../modules/home/bindings/home_binding.dart';
import '../modules/home/views/home_view.dart';
import '../modules/login/bindings/login_binding.dart';
import '../modules/login/views/login_view.dart';
import '../modules/redirect/bindings/redirect_binding.dart';
import '../modules/redirect/views/redirect_view.dart';
import '../modules/root/bindings/root_binding.dart';
import '../modules/root/views/root_view.dart';
import '../modules/setting/bindings/setting_binding.dart';
import '../modules/setting/views/setting_view.dart';
import '../modules/task/bindings/task_binding.dart';
import '../modules/task/bindings/task_files_binding.dart';
import '../modules/task/views/task_files_view.dart';
import '../modules/task/views/task_view.dart';
import '../../util/util.dart';

part 'app_routes.dart';

class AppPages {
  AppPages._();

  static final routes = [
    GetPage(
        name: _Paths.ROOT,
        participatesInRootNavigator: true,
        transition: Transition.topLevel,
        // preventDuplicates: true,
        page: () => const RootView(),
        binding: RootBinding(),
        children: [
          GetPage(
              name: _Paths.HOME,
              transition: Util.isMacos() ? Transition.noTransition : null,
              // participatesInRootNavigator: true,
              // transition: Transition.topLevel,
              // preventDuplicates: true,
              page: () => const HomeView(),
              binding: HomeBinding(),
              children: [
                GetPage(
                    name: _Paths.TASK,
                    page: () => const TaskView(),
                    transition: Transition.fadeIn,
                    transitionDuration: const Duration(milliseconds: 160),
                    binding: TaskBinding(),
                    children: [
                      GetPage(
                          name: _Paths.TASK_FILES,
                          page: () => const TaskFilesView(),
                          transition: Transition.fadeIn,
                          transitionDuration: const Duration(milliseconds: 160),
                          binding: TaskFilesBinding()),
                    ]),
                GetPage(
                    name: _Paths.EXTENSION,
                    page: () => ExtensionView(),
                    transition: Transition.fadeIn,
                    transitionDuration: const Duration(milliseconds: 160),
                    binding: ExtensionBinding()),
                GetPage(
                  name: _Paths.SETTING,
                  page: () => const SettingView(),
                  transition: Transition.fadeIn,
                  transitionDuration: const Duration(milliseconds: 160),
                  binding: SettingBinding(),
                ),
              ]),
          GetPage(
            name: _Paths.LOGIN,
            page: () => const LoginView(),
            binding: LoginBinding(),
            transition: Transition.fadeIn,
          ),
          GetPage(
            name: _Paths.CREATE,
            transition: Util.isMacos() ? Transition.fadeIn : null,
            customTransition:
                Util.isMacos() ? null : _AppleSheetPageTransition(),
            transitionDuration: Util.isMacos()
                ? const Duration(milliseconds: 150)
                : const Duration(milliseconds: 260),
            opaque: !Util.isMacos(),
            // preventDuplicates: true,
            page: () => CreateView(),
            binding: CreateBinding(),
          ),
          GetPage(
            name: _Paths.REDIRECT,
            page: () => const RedirectView(),
            binding: RedirectBinding(),
          ),
        ]),
  ];
}

class _AppleSheetPageTransition extends CustomTransition {
  @override
  Widget buildTransition(
    BuildContext context,
    Curve? curve,
    Alignment? alignment,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (AppleMotion.reduced(context)) {
      return FadeTransition(opacity: animation, child: child);
    }
    final curved = CurvedAnimation(
      parent: animation,
      curve: AppleMotion.easeOut,
      reverseCurve: Curves.easeIn,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.045),
          end: Offset.zero,
        ).animate(curved),
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.982, end: 1.0).animate(curved),
          child: child,
        ),
      ),
    );
  }
}

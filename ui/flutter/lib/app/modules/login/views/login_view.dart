import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../theme/apple_motion.dart';
import '../../../../theme/liquid_glass.dart';
import '../../../views/responsive_builder.dart';
import '../controllers/login_controller.dart';

class LoginView extends GetView<LoginController> {
  const LoginView({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final isNarrow = ResponsiveBuilder.isNarrow(context);
    final palette = LiquidPalette.of(context);

    return LiquidCanvasBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(
              horizontal: isNarrow ? 20.0 : 32.0,
              vertical: 28.0,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380),
              child: LiquidGlassBox(
                radius: 20,
                blurSigma: 28,
                elevated: true,
                padding: EdgeInsets.all(isNarrow ? 24.0 : 32.0),
                child: FocusTraversalGroup(
                  policy: OrderedTraversalPolicy(),
                  child: Form(
                    key: controller.formKey,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(bottom: 24),
                          child: Column(
                            children: [
                              Text(
                                'kownload',
                                style: LiquidType.display(palette.text).copyWith(
                                  fontSize: 22,
                                  letterSpacing: -0.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'login'.tr,
                                style: LiquidType.meta(palette.secondary),
                              ),
                            ],
                          ),
                        ),
                        FocusTraversalOrder(
                          order: const NumericFocusOrder(1.0),
                          child: TextFormField(
                            controller: controller.usernameController,
                            autofillHints: const [AutofillHints.username],
                            autofocus: true,
                            textInputAction: TextInputAction.next,
                            onFieldSubmitted: (_) => controller.login(),
                            decoration: InputDecoration(
                              hintText: 'username'.tr,
                              prefixIcon: Icon(
                                CupertinoIcons.person,
                                size: 16,
                                color: palette.secondary,
                              ),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 13,
                              ),
                            ),
                            validator: (value) {
                              if (value == null || value.trim().isEmpty) {
                                return 'username_required'.tr;
                              }
                              return null;
                            },
                          ),
                        ),
                        const SizedBox(height: 12),
                        FocusTraversalOrder(
                          order: const NumericFocusOrder(2.0),
                          child: Obx(
                            () => TextFormField(
                              controller: controller.passwordController,
                              autofillHints: const [AutofillHints.password],
                              obscureText: !controller.passwordVisible.value,
                              textInputAction: TextInputAction.done,
                              onFieldSubmitted: (_) => controller.login(),
                              decoration: InputDecoration(
                                hintText: 'password'.tr,
                                prefixIcon: Icon(
                                  CupertinoIcons.lock,
                                  size: 16,
                                  color: palette.secondary,
                                ),
                                suffixIcon: ApplePressable(
                                  radius: 999,
                                  padding: const EdgeInsets.all(6),
                                  onPressed:
                                      controller.togglePasswordVisibility,
                                  child: Icon(
                                    controller.passwordVisible.value
                                        ? CupertinoIcons.eye_slash
                                        : CupertinoIcons.eye,
                                    size: 16,
                                    color: palette.secondary,
                                  ),
                                ),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 13,
                                ),
                              ),
                              validator: (value) {
                                if (value == null || value.isEmpty) {
                                  return 'password_required'.tr;
                                }
                                return null;
                              },
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                        Obx(
                          () => LiquidPillButton(
                            primary: true,
                            height: 40,
                            onPressed: controller.isLoading.value
                                ? null
                                : controller.login,
                            child: controller.isLoading.value
                                ? const CupertinoActivityIndicator(
                                    radius: 8,
                                    color: Colors.white,
                                  )
                                : Text(
                                    'login'.tr,
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.white,
                                    ),
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

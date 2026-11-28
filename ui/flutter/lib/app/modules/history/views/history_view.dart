import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:gopeed/database/database.dart';
import 'package:gopeed/theme/apple_motion.dart';
import 'package:gopeed/theme/liquid_glass.dart';

class HistoryView extends StatefulWidget {
  const HistoryView({
    super.key,
    required this.isHistoryListEmpty,
    required this.historyList,
  });

  final bool isHistoryListEmpty;
  final Widget historyList;

  @override
  State<HistoryView> createState() => _HistoryViewState();
}

class _HistoryViewState extends State<HistoryView> {
  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final palette = LiquidPalette.of(context);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        elevation: 0,
        backgroundColor: Colors.transparent,
        child: SizedBox(
          width: (size.width * 0.8).clamp(300.0, 560.0),
          height: (size.height * 0.72).clamp(320.0, 620.0),
          child: LiquidGlassBox(
            radius: 18,
            blurSigma: 26,
            elevated: true,
            child: Column(
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 12, 10),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          'history'.tr,
                          style: LiquidType.title(palette.text),
                        ),
                      ),
                      if (!widget.isHistoryListEmpty)
                        Tooltip(
                          message: 'clearHistory'.tr,
                          child: ApplePressable(
                            radius: 999,
                            padding: const EdgeInsets.all(6),
                            hoverColor: palette.hoverFill,
                            onPressed: () {
                              Database.instance.clearCreateHistory();
                              Navigator.pop(context);
                            },
                            child: Icon(
                              CupertinoIcons.trash,
                              size: 15,
                              color: palette.secondary,
                            ),
                          ),
                        ),
                      const SizedBox(width: 4),
                      ApplePressable(
                        radius: 999,
                        padding: const EdgeInsets.all(6),
                        hoverColor: palette.hoverFill,
                        onPressed: () => Navigator.pop(context),
                        child: Icon(
                          CupertinoIcons.xmark,
                          size: 14,
                          color: palette.secondary,
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(color: palette.hairline, height: 1, thickness: .5),
                Expanded(
                  child: widget.isHistoryListEmpty
                      ? LiquidEmptyState(
                          icon: CupertinoIcons.clock,
                          title: 'noHistoryFound'.tr,
                        )
                      : widget.historyList,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

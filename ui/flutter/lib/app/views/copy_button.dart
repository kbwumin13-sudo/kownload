import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../util/message.dart';
import '../../macos/mac_widgets.dart';
import '../../util/util.dart';

class CopyButton extends StatefulWidget {
  final String? url;

  const CopyButton(this.url, {Key? key}) : super(key: key);

  @override
  State<CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<CopyButton> {
  bool success = false;

  Future<void> copy() async {
    final url = widget.url;
    if (url != null) {
      try {
        await Clipboard.setData(ClipboardData(text: url));
        if (!mounted) return;
        if (Util.isMacos()) macHud(context, "已复制");
        setState(() {
          success = true;
        });
        Future.delayed(const Duration(milliseconds: 300), () {
          if (!mounted) return;
          setState(() {
            success = false;
          });
        });
      } catch (e) {
        showErrorMessage(e);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: success ? const Icon(Icons.check_circle) : const Icon(Icons.copy),
      onPressed: copy,
    );
  }
}

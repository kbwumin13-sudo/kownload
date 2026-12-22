import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import '../app/routes/app_pages.dart';
import '../theme/apple_motion.dart';
import 'mac_appearance.dart';
import 'mac_glass.dart';
import 'mac_widgets.dart';
import 'mac_panel.dart';

class MacShell extends StatefulWidget {
  final int selectedIndex;
  final Widget child;
  const MacShell({super.key, required this.selectedIndex, required this.child});
  @override
  State<MacShell> createState() => _MacShellState();
}

class _MacShellState extends State<MacShell> {
  late final ValueChanged<String> _commandHandler;
  @override
  void initState() {
    super.initState();
    MacAppearance.state.addListener(_appearanceChanged);
    _commandHandler = (command) {
      if (command.startsWith('section:')) {
        final section = command.substring('section:'.length);
        if (_sections.containsKey(section) &&
            section != MacPanel.settingsSection.value) {
          MacPanel.showSettings(section: section);
        }
      }
      if (command == 'newTask') _newTask();
      if (command == 'settings') MacPanel.showSettings();
      if (command == 'search') _search();
      if (command == 'inspector') MacAppearance.inspectorRequests.value++;
      if (command == 'selectAll') {
        final editable = FocusManager.instance.primaryFocus?.context
            ?.findAncestorStateOfType<EditableTextState>();
        if (editable != null) {
          editable.selectAll(SelectionChangedCause.keyboard);
        } else {
          MacAppearance.selectAllRequests.value++;
        }
      }
    };
    MacAppearance.onCommand = _commandHandler;
  }

  @override
  void dispose() {
    MacAppearance.state.removeListener(_appearanceChanged);
    if (identical(MacAppearance.onCommand, _commandHandler)) {
      MacAppearance.onCommand = null;
    }
    super.dispose();
  }

  void _appearanceChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _newTask() async {
    await MacPanel.showPanel();
  }

  void _search() {
    // Get navigation futures complete when the destination is later popped.
    // Dispatch focus after the task view has mounted without waiting for that.
    MacPanel.showSettings(section: 'tasks');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      MacAppearance.searchRequests.value++;
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  static const _sections = <String, String>{
    'tasks': '下载列表',
    'general': '通用',
    'download': '下载',
  };

  @override
  Widget build(BuildContext context) {
    final c = MacColors.of(context);
    return ValueListenableBuilder<String>(
      valueListenable: MacPanel.settingsSection,
      builder: (context, section, _) {
        final selected = widget.selectedIndex == 0
            ? 'tasks'
            : const ['advanced', 'connections'].contains(section)
                ? 'download'
                : _sections.containsKey(section)
                    ? section
                    : 'general';
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          MacAppearance.setToolbarState(
              section: selected,
              dark: c.dark,
              modal: Get.rootDelegate.currentConfiguration?.uri.path ==
                  Routes.CREATE);
        });
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyN, meta: true):
                _newTask,
            const SingleActivator(LogicalKeyboardKey.comma, meta: true): () =>
                MacPanel.showSettings(),
            const SingleActivator(LogicalKeyboardKey.keyF, meta: true): _search,
          },
          child: Focus(
            autofocus: true,
            child: Material(
              color: c.panelTint,
              child: MacAppearance.state.value.nativeToolbar
                  ? widget.child
                  : Column(children: [
                      Container(
                        height: 48,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        decoration: BoxDecoration(
                          color: Colors.transparent,
                          border: Border(
                              bottom: BorderSide(color: c.hairline, width: .5)),
                        ),
                        child: Row(children: [
                          Tooltip(
                            message: '返回轻面板',
                            child: ApplePressable(
                              radius: 999,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 6),
                              hoverColor: c.hoverFill,
                              onPressed: () {
                                MacPanel.haptic('alignment');
                                MacPanel.showPanel();
                              },
                              child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    MacSymbol('chevron.left',
                                        fallback: CupertinoIcons.chevron_left,
                                        size: 12,
                                        weight: 'semibold',
                                        color: c.secondary),
                                    const SizedBox(width: 4),
                                    Text('轻面板',
                                        style: TextStyle(
                                            fontFamily: '.AppleSystemUIFont',
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500,
                                            color: c.secondary)),
                                  ]),
                            ),
                          ),
                          Expanded(
                            child: Center(
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: AppleSegmentedControl<String>(
                                  height: 30,
                                  radius: 999,
                                  itemPadding: const EdgeInsets.symmetric(
                                      horizontal: 15),
                                  selectedValue: selected,
                                  selectedForeground: c.text,
                                  unselectedForeground: c.secondary,
                                  onChanged: (next) {
                                    if (next == selected) return;
                                    MacPanel.haptic('alignment');
                                    MacPanel.showSettings(section: next);
                                  },
                                  items: [
                                    for (final entry in _sections.entries)
                                      AppleSegmentItem<String>(
                                        value: entry.key,
                                        child: Text(entry.value),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          if (selected == 'tasks') ...[
                            IconButton(
                                tooltip: '检查器',
                                icon: const Icon(
                                    CupertinoIcons.rectangle_split_3x1),
                                onPressed: () =>
                                    MacAppearance.inspectorRequests.value++),
                            IconButton(
                                tooltip: '新建下载',
                                icon: const Icon(CupertinoIcons.add),
                                onPressed: _newTask),
                          ] else
                            const SizedBox(width: 64),
                        ]),
                      ),
                      Expanded(child: widget.child),
                    ]),
            ),
          ),
        );
      },
    );
  }
}

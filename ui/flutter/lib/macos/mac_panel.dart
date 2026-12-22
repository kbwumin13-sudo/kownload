import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:tray_manager/tray_manager.dart' show Menu, MenuItem;
import '../api/model/create_task.dart';
import '../api/model/request.dart';
import '../app/routes/app_pages.dart';
import '../database/database.dart';

class FinderSelection extends CreateTask {
  FinderSelection(List<String> files)
      : super(req: Request(url: files.join('\n'), protocol: 'bt'));
}

class PanelTaskResult {
  final List<String> taskIds;
  final String? error;
  PanelTaskResult(List<String> taskIds, this.error)
      : taskIds = List.unmodifiable(taskIds);
}

/// One native window and one engine serve both the launcher and management UI.
class MacPanel {
  static Menu? _menu;
  static Future<bool> installMenu(Menu menu) async {
    final items = menu.items ?? const <MenuItem>[];
    final installed = await _invoke('installMenu', {
      'items': [
        for (final item in items)
          {
            'id': item.id,
            'label': item.label ?? '',
            'separator': item.type == 'separator',
            'enabled': !item.disabled && item.onClick != null,
          },
      ]
    });
    if (installed == true) _menu = menu;
    return installed == true;
  }

  static bool get hasStatusItem => _menu != null;
  static Future<void> publishStatus(Map<String, Object> values) async {
    if (hasStatusItem) await _invoke('downloadStatus', values);
  }

  static const channel = MethodChannel('gopeed/macos_panel');
  static final presentation = ValueNotifier<String>('panel');
  static final visible = ValueNotifier<bool>(false);
  // Presentation requests can finish before the window actually reaches the
  // screen. Continuous effects follow AppKit exposure, including miniaturize.
  static final onScreen = ValueNotifier(false);
  static final draggingLink = ValueNotifier(false);
  static final droppedLink = ValueNotifier<String?>(null);
  static final settingsSection = ValueNotifier<String>('general');
  static final focusRequests = ValueNotifier<int>(0);
  static final finderEvents = ValueNotifier<int>(0);

  static Future<void> takeTorrentFiles() async {
    final raw = await _invoke('takeTorrentFiles');
    if (raw is! List || raw.isEmpty) return;
    final files = raw.cast<String>();
    await showPanel(task: FinderSelection(files));
  }

  static final incoming = ValueNotifier<CreateTask?>(null);
  static final hotKeyLabel = ValueNotifier<String>('⌃⌥D');
  static final hotKeyError = ValueNotifier<String?>(null);
  static final notice = ValueNotifier<String?>(null);
  static final taskResult = ValueNotifier<PanelTaskResult?>(null);
  static double _height = 260;
  static double get height => _height;
  static Timer? _dismiss, _feedback;
  static final accepted = ValueNotifier(false);
  static void _flashAccepted() {
    _feedback?.cancel();
    accepted.value = true;
    _feedback =
        Timer(const Duration(milliseconds: 760), () => accepted.value = false);
  }

  static Future<void>? _taskShow;
  static bool _initialized = false;
  static bool _settingsInitialized = false;
  static int _transientCount = 0;

  static Future<dynamic> _invoke(String method, [dynamic arguments]) async {
    try {
      return await channel.invokeMethod<dynamic>(method, arguments);
    } on MissingPluginException {
      return null;
    }
  }

  /// Whether kownload shows a Dock icon and a ⌘Tab entry. The native host
  /// stores the choice so it applies before any window shows; null when the
  /// host cannot answer.
  static Future<bool?> showInDock() async {
    final value = await _invoke('getShowInDock');
    return value is bool ? value : null;
  }

  /// Applies at once and is kept for the next launch. Returns the state the
  /// host reports afterwards, or null when it cannot answer.
  static Future<bool?> setShowInDock(bool show) async {
    final value = await _invoke('setShowInDock', {'show': show});
    return value is bool ? value : null;
  }

  /// Folder chooser owned by kownload: it comes to the front with focus even
  /// without a Dock icon, and the panel keeps its state when it is cancelled.
  /// Null when cancelled or when the host cannot answer.
  static Future<String?> chooseDirectory(
      {String? title, String? initialDirectory}) async {
    final value = await _invoke('chooseDirectory', {
      if (title != null) 'title': title,
      if (initialDirectory != null && initialDirectory.isNotEmpty)
        'initialDirectory': initialDirectory,
    });
    return value is String ? value : null;
  }

  /// File chooser owned by kownload, limited to [extensions] when given.
  static Future<List<String>?> chooseFiles(
      {String? title,
      List<String> extensions = const [],
      bool multiple = false}) async {
    final value = await _invoke('chooseFiles', {
      if (title != null) 'title': title,
      if (extensions.isNotEmpty) 'extensions': extensions,
      'multiple': multiple,
    });
    return value is List ? value.whereType<String>().toList() : null;
  }

  static Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    channel.setMethodCallHandler((call) async {
      if (call.method == 'menuCommand' && call.arguments is int) {
        final item = _menu?.getMenuItemById(call.arguments as int);
        if (item != null && !item.disabled) item.onClick?.call(item);
      } else if (call.method == 'dragLink') {
        draggingLink.value = call.arguments == true;
      } else if (call.method == 'dropLink' && call.arguments is String) {
        draggingLink.value = false;
        droppedLink.value = call.arguments as String;
      } else if (call.method == 'torrentFiles') {
        finderEvents.value++;
        if (presentation.value != 'panel' || !visible.value) await showPanel();
      } else if (call.method == 'visibility') {
        onScreen.value = visible.value = call.arguments['visible'] == true;
        if (!visible.value) taskResult.value = null;
      } else if (call.method == 'focusInput') {
        focusRequests.value++;
      } else if (call.method == 'command') {
        switch (call.arguments) {
          case 'togglePanel':
            await toggle();
            break;
          case 'settings':
            await showSettings();
            break;
          case 'openPanel':
          case 'newTask':
            await showPanel();
            break;
        }
      }
    });
    Map<String, dynamic>? saved;
    try {
      saved = Database.instance.get<Map<String, dynamic>>(
          'macPanelHotKey', (json) => Map<String, dynamic>.from(json));
    } catch (_) {}
    await changeHotKey(
        keyCode: saved?['keyCode'] as int? ?? 2,
        modifiers: saved?['modifiers'] as int? ?? 6144,
        label: saved?['label'] as String? ?? '⌃⌥D',
        persist: false);
    await _invoke('setPresentation',
        {'mode': 'panel', 'width': 620, 'height': _height, 'show': false});
  }

  static Future<bool> changeHotKey(
      {required int keyCode,
      required int modifiers,
      required String label,
      bool persist = true}) async {
    final result = await _invoke(
        'registerHotKey', {'keyCode': keyCode, 'modifiers': modifiers});
    if (result is Map && result['registered'] != true) {
      hotKeyError.value = '快捷键被占用或无法注册，请更换组合。';
      return false;
    }
    hotKeyLabel.value = label;
    hotKeyError.value = null;
    if (persist) {
      try {
        Database.instance.save('macPanelHotKey',
            {'keyCode': keyCode, 'modifiers': modifiers, 'label': label});
      } catch (_) {}
    }
    return true;
  }

  static Future<void> showPanel({CreateTask? task}) async {
    cancelAutoHide();
    if (presentation.value == 'settings') await rememberSettingsSize();
    presentation.value = 'panel';
    if (task != null) incoming.value = task;
    await _invoke('setPresentation',
        {'mode': 'panel', 'width': 620, 'height': _height, 'show': true});
    visible.value = true;
    focusRequests.value++;
  }

  /// Newly created downloads remain visible until the user dismisses the panel.
  /// Updating an already visible panel avoids reapplying the native window
  /// presentation (and stealing focus again for each task in a batch).
  static Future<void> showTaskResult(
      List<String> taskIds, String? error) async {
    cancelAutoHide();
    taskResult.value = PanelTaskResult(taskIds, error);
    if (!visible.value || presentation.value != 'panel') {
      await (_taskShow ??= showPanel().whenComplete(() => _taskShow = null));
    }
    if (error == null && taskIds.isNotEmpty) _flashAccepted();
  }

  static Future<void> showSettings({String section = 'general'}) async {
    cancelAutoHide();
    settingsSection.value = section;
    presentation.value = 'settings';
    final route = section == 'tasks' ? Routes.TASK : Routes.SETTING;
    if (Get.rootDelegate.currentConfiguration?.uri.path != route) {
      Get.rootDelegate.toNamed(route);
    }
    final arguments = <String, dynamic>{'mode': 'settings', 'show': true};
    if (!_settingsInitialized) {
      _settingsInitialized = true;
      try {
        final saved = Database.instance.get<Map<String, dynamic>>(
            'macPanelSettingsSize', (json) => Map<String, dynamic>.from(json));
        arguments['width'] = saved?['width'] ?? 900;
        arguments['height'] = saved?['height'] ?? 700;
      } catch (_) {
        arguments.addAll({'width': 900, 'height': 700});
      }
    }
    await _invoke('setPresentation', arguments);
    visible.value = true;
  }

  static Future<void> rememberSettingsSize() async {
    if (presentation.value != 'settings') return;
    final state = await _invoke('getState');
    if (state is! Map || state['mode'] != 'settings') return;
    final width = state['width'];
    final height = state['height'];
    if (width is! num ||
        height is! num ||
        !width.isFinite ||
        !height.isFinite ||
        width < 800 ||
        height < 560) return;
    try {
      Database.instance.save('macPanelSettingsSize',
          {'width': width.toDouble(), 'height': height.toDouble()});
    } catch (_) {}
  }

  static Future<void> toggle() async {
    if (visible.value && presentation.value == 'panel') {
      await hide();
    } else {
      await showPanel();
    }
  }

  static Future<void> hide() async {
    cancelAutoHide();
    taskResult.value = null;
    await _invoke('hide');
    visible.value = false;
  }

  static Future<void> resize(double height) async {
    final next = height.clamp(180.0, 760.0);
    if ((_height - next).abs() < 1) return;
    _height = next;
    if (presentation.value == 'panel') {
      await _invoke('resizePanel', {'height': next});
    }
  }

  /// Subtle trackpad haptic feedback for key Apple-style causal moments
  /// (alignment / generic / levelChange). Safe no-op outside macOS.
  static void haptic([String style = 'alignment']) {
    unawaited(_invoke('haptic', {'style': style}));
  }

  static Future<T> transient<T>(Future<T> Function() operation) async {
    _transientCount++;
    await _invoke('setTransient', {'active': true});
    try {
      return await operation();
    } finally {
      _transientCount--;
      await _invoke('setTransient', {'active': _transientCount > 0});
    }
  }

  static void cancelAutoHide() {
    _feedback?.cancel();
    accepted.value = false;
    _dismiss?.cancel();
    _dismiss = null;
    notice.value = null;
  }

  static void submitted() {
    cancelAutoHide();
    _flashAccepted();
    notice.value = '已加入下载';
    _dismiss = Timer(const Duration(milliseconds: 800), () {
      if (presentation.value == 'panel') hide();
    });
  }
}

import 'dart:async';
import 'dart:io';

import 'package:badges/badges.dart' as badges;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:gopeed/app/views/copy_button.dart';
import 'package:intl/intl.dart';
import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:gopeed/macos/mac_widgets.dart';
import 'package:gopeed/macos/mac_panel.dart';

import '../../../../api/api.dart' as api;
import '../../../../api/model/downloader_config.dart';
import '../../../../api/model/media_tools_status.dart';
import '../../../../core/common/start_config.dart';
import '../../../../i18n/message.dart';
import '../../../../util/input_formatter.dart';
import '../../../../util/locale_manager.dart';
import '../../../../util/log_util.dart';
import '../../../../util/message.dart';
import '../../../../util/package_info.dart';
import '../../../../util/scheme_register/scheme_register.dart';
import '../../../../util/release_updates.dart';
import '../../../../util/util.dart';
import '../../../views/check_list_view.dart';
import '../../../views/directory_selector.dart';
import '../../../views/open_in_new.dart';
import '../../../views/outlined_button_loading.dart';
import '../../../views/text_button_loading.dart';
import '../../app/controllers/app_controller.dart';
import '../controllers/setting_controller.dart';
import 'mac_settings_view.dart';
import 'mac_media_tools_editor.dart';
import 'api_endpoint_draft.dart';
import 'path_policy_editor.dart';
import '../../../../api/model/path_policy_config.dart';
import '../../../../identity/app_identity.dart';
import '../../../../theme/apple_motion.dart';
import '../../../../theme/liquid_glass.dart';

const _padding = SizedBox(height: 10);

class SettingView extends GetView<SettingController> {
  final String? section;
  final Rx<DownloaderConfig>? draft;
  final Rx<StartConfig>? startDraft;
  final Future<void> Function(String)? webhookTest;
  final Future<MediaToolsStatus> Function()? mediaToolsProbe;

  const SettingView(
      {Key? key,
      this.section,
      this.draft,
      this.startDraft,
      this.webhookTest,
      this.mediaToolsProbe})
      : assert((section == null) == (draft == null)),
        assert(section != 'api' || startDraft != null),
        super(key: key);

  // Helper function to get display name for a category
  static String _getCategoryDisplayName(DownloadCategory category) {
    if (category.nameKey != null && category.nameKey!.isNotEmpty) {
      return category.nameKey!.tr;
    }
    return category.name;
  }

  @override
  Widget build(BuildContext context) {
    if (Util.isMacos() && section == null) {
      return MacSettingsView(
          hotKeyEditor: const MacHotKeyEditor(),
          editorBuilder: (section, draft, startDraft) => SettingView(
              section: section,
              draft: draft,
              startDraft: startDraft,
              webhookTest: webhookTest,
              mediaToolsProbe: mediaToolsProbe));
    }
    final appController = Get.find<AppController>();
    final downloaderCfg = draft ?? appController.downloaderConfig;
    final startCfg = startDraft ?? appController.startConfig;
    final apiEndpoints = section == 'api'
        ? ApiEndpointDraft(
            defaultUnixAddress: () => Util.homePathJoin(AppIdentity.apiSocket))
        : null;

    Widget pathPolicyEditor(Rx<DownloaderConfig> config) => PathPolicyEditor(
        config: config.value.extra.pathPolicyV1 ?? PathPolicyConfig.disabled(),
        onChanged: (value) =>
            config.update((c) => c!.extra.pathPolicyV1 = value));

    Widget buildPathPolicy() => ListTile(
          title: Text('pathPolicyTitle'.tr),
          subtitle: Text('pathPolicyScope'.tr),
          trailing: const Icon(Icons.chevron_right),
          onTap: () async {
            var proposed = downloaderCfg.value.extra.pathPolicyV1 ??
                PathPolicyConfig.disabled();
            var saving = false;
            String? error;
            await showDialog<void>(
                context: context,
                builder: (dialogContext) => StatefulBuilder(
                    builder: (context, update) => PopScope(
                          canPop: !saving,
                          child: AlertDialog(
                            title: Text('pathPolicyTitle'.tr),
                            content: SizedBox(
                                width: 600,
                                child: SingleChildScrollView(
                                    child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                      AbsorbPointer(
                                          absorbing: saving,
                                          child: PathPolicyEditor(
                                              config: proposed,
                                              onChanged: (value) =>
                                                  proposed = value)),
                                      if (error != null) Text(error!),
                                    ]))),
                            actions: [
                              TextButton(
                                  onPressed: saving
                                      ? null
                                      : () => Navigator.pop(dialogContext),
                                  child: Text('cancel'.tr)),
                              TextButton(
                                  onPressed: saving || !proposed.editable
                                      ? null
                                      : () async {
                                          update(() {
                                            saving = true;
                                            error = null;
                                          });
                                          final current = appController
                                              .downloaderConfig.value;
                                          final previous =
                                              current.extra.pathPolicyV1;
                                          current.extra.pathPolicyV1 = proposed;
                                          try {
                                            await appController.saveConfig();
                                            appController.downloaderConfig
                                                .refresh();
                                            if (dialogContext.mounted)
                                              Navigator.pop(dialogContext);
                                          } catch (_) {
                                            current.extra.pathPolicyV1 =
                                                previous;
                                            if (dialogContext.mounted)
                                              update(() {
                                                saving = false;
                                                error =
                                                    'pathPolicySaveFailed'.tr;
                                              });
                                          }
                                        },
                                  child: Text('confirm'.tr)),
                            ],
                          ),
                        )));
          },
        );

    Timer? timer;
    Future<bool> debounceSave(
        {Future<String> Function()? check, bool needRestart = false}) {
      if (draft != null) {
        downloaderCfg.refresh();
        return Future.value(true);
      }
      var completer = Completer<bool>();
      timer?.cancel();
      timer = Timer(const Duration(milliseconds: 1000), () async {
        if (check != null) {
          final checkResult = await check();
          if (checkResult.isNotEmpty) {
            showErrorMessage(checkResult);
            completer.complete(false);
            return;
          }
        }
        appController
            .saveConfig()
            .then((_) => completer.complete(true))
            .onError(completer.completeError);
        if (needRestart) {
          showMessage('tip'.tr, 'effectAfterRestart'.tr);
        }
      });
      return completer.future;
    }

    // download basic config items start
    final buildDownloadDir = _buildConfigItem(
        'downloadDir', () => downloaderCfg.value.downloadDir, (Key key) {
      final downloadDirController =
          TextEditingController(text: downloaderCfg.value.downloadDir);

      // Update config only when editing is done (on focus lost or submit)
      void onEditComplete() {
        if (downloadDirController.text != downloaderCfg.value.downloadDir) {
          downloaderCfg.value.downloadDir = downloadDirController.text;
          if (Util.isDesktop()) {
            controller.clearTap();
          }
          debounceSave();
        }
      }

      return DirectorySelector(
        controller: downloadDirController,
        showLabel: false,
        showAndoirdToggle: true,
        allowEdit: true,
        showPlaceholderButton: true,
        inlineActions: Util.isMacos(),
        onEditComplete: onEditComplete,
      );
    });
    final buildMaxRunning = _buildConfigItem(
        'maxRunning', () => downloaderCfg.value.maxRunning.toString(),
        (Key key) {
      final maxRunningController = TextEditingController(
          text: downloaderCfg.value.maxRunning.toString());
      maxRunningController.addListener(() async {
        if (maxRunningController.text.isNotEmpty &&
            maxRunningController.text !=
                downloaderCfg.value.maxRunning.toString()) {
          downloaderCfg.value.maxRunning = int.parse(maxRunningController.text);

          await debounceSave();
        }
      });

      return TextField(
        key: key,
        focusNode: FocusNode(),
        controller: maxRunningController,
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          NumericalRangeFormatter(min: 1, max: 256),
        ],
      );
    });

    final buildDefaultDirectDownload =
        _buildConfigItem('defaultDirectDownload', () {
      return appController.downloaderConfig.value.extra.defaultDirectDownload
          ? 'on'.tr
          : 'off'.tr;
    }, (Key key) {
      return Container(
        alignment: Alignment.centerLeft,
        child: Switch(
          value:
              appController.downloaderConfig.value.extra.defaultDirectDownload,
          onChanged: (bool value) async {
            appController.downloaderConfig.update((val) {
              val!.extra.defaultDirectDownload = value;
            });
            await debounceSave();
          },
        ),
      );
    });

    final buildAutoStartTasks = _buildConfigItem('autoStartTasks', () {
      return appController.downloaderConfig.value.extra.autoStartTasks
          ? 'on'.tr
          : 'off'.tr;
    }, (Key key) {
      return Container(
        alignment: Alignment.centerLeft,
        child: Switch(
          value: appController.downloaderConfig.value.extra.autoStartTasks,
          onChanged: (bool value) async {
            appController.downloaderConfig.update((val) {
              val!.extra.autoStartTasks = value;
            });
            await debounceSave();
          },
        ),
      );
    });

    // AutoTorrent: Enable auto create BT tasks from .torrent files
    final buildAutoTorrentEnable = _buildConfigItem('autoTorrentEnable', () {
      return appController.downloaderConfig.value.autoTorrent.enable
          ? 'on'.tr
          : 'off'.tr;
    }, (Key key) {
      return Container(
        alignment: Alignment.centerLeft,
        child: Switch(
          value: appController.downloaderConfig.value.autoTorrent.enable,
          onChanged: (bool value) async {
            appController.downloaderConfig.update((val) {
              val!.autoTorrent.enable = value;
            });
            await debounceSave();
          },
        ),
      );
    });

    // AutoTorrent: Delete .torrent file after BT task creation
    final buildAutoTorrentDeleteAfterDownload =
        _buildConfigItem('autoTorrentDeleteAfterDownload', () {
      return appController
              .downloaderConfig.value.autoTorrent.deleteAfterDownload
          ? 'on'.tr
          : 'off'.tr;
    }, (Key key) {
      return Container(
        alignment: Alignment.centerLeft,
        child: Switch(
          value: appController
              .downloaderConfig.value.autoTorrent.deleteAfterDownload,
          onChanged: (bool value) async {
            appController.downloaderConfig.update((val) {
              val!.autoTorrent.deleteAfterDownload = value;
            });
            await debounceSave();
          },
        ),
      );
    });

    // New: Auto Delete Missing File Tasks
    final buildAutoDeleteMissingFileTasks =
        _buildConfigItem('autoDeleteMissingFileTasks', () {
      return appController.downloaderConfig.value.autoDeleteMissingFileTasks
          ? 'on'.tr
          : 'off'.tr;
    }, (Key key) {
      return Container(
        alignment: Alignment.centerLeft,
        child: Switch(
          value:
              appController.downloaderConfig.value.autoDeleteMissingFileTasks,
          onChanged: (bool value) async {
            appController.downloaderConfig.update((val) {
              val!.autoDeleteMissingFileTasks = value;
            });
            await debounceSave();
          },
        ),
      );
    });

    // Archive auto extract configuration
    final buildAutoExtract = _buildConfigItem('autoExtract', () {
      return appController.downloaderConfig.value.archive.autoExtract
          ? 'on'.tr
          : 'off'.tr;
    }, (Key key) {
      return Container(
        alignment: Alignment.centerLeft,
        child: Switch(
          value: appController.downloaderConfig.value.archive.autoExtract,
          onChanged: (bool value) async {
            appController.downloaderConfig.update((val) {
              val!.archive.autoExtract = value;
            });
            await debounceSave();
          },
        ),
      );
    });

    // Archive delete after extract configuration
    final buildDeleteAfterExtract = _buildConfigItem('deleteAfterExtract', () {
      return appController.downloaderConfig.value.archive.deleteAfterExtract
          ? 'on'.tr
          : 'off'.tr;
    }, (Key key) {
      return Container(
        alignment: Alignment.centerLeft,
        child: Switch(
          value:
              appController.downloaderConfig.value.archive.deleteAfterExtract,
          onChanged: (bool value) async {
            appController.downloaderConfig.update((val) {
              val!.archive.deleteAfterExtract = value;
            });
            await debounceSave();
          },
        ),
      );
    });

    // Download categories configuration
    buildDownloadCategories() {
      final categories = downloaderCfg.value.extra.downloadCategories
          .where((c) => !c.isDeleted) // Filter out deleted categories
          .toList();
      final tile = ListTile(
        title: Text('downloadCategories'.tr),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (categories.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'add'.tr,
                  style: TextStyle(color: Theme.of(context).hintColor),
                ),
              ),
            ...categories.map((category) {
              return Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _getCategoryDisplayName(category),
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          Text(
                            category.path,
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context).hintColor,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.edit,
                        size: 20,
                        color: Theme.of(context).hintColor,
                      ),
                      onPressed: () {
                        _showCategoryDialog(
                          context,
                          debounceSave,
                          downloaderCfg,
                          category: category,
                        );
                      },
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.delete,
                        size: 20,
                        color: Theme.of(context).hintColor,
                      ),
                      onPressed: () async {
                        // Show confirmation dialog
                        final confirmed = await showDialog<bool>(
                          context: context,
                          builder: (context) => AlertDialog(
                            title: Text('tip'.tr),
                            content: Text('confirmDelete'.tr),
                            actions: [
                              TextButton(
                                onPressed: () =>
                                    Navigator.of(context).pop(false),
                                child: Text('cancel'.tr),
                              ),
                              TextButton(
                                onPressed: () =>
                                    Navigator.of(context).pop(true),
                                child: Text('confirm'.tr),
                              ),
                            ],
                          ),
                        );

                        if (confirmed == true) {
                          if (category.isBuiltIn) {
                            // Mark built-in category as deleted instead of removing it
                            downloaderCfg.update((val) {
                              category.isDeleted = true;
                            });
                          } else {
                            // Remove custom categories completely
                            downloaderCfg.update((val) {
                              val!.extra.downloadCategories = val
                                  .extra.downloadCategories
                                  .where((c) => c != category)
                                  .toList();
                            });
                          }
                          debounceSave();
                        }
                      },
                    ),
                  ],
                ),
              );
            }),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: OutlinedButton.icon(
                icon: const Icon(Icons.add, size: 18),
                label: Text('add'.tr),
                onPressed: () {
                  _showCategoryDialog(
                    context,
                    debounceSave,
                    downloaderCfg,
                  );
                },
              ),
            ),
          ],
        ),
      );
      if (Util.isMacos()) {
        return ExpansionTile(
          key: const PageStorageKey('mac-download-categories'),
          tilePadding: const EdgeInsets.symmetric(horizontal: 14),
          childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
          maintainState: true,
          shape: const Border(),
          collapsedShape: const Border(),
          title: Text('downloadCategories'.tr,
              style: const TextStyle(fontSize: 13)),
          children: [tile.subtitle!],
        );
      }
      return tile;
    }

    buildBrowserExtension() {
      return ListTile(
        title: Text('browserExtension'.tr),
        subtitle: const OpenInNew(
          text: 'Chrome / Edge · kownload',
          url:
              'https://github.com/kbwumin13-sudo/kownload/tree/main/browser-media-extension',
        ),
      );
    }

    // Currently auto startup only support Windows and Linux
    final buildAutoStartup = !Util.isWindows() && !Util.isLinux()
        ? () => null
        : _buildConfigItem('launchAtStartup', () {
            return appController.autoStartup.value ? 'on'.tr : 'off'.tr;
          }, (Key key) {
            return Container(
              alignment: Alignment.centerLeft,
              child: Switch(
                value: appController.autoStartup.value,
                onChanged: (bool value) async {
                  try {
                    if (value) {
                      await launchAtStartup.enable();
                    } else {
                      await launchAtStartup.disable();
                    }
                    appController.autoStartup.value = value;
                  } catch (e) {
                    showErrorMessage(e);
                    logger.e('launchAtStartup fail', e);
                  }
                },
              ),
            );
          });

    // The launcher always remains available from the menu bar.
    final buildMenubarMode = !Util.isMacos()
        ? () => null
        : () => const ListTile(
              title: Text('菜单栏入口'),
              subtitle: Text('kownload 常驻菜单栏。点击图标或使用全局快捷键打开轻面板，添加下载或进入设置。'),
              trailing: Switch.adaptive(value: true, onChanged: null),
            );

    final buildDesktopNotification = !Util.isDesktop()
        ? () => null
        : _buildConfigItem('desktopNotification', () {
            return appController
                    .downloaderConfig.value.extra.desktopNotification
                ? 'on'.tr
                : 'off'.tr;
          }, (Key key) {
            return Container(
              alignment: Alignment.centerLeft,
              child: Switch(
                value: appController
                    .downloaderConfig.value.extra.desktopNotification,
                onChanged: (bool value) async {
                  appController.downloaderConfig.update((val) {
                    val!.extra.desktopNotification = value;
                  });
                  await debounceSave();
                },
              ),
            );
          });

    final mediaConfig = downloaderCfg.value.protocolConfig.media;
    final chinese = Get.locale?.languageCode == 'zh';
    final buildYtDlpPath = _buildConfigItem(
        chinese ? '视频解析工具路径' : 'Video resolver path',
        () => mediaConfig.ytDlpPath, (Key key) {
      return TextField(
        key: key,
        controller: TextEditingController(text: mediaConfig.ytDlpPath),
        decoration: const InputDecoration(hintText: 'yt-dlp'),
        onChanged: (value) {
          mediaConfig.ytDlpPath = value.trim();
          debounceSave();
        },
      );
    });
    final buildFfmpegPath = _buildConfigItem(
        chinese ? '音视频合并工具路径' : 'Media merger path',
        () => mediaConfig.ffmpegPath, (Key key) {
      return TextField(
        key: key,
        controller: TextEditingController(text: mediaConfig.ffmpegPath),
        decoration: const InputDecoration(hintText: 'ffmpeg'),
        onChanged: (value) {
          mediaConfig.ffmpegPath = value.trim();
          debounceSave();
        },
      );
    });
    final buildJsRuntimePath = _buildConfigItem(
        chinese ? 'JavaScript 运行工具路径' : 'JavaScript runtime path',
        () => mediaConfig.jsRuntimePath ?? '', (Key key) {
      return TextField(
        key: key,
        controller:
            TextEditingController(text: mediaConfig.jsRuntimePath ?? ''),
        decoration: InputDecoration(
            hintText: chinese ? '默认 Node 路径' : 'Default Node path'),
        onChanged: (value) {
          mediaConfig.jsRuntimePath =
              value.trim().isEmpty ? null : value.trim();
          debounceSave();
        },
      );
    });
    final buildMediaConnections = _buildConfigItem(
        chinese ? '分片并发数' : 'Concurrent fragments',
        () => mediaConfig.connections.toString(), (Key key) {
      return TextField(
        key: key,
        controller:
            TextEditingController(text: mediaConfig.connections.toString()),
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          NumericalRangeFormatter(min: 1, max: 16)
        ],
        onChanged: (value) {
          final number = int.tryParse(value);
          if (number != null) {
            mediaConfig.connections = number;
            debounceSave();
          }
        },
      );
    });

    // http config items start
    final httpConfig = downloaderCfg.value.protocolConfig.http;
    final buildHttpUa =
        _buildConfigItem('User-Agent', () => httpConfig.userAgent, (Key key) {
      final uaController = TextEditingController(text: httpConfig.userAgent);
      uaController.addListener(() async {
        if (uaController.text.isNotEmpty &&
            uaController.text != httpConfig.userAgent) {
          httpConfig.userAgent = uaController.text;

          await debounceSave();
        }
      });

      return TextField(
        key: key,
        focusNode: FocusNode(),
        controller: uaController,
      );
    });
    final buildHttpConnections = _buildConfigItem(
        'connections', () => httpConfig.connections.toString(), (Key key) {
      final connectionsController =
          TextEditingController(text: httpConfig.connections.toString());
      connectionsController.addListener(() async {
        if (connectionsController.text.isNotEmpty &&
            connectionsController.text != httpConfig.connections.toString()) {
          httpConfig.connections = int.parse(connectionsController.text);

          await debounceSave();
        }
      });

      return TextField(
        key: key,
        focusNode: FocusNode(),
        controller: connectionsController,
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          NumericalRangeFormatter(min: 1, max: 256),
        ],
      );
    });
    final buildHttpUseServerCtime = _buildConfigItem(
        'useServerCtime', () => httpConfig.useServerCtime ? 'on'.tr : 'off'.tr,
        (Key key) {
      return Container(
        alignment: Alignment.centerLeft,
        child: Switch(
          value: httpConfig.useServerCtime,
          onChanged: (bool value) {
            downloaderCfg.update((val) {
              val!.protocolConfig.http.useServerCtime = value;
            });
            debounceSave();
          },
        ),
      );
    });

    // bt config items start
    final btConfig = downloaderCfg.value.protocolConfig.bt;
    final btExtConfig = downloaderCfg.value.extra.bt;
    final buildBtListenPort = _buildConfigItem(
        'port', () => btConfig.listenPort.toString(), (Key key) {
      final listenPortController =
          TextEditingController(text: btConfig.listenPort.toString());
      listenPortController.addListener(() async {
        if (listenPortController.text.isNotEmpty &&
            listenPortController.text != btConfig.listenPort.toString()) {
          btConfig.listenPort = int.parse(listenPortController.text);

          await debounceSave();
        }
      });

      return TextField(
        key: key,
        focusNode: FocusNode(),
        controller: listenPortController,
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          NumericalRangeFormatter(min: 0, max: 65535),
        ],
      );
    });
    final buildBtTrackerSubscribeUrls = _buildConfigItem(
        'subscribeTracker',
        () => 'items'.trParams(
            {'count': btExtConfig.trackerSubscribeUrls.length.toString()}),
        (Key key) {
      final trackerUpdateController = OutlinedButtonLoadingController();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 200,
            child: CheckListView(
              items: allTrackerSubscribeUrls,
              checked: btExtConfig.trackerSubscribeUrls,
              onChanged: (value) {
                btExtConfig.trackerSubscribeUrls = value;

                debounceSave();
              },
            ),
          ),
          _padding,
          Row(
            children: [
              if (draft == null)
                OutlinedButtonLoading(
                  onPressed: () async {
                    trackerUpdateController.start();
                    try {
                      await appController.trackerUpdate();
                    } catch (e) {
                      showErrorMessage('subscribeFail'.tr);
                    } finally {
                      trackerUpdateController.stop();
                    }
                  },
                  controller: trackerUpdateController,
                  child: Text('update'.tr),
                ),
              Expanded(
                child: SwitchListTile(
                    controlAffinity: ListTileControlAffinity.leading,
                    value: btExtConfig.autoUpdateTrackers,
                    onChanged: (bool value) {
                      downloaderCfg.update((val) {
                        val!.extra.bt.autoUpdateTrackers = value;
                      });
                      debounceSave();
                    },
                    title: Text('updateDaily'.tr)),
              ),
            ],
          ),
          Text('lastUpdate'.trParams({
            'time': btExtConfig.lastTrackerUpdateTime != null
                ? DateFormat('yyyy-MM-dd HH:mm:ss')
                    .format(btExtConfig.lastTrackerUpdateTime!)
                : ''
          })),
        ],
      );
    });
    final buildBtTrackers = _buildConfigItem(
        'addTracker',
        () => 'items'
            .trParams({'count': btExtConfig.customTrackers.length.toString()}),
        (Key key) {
      final trackersController = TextEditingController(
          text: btExtConfig.customTrackers.join('\r\n').toString());
      return TextField(
        key: key,
        focusNode: FocusNode(),
        controller: trackersController,
        keyboardType: TextInputType.multiline,
        maxLines: 5,
        decoration: InputDecoration(
          hintText: 'addTrackerHit'.tr,
        ),
        onChanged: (value) async {
          btExtConfig.customTrackers = Util.textToLines(value);
          if (draft == null) {
            appController.refreshTrackers();
          } else {
            btConfig.trackers = [
              ...btExtConfig.subscribeTrackers,
              ...btExtConfig.customTrackers
            ];
          }

          await debounceSave();
        },
      );
    });
    final buildBtSeedConfig = _buildConfigItem('seedConfig',
        () => '${'seedKeep'.tr}(${btConfig.seedKeep ? 'on'.tr : 'off'.tr})',
        (Key key) {
      final seedRatioController =
          TextEditingController(text: btConfig.seedRatio.toString());
      seedRatioController.addListener(() {
        if (seedRatioController.text.isNotEmpty) {
          btConfig.seedRatio = double.parse(seedRatioController.text);
          debounceSave();
        }
      });
      final seedTimeController =
          TextEditingController(text: (btConfig.seedTime ~/ 60).toString());
      seedTimeController.addListener(() {
        if (seedTimeController.text.isNotEmpty) {
          btConfig.seedTime = int.parse(seedTimeController.text) * 60;
          debounceSave();
        }
      });
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
              value: btConfig.seedKeep,
              onChanged: (bool value) {
                downloaderCfg.update((val) {
                  val!.protocolConfig.bt.seedKeep = value;
                });
                debounceSave();
              },
              title: Text('seedKeep'.tr)),
          btConfig.seedKeep
              ? null
              : TextField(
                  controller: seedRatioController,
                  decoration: InputDecoration(
                    labelText: 'seedRatio'.tr,
                  ),
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(
                        RegExp(r'^\d+\.?\d{0,2}')),
                  ],
                ),
          btConfig.seedKeep
              ? null
              : TextField(
                  controller: seedTimeController,
                  decoration: InputDecoration(
                    labelText: 'seedTime'.tr,
                  ),
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    NumericalRangeFormatter(min: 0, max: 100000000),
                  ],
                ),
        ].where((e) => e != null).map((e) => e!).toList(),
      );
    });
    final buildBtDefaultClientConfig = !Util.isWindows()
        ? () => null
        : _buildConfigItem('setAsDefaultBtClient', () {
            return appController.downloaderConfig.value.extra.defaultBtClient
                ? 'on'.tr
                : 'off'.tr;
          }, (Key key) {
            return Container(
              alignment: Alignment.centerLeft,
              child: Switch(
                value:
                    appController.downloaderConfig.value.extra.defaultBtClient,
                onChanged: (bool value) async {
                  try {
                    if (value) {
                      registerDefaultTorrentClient();
                    } else {
                      unregisterDefaultTorrentClient();
                    }
                    appController.downloaderConfig.update((val) {
                      val!.extra.defaultBtClient = value;
                    });
                    await debounceSave();
                  } catch (e) {
                    showErrorMessage(e);
                    logger.e('register default torrent client fail', e);
                  }
                },
              ),
            );
          });

    // ed2k config items start
    final ed2kConfig = downloaderCfg.value.protocolConfig.ed2k;
    List<String> parseEd2kEntries(String value) {
      return value
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }

    String summarizeEd2kEntries(String value) {
      final entries = parseEd2kEntries(value);
      if (entries.isEmpty) {
        return 'notSet'.tr;
      }
      return 'items'.trParams({'count': entries.length.toString()});
    }

    String formatEd2kMultilineValue(String value) {
      return parseEd2kEntries(value).join('\r\n');
    }

    final buildEd2kListenPort = _buildConfigItem(
        'ed2kTcpPort', () => ed2kConfig.listenPort.toString(), (Key key) {
      final controller =
          TextEditingController(text: ed2kConfig.listenPort.toString());
      controller.addListener(() async {
        if (controller.text.isNotEmpty &&
            controller.text != ed2kConfig.listenPort.toString()) {
          ed2kConfig.listenPort = int.parse(controller.text);
          await debounceSave();
        }
      });

      return TextField(
        key: key,
        focusNode: FocusNode(),
        controller: controller,
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          NumericalRangeFormatter(min: 0, max: 65535),
        ],
      );
    });
    final buildEd2kUdpPort = _buildConfigItem(
        'ed2kUdpPort', () => ed2kConfig.udpPort.toString(), (Key key) {
      final controller =
          TextEditingController(text: ed2kConfig.udpPort.toString());
      controller.addListener(() async {
        if (controller.text.isNotEmpty &&
            controller.text != ed2kConfig.udpPort.toString()) {
          ed2kConfig.udpPort = int.parse(controller.text);
          await debounceSave();
        }
      });

      return TextField(
        key: key,
        focusNode: FocusNode(),
        controller: controller,
        keyboardType: TextInputType.number,
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          NumericalRangeFormatter(min: 0, max: 65535),
        ],
      );
    });
    final buildEd2kServerAddr = _buildConfigItem(
        'ed2kServerList', () => summarizeEd2kEntries(ed2kConfig.serverAddr),
        (Key key) {
      final controller = TextEditingController(
          text: formatEd2kMultilineValue(ed2kConfig.serverAddr));
      return TextField(
        key: key,
        focusNode: FocusNode(),
        controller: controller,
        keyboardType: TextInputType.multiline,
        maxLines: 5,
        decoration: InputDecoration(
          hintText: 'ed2kServersHint'.tr,
          helperText: 'ed2kOnePerLine'.tr,
        ),
        onChanged: (value) async {
          ed2kConfig.serverAddr = Util.textToLines(value).join(',');
          await debounceSave();
        },
      );
    });
    final buildEd2kServerMet = _buildConfigItem(
        'ed2kServerMet', () => summarizeEd2kEntries(ed2kConfig.serverMet),
        (Key key) {
      final controller = TextEditingController(
          text: formatEd2kMultilineValue(ed2kConfig.serverMet));
      return TextField(
        key: key,
        focusNode: FocusNode(),
        controller: controller,
        keyboardType: TextInputType.multiline,
        maxLines: 4,
        decoration: InputDecoration(
          hintText: 'ed2kServerMetHint'.tr,
          helperText: 'ed2kOnePerLine'.tr,
        ),
        onChanged: (value) async {
          ed2kConfig.serverMet = Util.textToLines(value).join(',');
          await debounceSave();
        },
      );
    });
    final buildEd2kNodesDat = _buildConfigItem(
        'ed2kNodesDat', () => summarizeEd2kEntries(ed2kConfig.nodesDat),
        (Key key) {
      final controller = TextEditingController(
          text: formatEd2kMultilineValue(ed2kConfig.nodesDat));
      return TextField(
        key: key,
        focusNode: FocusNode(),
        controller: controller,
        keyboardType: TextInputType.multiline,
        maxLines: 4,
        decoration: InputDecoration(
          hintText: 'ed2kNodesDatHint'.tr,
          helperText: 'ed2kOnePerLine'.tr,
        ),
        onChanged: (value) async {
          ed2kConfig.nodesDat = Util.textToLines(value).join(',');
          await debounceSave();
        },
      );
    });

    // ui config items start
    final buildTheme = _buildConfigItem(
        'theme',
        () => _getThemeName(downloaderCfg.value.extra.themeMode),
        (Key key) => DropdownButton<String>(
              key: key,
              value: downloaderCfg.value.extra.themeMode,
              onChanged: (value) async {
                downloaderCfg.update((val) {
                  val?.extra.themeMode = value!;
                });
                Get.changeThemeMode(ThemeMode.values.byName(value!));
                controller.clearTap();

                await debounceSave();
              },
              items: ThemeMode.values
                  .map((e) => DropdownMenuItem<String>(
                        value: e.name,
                        child: Text(_getThemeName(e.name)),
                      ))
                  .toList(),
            ));
    final buildLocale = _buildConfigItem(
        'locale',
        () => messages.keys[downloaderCfg.value.extra.locale]!['label']!,
        (Key key) => DropdownButton<String>(
              key: key,
              value: downloaderCfg.value.extra.locale,
              isDense: true,
              onChanged: (value) async {
                downloaderCfg.update((val) {
                  val!.extra.locale = value!;
                });
                Get.updateLocale(toLocale(value!));
                controller.clearTap();

                await debounceSave();
              },
              items: messages.keys.keys
                  .map((e) => DropdownMenuItem<String>(
                        value: e,
                        child: Text(messages.keys[e]!['label']!),
                      ))
                  .toList(),
            ));

    // about config items start
    buildHomepage() {
      const homePage = 'https://github.com/kbwumin13-sudo/kownload';
      return ListTile(
        title: Text('homepage'.tr),
        subtitle: const Text(homePage),
        onTap: () {
          launchUrl(Uri.parse(homePage), mode: LaunchMode.externalApplication);
        },
      );
    }

    buildVersion() {
      var hasNewVersion = controller.latestVersion.value != null;
      return ListTile(
        title: hasNewVersion
            ? badges.Badge(
                position: badges.BadgePosition.topStart(start: 36),
                child: Text('version'.tr))
            : Text('version'.tr),
        subtitle: Text('${packageInfo.version} (${packageInfo.buildNumber})'),
        onTap: () {
          if (hasNewVersion) {
            showUpdateDialog(context, controller.latestVersion.value!);
          }
        },
      );
    }

    final buildAutoCheckUpdate = _buildConfigItem(
        'notifyWhenNewVersion',
        () =>
            downloaderCfg.value.extra.notifyWhenNewVersion ? 'on'.tr : 'off'.tr,
        (Key key) {
      return Container(
        alignment: Alignment.centerLeft,
        child: Switch(
          value: downloaderCfg.value.extra.notifyWhenNewVersion,
          onChanged: (bool value) async {
            downloaderCfg.update((val) {
              val!.extra.notifyWhenNewVersion = value;
            });
            await debounceSave();
          },
        ),
      );
    });

    buildThanks() {
      const thankPage =
          'https://github.com/kbwumin13-sudo/kownload/graphs/contributors';
      return ListTile(
        title: Text('thanks'.tr),
        subtitle: Text('thanksDesc'.tr),
        onTap: () {
          launchUrl(Uri.parse(thankPage), mode: LaunchMode.externalApplication);
        },
      );
    }

    // advanced config proxy items start
    final buildProxy = _buildConfigItem(
      'proxy',
      () {
        final proxy = downloaderCfg.value.proxy;
        switch (proxy.proxyMode) {
          case ProxyModeEnum.noProxy:
            return 'noProxy'.tr;
          case ProxyModeEnum.systemProxy:
            return 'systemProxy'.tr;
          case ProxyModeEnum.customProxy:
            return '${proxy.scheme}://${proxy.host}';
        }
      },
      (Key key) {
        final proxy = downloaderCfg.value.proxy;
        final mode = SizedBox(
          width: 150,
          child: DropdownButtonFormField<ProxyModeEnum>(
            isExpanded: true,
            value: proxy.proxyMode,
            onChanged: (value) async {
              if (value != null && value != proxy.proxyMode) {
                proxy.proxyMode = value;
                downloaderCfg.update((val) {
                  val!.proxy = proxy;
                });

                await debounceSave();
              }
            },
            items: [
              DropdownMenuItem<ProxyModeEnum>(
                value: ProxyModeEnum.noProxy,
                child: Text('noProxy'.tr),
              ),
              DropdownMenuItem<ProxyModeEnum>(
                value: ProxyModeEnum.systemProxy,
                child: Text('systemProxy'.tr),
              ),
              DropdownMenuItem<ProxyModeEnum>(
                value: ProxyModeEnum.customProxy,
                child: Text('customProxy'.tr),
              ),
            ],
          ),
        );

        final scheme = SizedBox(
          width: 150,
          child: DropdownButtonFormField<String>(
            isExpanded: true,
            value: const ['http', 'https', 'socks5'].contains(proxy.scheme)
                ? proxy.scheme
                : null,
            hint: Text(proxy.scheme.isEmpty ? 'scheme'.tr : proxy.scheme),
            onChanged: (value) async {
              if (value != null && value != proxy.scheme) {
                proxy.scheme = value;

                await debounceSave();
              }
            },
            items: const [
              DropdownMenuItem<String>(
                value: 'http',
                child: Text('HTTP'),
              ),
              DropdownMenuItem<String>(
                value: 'https',
                child: Text('HTTPS'),
              ),
              DropdownMenuItem<String>(
                value: 'socks5',
                child: Text('SOCKS5'),
              ),
            ],
          ),
        );

        final arr = proxy.host.split(':');
        var host = '';
        var port = '';
        if (arr.length > 1) {
          host = arr[0];
          port = arr[1];
        }

        final ipController = TextEditingController(text: host);
        final portController = TextEditingController(text: port);
        updateAddress() async {
          final newAddress = '${ipController.text}:${portController.text}';
          if (newAddress != startCfg.value.address) {
            proxy.host = newAddress;

            await debounceSave();
          }
        }

        ipController.addListener(updateAddress);
        portController.addListener(updateAddress);
        final server = Row(children: [
          Flexible(
            child: TextFormField(
              controller: ipController,
              decoration: InputDecoration(
                labelText: 'server'.tr,
                contentPadding: const EdgeInsets.all(0.0),
              ),
            ),
          ),
          const Padding(padding: EdgeInsets.only(left: 10)),
          Flexible(
            child: TextFormField(
              controller: portController,
              decoration: InputDecoration(
                labelText: 'port'.tr,
                contentPadding: const EdgeInsets.all(0.0),
              ),
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                NumericalRangeFormatter(min: 0, max: 65535),
              ],
            ),
          ),
        ]);

        final usrController = TextEditingController(text: proxy.usr);
        final pwdController = TextEditingController(text: proxy.pwd);

        updateAuth() async {
          if (usrController.text != proxy.usr ||
              pwdController.text != proxy.pwd) {
            proxy.usr = usrController.text;
            proxy.pwd = pwdController.text;

            await debounceSave();
          }
        }

        usrController.addListener(updateAuth);
        pwdController.addListener(updateAuth);

        final auth = Row(children: [
          Flexible(
            child: TextFormField(
              controller: usrController,
              decoration: InputDecoration(
                labelText: 'username'.tr,
                contentPadding: const EdgeInsets.all(0.0),
              ),
            ),
          ),
          const Padding(padding: EdgeInsets.only(left: 10)),
          Flexible(
            child: TextFormField(
              controller: pwdController,
              decoration: InputDecoration(
                labelText: 'password'.tr,
                contentPadding: const EdgeInsets.all(0.0),
              ),
              obscureText: true,
            ),
          ),
        ]);

        List<Widget> customView() {
          if (proxy.proxyMode != ProxyModeEnum.customProxy) {
            return [];
          }
          return [scheme, server, auth];
        }

        return Form(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: _addPadding([
              mode,
              ...customView(),
            ]),
          ),
        );
      },
    );

    // advanced config GitHub mirror items start
    final buildGithubMirror = _buildConfigItem(
      'githubMirror',
      () => downloaderCfg.value.extra.githubMirror.enabled ? 'on'.tr : 'off'.tr,
      (Key key) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'githubMirrorEnable'.tr,
                  style: Theme.of(Get.context!).textTheme.bodyMedium,
                ),
                const Spacer(),
                Switch(
                  value: downloaderCfg.value.extra.githubMirror.enabled,
                  onChanged: (value) {
                    downloaderCfg.update((val) {
                      val!.extra.githubMirror.enabled = value;
                    });
                    debounceSave();
                  },
                ),
              ],
            ),
            _padding,
            Text(
              'githubMirrorDesc'.tr,
              style: Theme.of(Get.context!).textTheme.bodySmall,
            ),
            _padding,
            // List of existing GitHub mirrors
            ...downloaderCfg.value.extra.githubMirror.mirrors
                .where((m) => !m.isDeleted)
                .toList()
                .asMap()
                .entries
                .map((entry) {
              // Get the original index in the full list
              final mirror = entry.value;
              final index = downloaderCfg.value.extra.githubMirror.mirrors
                  .indexOf(mirror);
              return Padding(
                padding: const EdgeInsets.only(bottom: 8.0),
                child: Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              mirror.url,
                              style:
                                  Theme.of(Get.context!).textTheme.bodyMedium,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.edit, size: 20),
                      tooltip: 'edit'.tr,
                      onPressed: () {
                        _showGithubMirrorDialog(
                            index: index, initialMirror: mirror);
                      },
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete, size: 20),
                      tooltip: 'delete'.tr,
                      onPressed: () async {
                        // Show confirmation dialog
                        final confirmed = await showDialog<bool>(
                          context: context,
                          builder: (context) => AlertDialog(
                            title: Text('tip'.tr),
                            content: Text('confirmDelete'.tr),
                            actions: [
                              TextButton(
                                onPressed: () =>
                                    Navigator.of(context).pop(false),
                                child: Text('cancel'.tr),
                              ),
                              TextButton(
                                onPressed: () =>
                                    Navigator.of(context).pop(true),
                                child: Text('confirm'.tr),
                              ),
                            ],
                          ),
                        );
                        if (confirmed != true) return;

                        if (mirror.isBuiltIn) {
                          // Mark built-in mirror as deleted (logical delete)
                          downloaderCfg.update((val) {
                            mirror.isDeleted = true;
                          });
                        } else {
                          // Remove custom mirrors completely (physical delete)
                          final mirrors = List<GithubMirror>.from(
                              downloaderCfg.value.extra.githubMirror.mirrors);
                          mirrors.removeAt(index);
                          downloaderCfg.update((val) {
                            val!.extra.githubMirror.mirrors = mirrors;
                          });
                        }
                        await debounceSave();
                      },
                    ),
                  ],
                ),
              );
            }),
            _padding,
            // Add button
            OutlinedButton.icon(
              onPressed: () {
                _showGithubMirrorDialog();
              },
              icon: const Icon(Icons.add),
              label: Text('add'.tr),
            ),
          ],
        );
      },
    );

    // advanced config API items start
    final buildApiProtocol = _buildConfigItem(
      'protocol',
      () => startCfg.value.network == 'tcp'
          ? 'TCP ${startCfg.value.address}'
          : 'Unix',
      (Key key) {
        final items = <Widget>[
          SizedBox(
            width: 80,
            child: DropdownButtonFormField<String>(
              isExpanded: true,
              value: startCfg.value.network,
              onChanged: Util.isDesktop() || Util.isAndroid()
                  ? (value) async {
                      if (value == null) return;
                      if (apiEndpoints != null) {
                        await apiEndpoints.select(startCfg.value, value);
                        startCfg.refresh();
                      } else {
                        startCfg.update((val) {
                          val!.network = value;
                        });
                      }
                      await debounceSave(needRestart: true);
                    }
                  : null,
              items: [
                const DropdownMenuItem<String>(
                  value: 'tcp',
                  child: Text('TCP'),
                ),
                Util.supportUnixSocket()
                    ? const DropdownMenuItem<String>(
                        value: 'unix',
                        child: Text('Unix'),
                      )
                    : null,
              ].where((e) => e != null).map((e) => e!).toList(),
            ),
          )
        ];
        if ((Util.isDesktop() || Util.isAndroid()) &&
            startCfg.value.network == 'tcp') {
          final arr = startCfg.value.address.split(':');
          var ip = '127.0.0.1';
          var port = '0';
          if (apiEndpoints != null) {
            final fields = ApiEndpointDraft.tcpFields(startCfg.value.address);
            ip = fields?.$1 ?? '';
            port = fields?.$2 ?? '';
          } else if (arr.length > 1) {
            ip = arr[0];
            port = arr[1];
          }

          final ipController = TextEditingController(text: ip);
          final portController = TextEditingController(text: port);
          updateAddress() async {
            if (apiEndpoints == null &&
                (ipController.text.isEmpty || portController.text.isEmpty)) {
              return;
            }
            final newAddress = apiEndpoints == null
                ? '${ipController.text}:${portController.text}'
                : ApiEndpointDraft.tcpAddress(
                    ipController.text, portController.text);
            if (newAddress != startCfg.value.address) {
              startCfg.value.address = newAddress;

              final saved = await debounceSave(
                  check: () async {
                    // Check if address already in use
                    final configIp = ipController.text;
                    final configPort = int.parse(portController.text);
                    if (configPort == 0) {
                      return '';
                    }
                    try {
                      final socket = await Socket.connect(configIp, configPort,
                          timeout: const Duration(seconds: 3));
                      socket.close();
                      return 'portInUse'
                          .trParams({'port': configPort.toString()});
                    } catch (e) {
                      return '';
                    }
                  },
                  needRestart: true);

              // If save failed, restore the old address
              if (!saved) {
                final oldAddress =
                    (await appController.loadStartConfig()).address;
                startCfg.update((val) async {
                  val!.address = oldAddress;
                });
              }
            }
          }

          ipController.addListener(updateAddress);
          portController.addListener(updateAddress);
          items.addAll([
            const Padding(padding: EdgeInsets.only(left: 20)),
            Flexible(
              child: TextFormField(
                controller: ipController,
                decoration: const InputDecoration(
                  labelText: 'IP',
                  contentPadding: EdgeInsets.all(0.0),
                ),
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(
                      apiEndpoints == null ? '[0-9.]' : '[A-Za-z0-9._-]')),
                ],
              ),
            ),
            const Padding(padding: EdgeInsets.only(left: 10)),
            Flexible(
              child: TextFormField(
                controller: portController,
                decoration: InputDecoration(
                  labelText: 'port'.tr,
                  contentPadding: const EdgeInsets.all(0.0),
                ),
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  NumericalRangeFormatter(min: 0, max: 65535),
                ],
              ),
            ),
          ]);
        }

        if (apiEndpoints != null && startCfg.value.network == 'unix') {
          items.addAll([
            const SizedBox(width: 20),
            Flexible(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  TextFormField(
                    key: const ValueKey('api-unix-address'),
                    controller:
                        TextEditingController(text: startCfg.value.address),
                    readOnly: true,
                    decoration: const InputDecoration(
                        labelText: 'Unix socket（只读）',
                        contentPadding: EdgeInsets.zero),
                  ),
                  const Text('已有自定义地址仅展示、未验证；无改动保存不会写回。切回 Unix 使用应用专用 IPC 路径。',
                      style: TextStyle(fontSize: 11)),
                  MacButton(
                      key: const ValueKey('api-use-managed-unix'),
                      onPressed: () async {
                        await apiEndpoints.useManagedUnix(startCfg.value);
                        startCfg.refresh();
                      },
                      child: const Text('使用应用 IPC 路径')),
                ])),
          ]);
        }
        return Form(
          child: Row(
            children: items,
          ),
        );
      },
    );
    final buildApiToken = _buildConfigItem('apiToken',
        () => startCfg.value.apiToken.isEmpty ? 'notSet'.tr : 'set'.tr,
        (Key key) {
      final apiTokenController =
          TextEditingController(text: startCfg.value.apiToken);
      apiTokenController.addListener(() async {
        if (apiTokenController.text != startCfg.value.apiToken) {
          startCfg.value.apiToken = apiTokenController.text;

          await debounceSave(needRestart: true);
        }
      });
      return TextField(
        key: key,
        obscureText: true,
        controller: apiTokenController,
        focusNode: FocusNode(),
      );
    });

    // advanced config webhook items
    final buildWebhook = _buildConfigItem(
      'webhook',
      () => downloaderCfg.value.webhook.enable ? 'on'.tr : 'off'.tr,
      (Key key) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'webhookEnable'.tr,
                  style: Theme.of(Get.context!).textTheme.bodyMedium,
                ),
                const Spacer(),
                Switch(
                  value: downloaderCfg.value.webhook.enable,
                  onChanged: (value) {
                    downloaderCfg.update((val) {
                      val!.webhook.enable = value;
                    });
                    debounceSave();
                  },
                ),
              ],
            ),
            _padding,
            Text(
              'webhookDesc'.tr,
              style: Theme.of(Get.context!).textTheme.bodySmall,
            ),
            _padding,
            // List of existing webhook URLs
            ...downloaderCfg.value.webhook.urls.asMap().entries.map((entry) {
              final index = entry.key;
              final url = entry.value;
              return Padding(
                padding: const EdgeInsets.only(bottom: 8.0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        url,
                        style: Theme.of(Get.context!).textTheme.bodyMedium,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.edit, size: 20),
                      tooltip: 'edit'.tr,
                      onPressed: () {
                        _showWebhookDialog(index: index, initialUrl: url);
                      },
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete, size: 20),
                      tooltip: 'delete'.tr,
                      onPressed: () async {
                        // Create new list to avoid unmodifiable list error
                        final urls =
                            List<String>.from(downloaderCfg.value.webhook.urls);
                        urls.removeAt(index);
                        downloaderCfg.update((val) {
                          val!.webhook.urls = urls;
                        });
                        await debounceSave();
                      },
                    ),
                  ],
                ),
              );
            }),
            _padding,
            // Add button
            OutlinedButton.icon(
              onPressed: () {
                _showWebhookDialog();
              },
              icon: const Icon(Icons.add),
              label: Text('add'.tr),
            ),
          ],
        );
      },
    );

    // advanced config script items
    final buildScript = _buildConfigItem(
      'script',
      () => downloaderCfg.value.script.enable ? 'on'.tr : 'off'.tr,
      (Key key) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'scriptEnable'.tr,
                  style: Theme.of(Get.context!).textTheme.bodyMedium,
                ),
                const Spacer(),
                Switch(
                  value: downloaderCfg.value.script.enable,
                  onChanged: (value) {
                    downloaderCfg.update((val) {
                      val!.script.enable = value;
                    });
                    debounceSave();
                  },
                ),
              ],
            ),
            _padding,
            Text(
              'scriptDesc'.tr,
              style: Theme.of(Get.context!).textTheme.bodySmall,
            ),
            _padding,
            // List of existing script paths
            ...downloaderCfg.value.script.paths.asMap().entries.map((entry) {
              final index = entry.key;
              final path = entry.value;
              return Padding(
                padding: const EdgeInsets.only(bottom: 8.0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        path,
                        style: Theme.of(Get.context!).textTheme.bodyMedium,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.edit, size: 20),
                      tooltip: 'edit'.tr,
                      onPressed: () {
                        _showScriptDialog(index: index, initialPath: path);
                      },
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete, size: 20),
                      tooltip: 'delete'.tr,
                      onPressed: () async {
                        // Create new list to avoid unmodifiable list error
                        final paths =
                            List<String>.from(downloaderCfg.value.script.paths);
                        paths.removeAt(index);
                        downloaderCfg.update((val) {
                          val!.script.paths = paths;
                        });
                        await debounceSave();
                      },
                    ),
                  ],
                ),
              );
            }),
            _padding,
            // Add button
            OutlinedButton.icon(
              onPressed: () {
                _showScriptDialog();
              },
              icon: const Icon(Icons.add),
              label: Text('add'.tr),
            ),
          ],
        );
      },
    );

    // advanced config log items start
    buildLogsDir() {
      return ListTile(
          title: Text("logDirectory".tr),
          subtitle: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  controller: TextEditingController(text: logsDir()),
                  enabled: false,
                  readOnly: true,
                ),
              ),
              Util.isDesktop()
                  ? IconButton(
                      icon: const Icon(Icons.folder_open),
                      onPressed: () {
                        launchUrl(Uri.file(logsDir()));
                      },
                    )
                  : CopyButton(logsDir()),
            ],
          ));
    }

    // The macOS sheet reuses these exact editors against an in-memory draft.
    // These editors do not persist changes until the sheet saves the draft.
    if (section != null) {
      return Obx(() {
        final rows = switch (section) {
          'media' => [
              MacMediaToolsEditor(draft: mediaConfig, probe: mediaToolsProbe),
              buildMediaConnections(),
            ],
          'http' => [
              buildHttpUa(),
              buildHttpConnections(),
              buildHttpUseServerCtime()
            ],
          'bt' => [
              buildBtListenPort(),
              buildBtTrackerSubscribeUrls(),
              buildBtTrackers(),
              buildBtSeedConfig()
            ],
          'ed2k' => [
              buildEd2kListenPort(),
              buildEd2kUdpPort(),
              buildEd2kServerAddr(),
              buildEd2kServerMet(),
              buildEd2kNodesDat()
            ],
          'proxy' => [buildProxy()],
          'api' => [
              buildApiProtocol(),
              if (startCfg.value.network == 'tcp') buildApiToken(),
              const Padding(
                  padding: EdgeInsets.all(14),
                  child: Text('保存后下次启动生效，不会自动重启服务。'))
            ],
          'webhook' => [buildWebhook()],
          'script' => [buildScript()],
          'mirrors' => [buildGithubMirror()],
          'pathPolicy' => [pathPolicyEditor(downloaderCfg)],
          _ => throw StateError('Unknown settings section: $section'),
        };
        return Column(mainAxisSize: MainAxisSize.min, children: rows);
      });
    }

    return Obx(() {
      final palette = LiquidPalette.of(context);
      final topInset = MediaQuery.of(context).padding.top;
      final isNarrow = MediaQuery.sizeOf(context).width < 600;
      final activeTab = controller.tabIndex.value;

      Widget settingsGroup(String heading, List<Widget?> rows) {
        final visible = rows.whereType<Widget>().toList();
        if (visible.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(bottom: 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 12, bottom: 6),
                child: Text(
                  heading,
                  style: LiquidType.sectionLabel(palette.secondary),
                ),
              ),
              Container(
                decoration: BoxDecoration(
                  color: palette.cardGlass,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: palette.hairline, width: .6),
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    for (var i = 0; i < visible.length; i++) ...[
                      if (i > 0)
                        Padding(
                          padding: const EdgeInsets.only(left: 16),
                          child: Divider(
                            color: palette.hairline,
                            height: 1,
                            thickness: .5,
                          ),
                        ),
                      visible[i],
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      }

      Widget scrollablePage(Key key, List<Widget> children) =>
          SingleChildScrollView(
            key: key,
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            padding: EdgeInsets.fromLTRB(
              isNarrow ? 14 : 24,
              18,
              isNarrow ? 14 : 24,
              isNarrow ? 96 : 28,
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
          );

      return GestureDetector(
        onTap: () {
          controller.clearTap();
        },
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: Column(
            children: [
              Container(
                padding: EdgeInsets.fromLTRB(20, topInset + 10, 20, 10),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: palette.hairline, width: .5),
                  ),
                ),
                child: Row(
                  children: [
                    AppleSegmentedControl<int>(
                      height: 28,
                      compact: true,
                      radius: 999,
                      itemPadding: const EdgeInsets.symmetric(horizontal: 14),
                      selectedValue: activeTab,
                      selectedForeground: palette.text,
                      unselectedForeground: palette.secondary,
                      onChanged: (next) => controller.tabIndex.value = next,
                      items: [
                        AppleSegmentItem<int>(
                          value: 0,
                          child: Text('basic'.tr),
                        ),
                        AppleSegmentItem<int>(
                          value: 1,
                          child: Text('advanced'.tr),
                        ),
                      ],
                    ),
                    const Spacer(),
                  ],
                ),
              ),
              Expanded(
                child: AppleDirectionalSwitcher(
                  index: activeTab,
                  child: activeTab == 0
                      ? scrollablePage(
                          const ValueKey('setting-tab-basic'),
                          [
                            settingsGroup('general'.tr, [
                              buildDownloadDir(),
                              buildDownloadCategories(),
                              buildPathPolicy(),
                              buildMaxRunning(),
                              buildDefaultDirectDownload(),
                              buildAutoStartTasks(),
                              buildAutoTorrentEnable(),
                              if (appController
                                  .downloaderConfig.value.autoTorrent.enable)
                                buildAutoTorrentDeleteAfterDownload(),
                              buildAutoDeleteMissingFileTasks(),
                              buildBrowserExtension(),
                              buildAutoStartup(),
                              buildMenubarMode(),
                              buildDesktopNotification(),
                            ]),
                            settingsGroup('archives'.tr, [
                              buildAutoExtract(),
                              if (appController
                                  .downloaderConfig.value.archive.autoExtract)
                                buildDeleteAfterExtract(),
                            ]),
                            settingsGroup('HTTP', [
                              buildHttpUa(),
                              buildHttpConnections(),
                              buildHttpUseServerCtime(),
                            ]),
                            settingsGroup(
                              chinese ? '媒体下载' : 'Media downloads',
                              [
                                buildYtDlpPath(),
                                buildFfmpegPath(),
                                buildJsRuntimePath(),
                                buildMediaConnections(),
                              ],
                            ),
                            settingsGroup('BitTorrent', [
                              buildBtListenPort(),
                              buildBtTrackerSubscribeUrls(),
                              buildBtTrackers(),
                              buildBtSeedConfig(),
                              buildBtDefaultClientConfig(),
                            ]),
                            settingsGroup('ed2k'.tr, [
                              buildEd2kListenPort(),
                              buildEd2kUdpPort(),
                              buildEd2kServerAddr(),
                              buildEd2kServerMet(),
                              buildEd2kNodesDat(),
                            ]),
                            settingsGroup('ui'.tr, [
                              buildTheme(),
                              buildLocale(),
                            ]),
                            settingsGroup('about'.tr, [
                              buildHomepage(),
                              buildVersion(),
                              buildAutoCheckUpdate(),
                              buildThanks(),
                            ]),
                          ],
                        )
                      : scrollablePage(
                          const ValueKey('setting-tab-advanced'),
                          [
                            settingsGroup('network'.tr, [
                              buildProxy(),
                              buildGithubMirror(),
                            ]),
                            settingsGroup('API', [
                              buildApiProtocol(),
                              Util.isDesktop() &&
                                      startCfg.value.network == 'tcp'
                                  ? buildApiToken()
                                  : null,
                            ]),
                            settingsGroup('developer'.tr, [
                              buildWebhook(),
                              if (Util.isDesktop()) buildScript(),
                              buildLogsDir(),
                            ]),
                          ],
                        ),
                ),
              ),
            ],
          ),
        ),
      );
    });
  }

  Future<void> _saveNestedSettings(AppController appController) async {
    if (draft != null) {
      draft!.refresh();
    } else {
      await appController.saveConfig();
    }
  }

  void _showWebhookDialog({int? index, String? initialUrl}) {
    final urlController = TextEditingController(text: initialUrl ?? '');
    final testController = OutlinedButtonLoadingController();
    final saveController = TextButtonLoadingController();
    final appController = Get.find<AppController>();
    final downloaderCfg = draft ?? appController.downloaderConfig;
    final isEdit = index != null;
    final formKey = GlobalKey<FormState>();
    String? testMessage;

    showDialog(
      context: Get.context!,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(isEdit ? 'edit'.tr : 'add'.tr),
          content: Form(
            key: formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: urlController,
                  decoration: InputDecoration(
                    hintText: 'webhookUrlHint'.tr,
                  ),
                  keyboardType: TextInputType.url,
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return 'required'.tr;
                    }
                    final url = value.trim().toLowerCase();
                    if (!url.startsWith('http://') &&
                        !url.startsWith('https://')) {
                      return 'urlInvalid'.tr;
                    }
                    try {
                      Uri.parse(value.trim());
                    } catch (e) {
                      return 'urlInvalid'.tr;
                    }
                    return null;
                  },
                ),
                if (testMessage != null)
                  Text(testMessage!,
                      key: const ValueKey('webhook-test-result')),
              ],
            ),
          ),
          actionsAlignment: MainAxisAlignment.spaceBetween,
          actions: [
            // Test button on the left
            Padding(
              padding: const EdgeInsets.only(left: 16.0),
              child: OutlinedButtonLoading(
                controller: testController,
                onPressed: () async {
                  if (!formKey.currentState!.validate()) {
                    return;
                  }
                  final url = urlController.text.trim();
                  if (url.isEmpty) return;
                  testController.start();
                  try {
                    await (webhookTest ?? api.testWebhook)(url);
                    if (draft != null) {
                      if (dialogContext.mounted) {
                        update(() => testMessage = 'webhookTestSuccess'.tr);
                      }
                    } else {
                      showMessage('tip'.tr, 'webhookTestSuccess'.tr);
                    }
                  } catch (e) {
                    if (draft != null) {
                      if (dialogContext.mounted) {
                        update(() => testMessage = 'webhookTestFail'.tr);
                      }
                    } else {
                      showErrorMessage('webhookTestFail'.tr);
                    }
                  } finally {
                    testController.stop();
                  }
                },
                child: Text('webhookTest'.tr),
              ),
            ),
            // Cancel and Confirm on the right
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: Text('cancel'.tr),
                ),
                TextButtonLoading(
                  controller: saveController,
                  onPressed: () async {
                    if (!formKey.currentState!.validate()) {
                      return;
                    }
                    final url = urlController.text.trim();
                    if (url.isEmpty) return;

                    saveController.start();
                    try {
                      // Create new list to avoid unmodifiable list error
                      final urls =
                          List<String>.from(downloaderCfg.value.webhook.urls);
                      if (isEdit) {
                        urls[index] = url;
                      } else {
                        urls.add(url);
                      }
                      downloaderCfg.update((val) {
                        val!.webhook.urls = urls;
                      });
                      await _saveNestedSettings(appController);
                      if (dialogContext.mounted) {
                        Navigator.of(dialogContext).pop();
                      }
                    } catch (e) {
                      showErrorMessage(e);
                    } finally {
                      saveController.stop();
                    }
                  },
                  child: Text('confirm'.tr),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showScriptDialog({int? index, String? initialPath}) {
    final pathController = TextEditingController(text: initialPath ?? '');
    final saveController = TextButtonLoadingController();
    final appController = Get.find<AppController>();
    final downloaderCfg = draft ?? appController.downloaderConfig;
    final isEdit = index != null;
    final formKey = GlobalKey<FormState>();

    showDialog(
      context: Get.context!,
      builder: (dialogContext) => AlertDialog(
        title: Text(isEdit ? 'edit'.tr : 'add'.tr),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: pathController,
                      decoration: InputDecoration(
                        hintText: 'scriptPathHint'.tr,
                      ),
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'required'.tr;
                        }
                        return null;
                      },
                    ),
                  ),
                  if (Util.isDesktop())
                    Padding(
                      padding: const EdgeInsets.only(left: 8.0),
                      child: IconButton(
                        icon: const Icon(Icons.folder_open),
                        onPressed: () async {
                          if (Util.isMacos()) {
                            final paths = await MacPanel.chooseFiles();
                            if (paths != null && paths.isNotEmpty) {
                              pathController.text = paths.first;
                            }
                          } else {
                            final result =
                                await FilePicker.platform.pickFiles();
                            if (result != null && result.files.isNotEmpty) {
                              final filePath = result.files.first.path;
                              if (filePath != null) {
                                pathController.text = filePath;
                              }
                            }
                          }
                        },
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text('cancel'.tr),
          ),
          TextButtonLoading(
            controller: saveController,
            onPressed: () async {
              if (!formKey.currentState!.validate()) {
                return;
              }
              final path = pathController.text.trim();
              if (path.isEmpty) return;

              saveController.start();
              try {
                // Create new list to avoid unmodifiable list error
                final paths =
                    List<String>.from(downloaderCfg.value.script.paths);
                if (isEdit) {
                  paths[index] = path;
                } else {
                  paths.add(path);
                }
                downloaderCfg.update((val) {
                  val!.script.paths = paths;
                });
                await _saveNestedSettings(appController);
                if (dialogContext.mounted) {
                  Navigator.of(dialogContext).pop();
                }
              } catch (e) {
                showErrorMessage(e);
              } finally {
                saveController.stop();
              }
            },
            child: Text('confirm'.tr),
          ),
        ],
      ),
    );
  }

  void _showGithubMirrorDialog({int? index, GithubMirror? initialMirror}) {
    final isEdit = index != null;
    GithubMirrorType selectedType =
        initialMirror?.type ?? GithubMirrorType.jsdelivr;
    final urlController = TextEditingController(text: initialMirror?.url ?? '');
    final saveController = TextButtonLoadingController();
    final appController = Get.find<AppController>();
    final downloaderCfg = draft ?? appController.downloaderConfig;
    final formKey = GlobalKey<FormState>();

    showDialog(
      context: Get.context!,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(isEdit ? 'edit'.tr : 'add'.tr),
          content: Form(
            key: formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<GithubMirrorType>(
                  value: selectedType,
                  decoration: InputDecoration(
                    labelText: 'githubMirrorType'.tr,
                  ),
                  onChanged: (value) {
                    if (value != null) {
                      setState(() {
                        selectedType = value;
                      });
                    }
                  },
                  items: GithubMirrorType.values
                      .map((type) => DropdownMenuItem(
                            value: type,
                            child: Text(type.name),
                          ))
                      .toList(),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: urlController,
                  decoration: InputDecoration(
                    labelText: 'githubMirrorUrl'.tr,
                    hintText: 'githubMirrorUrlHint'.tr,
                  ),
                  keyboardType: TextInputType.url,
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return 'required'.tr;
                    }
                    final url = value.trim().toLowerCase();
                    if (!url.startsWith('http://') &&
                        !url.startsWith('https://')) {
                      return 'urlInvalid'.tr;
                    }
                    try {
                      Uri.parse(value.trim());
                    } catch (e) {
                      return 'urlInvalid'.tr;
                    }
                    return null;
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text('cancel'.tr),
            ),
            TextButtonLoading(
              controller: saveController,
              onPressed: () async {
                if (!formKey.currentState!.validate()) {
                  return;
                }
                final url = urlController.text.trim();
                if (url.isEmpty) return;

                saveController.start();
                try {
                  // Create new list to avoid unmodifiable list error
                  final mirrors = List<GithubMirror>.from(
                      downloaderCfg.value.extra.githubMirror.mirrors);

                  final newMirror = GithubMirror(
                    type: selectedType,
                    url: url,
                  );

                  if (isEdit) {
                    mirrors[index] = newMirror;
                  } else {
                    mirrors.add(newMirror);
                  }

                  downloaderCfg.update((val) {
                    val!.extra.githubMirror.mirrors = mirrors;
                  });
                  await _saveNestedSettings(appController);
                  if (dialogContext.mounted) {
                    Navigator.of(dialogContext).pop();
                  }
                } catch (e) {
                  showErrorMessage(e);
                } finally {
                  saveController.stop();
                }
              },
              child: Text('confirm'.tr),
            ),
          ],
        ),
      ),
    );
  }

  void _tapInputWidget(GlobalKey key) {
    if (key.currentContext == null) {
      return;
    }

    if (key.currentContext?.widget is TextField) {
      final textField = key.currentContext?.widget as TextField;
      textField.focusNode?.requestFocus();
      return;
    }

    /* GestureDetector? detector;
    void searchForGestureDetector(BuildContext? element) {
      element?.visitChildElements((element) {
        if (element.widget is GestureDetector) {
          detector = element.widget as GestureDetector?;
        } else {
          searchForGestureDetector(element);
        }
      });
    }

    searchForGestureDetector(key.currentContext);
    detector?.onTap?.call(); */
  }

  Widget Function() _buildConfigItem(
      String label, String Function() text, Widget Function(Key key) input) {
    final tapStatues = controller.tapStatues;
    final inputKey = GlobalKey();
    Widget? retainedMacInput;
    void open() {
      controller.onTap(label);
      WidgetsBinding.instance.addPostFrameCallback((timeStamp) {
        _tapInputWidget(inputKey);
      });
    }

    return () {
      if (Util.isMacos()) {
        final editing = tapStatues[label] ?? false;
        final colors = MacColors.of(Get.context!);
        final complex = const {
          'subscribeTracker',
          'addTracker',
          'seedConfig',
          'proxy',
          'githubMirror',
          'protocol',
          'webhook',
          'script',
        }.contains(label);
        final editor = complex ? null : retainedMacInput ?? input(inputKey);
        if (!complex) {
          if (editor is TextField || editor is DirectorySelector) {
            // Keep the controller and focus node while an Rx save rebuilds this row.
            retainedMacInput = editor;
          }
          final switchWidget = editor is Container && editor.child is Switch
              ? editor.child as Switch
              : editor is Switch
                  ? editor
                  : null;
          final dropdown = editor is DropdownButton<String> ? editor : null;
          final Widget inlineEditor;
          if (switchWidget != null) {
            inlineEditor = Switch.adaptive(
              value: switchWidget.value,
              onChanged: switchWidget.onChanged,
            );
          } else if (dropdown != null) {
            inlineEditor = Container(
              width: 200,
              constraints: const BoxConstraints(minHeight: 32),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                color: colors.surface,
                border: Border.all(color: colors.border),
                borderRadius: BorderRadius.circular(7),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  key: dropdown.key,
                  value: dropdown.value,
                  onChanged: dropdown.onChanged,
                  items: dropdown.items,
                  isDense: true,
                  isExpanded: true,
                  style: TextStyle(color: colors.text, fontSize: 13),
                ),
              ),
            );
          } else if (editor is TextField) {
            inlineEditor = ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth:
                    editor.keyboardType == TextInputType.number ? 80 : 360,
              ),
              child: editor,
            );
          } else {
            inlineEditor = editor!;
          }
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Row(children: [
              Expanded(
                  flex: 2,
                  child: Text(label.tr,
                      style: TextStyle(color: colors.text, fontSize: 13))),
              const SizedBox(width: 12),
              Expanded(
                  flex: 3,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: inlineEditor,
                  )),
            ]),
          );
        }
        return InkWell(
          onTap: open,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            child: Column(children: [
              Row(children: [
                Expanded(
                    flex: 2,
                    child: Text(label.tr,
                        style: TextStyle(color: colors.text, fontSize: 13))),
                Expanded(
                    flex: 3,
                    child: Text(editing ? '' : text(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style:
                            TextStyle(color: colors.secondary, fontSize: 12))),
                const SizedBox(width: 7),
                Icon(CupertinoIcons.chevron_right,
                    size: 10, color: colors.secondary),
              ]),
              if (editing)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: input(inputKey),
                ),
            ]),
          ),
        );
      }
      final palette = LiquidPalette.of(Get.context!);
      final editing = tapStatues[label] ?? false;
      return ListTile(
          dense: true,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          title: Text(
            label.tr,
            style: LiquidType.rowTitle(palette.text).copyWith(fontSize: 13),
          ),
          subtitle: editing
              ? Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: input(inputKey),
                )
              : Text(
                  text(),
                  style: LiquidType.meta(palette.secondary),
                ),
          onTap: open);
    };
  }

  List<Widget> _addPadding(List<Widget> widgets) {
    final result = <Widget>[];
    for (var i = 0; i < widgets.length; i++) {
      result.add(widgets[i]);
      result.add(_padding);
    }
    return result;
  }

  String _getThemeName(String? themeMode) {
    switch (ThemeMode.values.byName(themeMode ?? ThemeMode.system.name)) {
      case ThemeMode.light:
        return 'themeLight'.tr;
      case ThemeMode.dark:
        return 'themeDark'.tr;
      default:
        return 'themeSystem'.tr;
    }
  }

  void _showCategoryDialog(
    BuildContext context,
    Future<bool> Function() debounceSave,
    Rx<DownloaderConfig> downloaderCfg, {
    DownloadCategory? category,
  }) {
    final isEdit = category != null;
    final nameController = TextEditingController(
      text: isEdit ? _getCategoryDisplayName(category) : '',
    );
    final pathController = TextEditingController(text: category?.path ?? '');

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(isEdit ? 'edit'.tr : 'add'.tr),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameController,
              decoration: InputDecoration(
                labelText: 'categoryName'.tr,
              ),
            ),
            const SizedBox(height: 16),
            DirectorySelector(
              controller: pathController,
              showLabel: true,
              allowEdit: true,
              showPlaceholderButton: true,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text('cancel'.tr),
          ),
          TextButton(
            onPressed: () {
              if (nameController.text.isEmpty || pathController.text.isEmpty) {
                return;
              }

              if (isEdit) {
                // Trigger UI update by wrapping changes in update()
                downloaderCfg.update((val) {
                  // If name changed, clear nameKey so it won't be re-translated
                  final nameChanged =
                      nameController.text != _getCategoryDisplayName(category);
                  category.name = nameController.text;
                  category.path = pathController.text;
                  if (nameChanged) {
                    category.nameKey = null;
                  }
                  // If editing a deleted built-in category, unmark it as deleted
                  if (category.isBuiltIn && category.isDeleted) {
                    category.isDeleted = false;
                  }
                });
              } else {
                downloaderCfg.update((val) {
                  val!.extra.downloadCategories = [
                    ...val.extra.downloadCategories,
                    DownloadCategory(
                      name: nameController.text,
                      path: pathController.text,
                    ),
                  ];
                });
              }
              debounceSave();
              Navigator.of(context).pop();
            },
            child: Text('confirm'.tr),
          ),
        ],
      ),
    );
  }
}

/// Carbon uses virtual key codes, so derive them from the physical key rather
/// than the user's input layout or the character produced by Shift/Option.
class MacHotKeyChord {
  final int keyCode;
  final int modifiers;
  final String label;
  const MacHotKeyChord(this.keyCode, this.modifiers, this.label);

  // USB HID usages -> Carbon virtual key codes (ANSI letters/punctuation,
  // numbers, navigation, function keys and the numeric keypad).
  static const _carbonKeys = <int, int>{
    0x04: 0,
    0x05: 11,
    0x06: 8,
    0x07: 2,
    0x08: 14,
    0x09: 3,
    0x0a: 5,
    0x0b: 4,
    0x0c: 34,
    0x0d: 38,
    0x0e: 40,
    0x0f: 37,
    0x10: 46,
    0x11: 45,
    0x12: 31,
    0x13: 35,
    0x14: 12,
    0x15: 15,
    0x16: 1,
    0x17: 17,
    0x18: 32,
    0x19: 9,
    0x1a: 13,
    0x1b: 7,
    0x1c: 16,
    0x1d: 6,
    0x1e: 18,
    0x1f: 19,
    0x20: 20,
    0x21: 21,
    0x22: 23,
    0x23: 22,
    0x24: 26,
    0x25: 28,
    0x26: 25,
    0x27: 29,
    0x28: 36,
    0x29: 53,
    0x2a: 51,
    0x2b: 48,
    0x2c: 49,
    0x2d: 27,
    0x2e: 24,
    0x2f: 33,
    0x30: 30,
    0x31: 42,
    0x33: 41,
    0x34: 39,
    0x35: 50,
    0x36: 43,
    0x37: 47,
    0x38: 44,
    0x3a: 122,
    0x3b: 120,
    0x3c: 99,
    0x3d: 118,
    0x3e: 96,
    0x3f: 97,
    0x40: 98,
    0x41: 100,
    0x42: 101,
    0x43: 109,
    0x44: 103,
    0x45: 111,
    0x49: 114,
    0x4a: 115,
    0x4b: 116,
    0x4c: 117,
    0x4d: 119,
    0x4e: 121,
    0x4f: 124,
    0x50: 123,
    0x51: 125,
    0x52: 126,
    0x53: 71,
    0x54: 75,
    0x55: 67,
    0x56: 78,
    0x57: 69,
    0x58: 76,
    0x59: 83,
    0x5a: 84,
    0x5b: 85,
    0x5c: 86,
    0x5d: 87,
    0x5e: 88,
    0x5f: 89,
    0x60: 91,
    0x61: 92,
    0x62: 82,
    0x63: 65,
    0x67: 81,
    0x68: 105,
    0x69: 107,
    0x6a: 113,
    0x6b: 106,
    0x6c: 64,
    0x6d: 79,
    0x6e: 80,
    0x6f: 90,
    0x87: 94,
    0x89: 93,
  };

  static MacHotKeyChord? fromPhysicalKey(
    PhysicalKeyboardKey key, {
    bool control = false,
    bool option = false,
    bool command = false,
    bool shift = false,
  }) {
    if (key.usbHidUsage >> 16 != 0x07) return null;
    final code = _carbonKeys[key.usbHidUsage & 0xffff];
    final modifiers = (command ? 1 << 8 : 0) |
        (shift ? 1 << 9 : 0) |
        (option ? 1 << 11 : 0) |
        (control ? 1 << 12 : 0);
    if (code == null || modifiers == 0) return null;
    final name = (key.debugName ?? 'Key')
        .replaceFirst('Key ', '')
        .replaceFirst('Digit ', '')
        .replaceFirst('Arrow ', '');
    return MacHotKeyChord(code, modifiers,
        '${control ? '⌃' : ''}${option ? '⌥' : ''}${shift ? '⇧' : ''}${command ? '⌘' : ''}$name');
  }
}

class MacHotKeyEditor extends StatelessWidget {
  const MacHotKeyEditor({super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String>(
        valueListenable: MacPanel.hotKeyLabel,
        builder: (context, label, _) => ValueListenableBuilder<String?>(
          valueListenable: MacPanel.hotKeyError,
          builder: (context, error, _) => ListTile(
            title: Text('全局快捷键',
                style:
                    TextStyle(fontSize: 13, color: MacColors.of(context).text)),
            subtitle: Text(error ?? '从任何应用打开轻面板。',
                style: TextStyle(
                    fontSize: 11,
                    height: 1.35,
                    color: error == null
                        ? MacColors.of(context).secondary
                        : Theme.of(context).colorScheme.error)),
            trailing: MacButton(
              onPressed: () => MacPanel.transient(() => showDialog<void>(
                    context: context,
                    builder: (_) => const _MacHotKeyRecorder(),
                  )),
              child: Text(label, style: const TextStyle(
                  fontFamily: '.AppleSystemUIFont',
                  fontFamilyFallback: ['SF Pro', 'Apple Symbols'])),
            ),
          ),
        ),
      );
}

class _MacHotKeyRecorder extends StatefulWidget {
  const _MacHotKeyRecorder();
  @override
  State<_MacHotKeyRecorder> createState() => _MacHotKeyRecorderState();
}

class _MacHotKeyRecorderState extends State<_MacHotKeyRecorder> {
  MacHotKeyChord? _chord;
  String? _error;
  bool _saving = false;

  Future<void> _save() async {
    final chord = _chord;
    if (chord == null || _saving) return;
    setState(() => _saving = true);
    try {
      final success = await MacPanel.changeHotKey(
          keyCode: chord.keyCode,
          modifiers: chord.modifiers,
          label: chord.label);
      if (!mounted) return;
      if (success) {
        Navigator.of(context).pop();
      } else {
        setState(() => _error = MacPanel.hotKeyError.value);
      }
    } catch (_) {
      if (mounted) setState(() => _error = '快捷键无法注册，请重试或更换组合。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('录制全局快捷键'),
        content: Focus(
          autofocus: true,
          onKeyEvent: (_, event) {
            if (event is! KeyDownEvent) return KeyEventResult.handled;
            if (event.logicalKey == LogicalKeyboardKey.escape) {
              if (!_saving) Navigator.of(context).pop();
              return KeyEventResult.handled;
            }
            if (_saving) return KeyEventResult.handled;
            if (const [
              LogicalKeyboardKey.controlLeft,
              LogicalKeyboardKey.controlRight,
              LogicalKeyboardKey.altLeft,
              LogicalKeyboardKey.altRight,
              LogicalKeyboardKey.metaLeft,
              LogicalKeyboardKey.metaRight,
              LogicalKeyboardKey.shiftLeft,
              LogicalKeyboardKey.shiftRight,
            ].contains(event.logicalKey)) {
              return KeyEventResult.handled;
            }
            final keyboard = HardwareKeyboard.instance;
            final chord = MacHotKeyChord.fromPhysicalKey(event.physicalKey,
                control: keyboard.isControlPressed,
                option: keyboard.isAltPressed,
                command: keyboard.isMetaPressed,
                shift: keyboard.isShiftPressed);
            setState(() {
              _chord = chord;
              _error = chord == null ? '请按至少一个修饰键与受支持的实体按键。' : null;
            });
            return KeyEventResult.handled;
          },
          child: SizedBox(
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('按下快捷键组合，点击保存。Esc 取消。'),
                  const SizedBox(height: 16),
                  Text(_chord?.label ?? '等待按键…',
                      style: const TextStyle(fontSize: 22,
                          fontFamily: '.AppleSystemUIFont',
                          fontFamilyFallback: ['SF Pro', 'Apple Symbols'])),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(_error!,
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error)),
                    ),
                ],
              )),
        ),
        actions: [
          TextButton(
              onPressed: _saving ? null : () => Navigator.of(context).pop(),
              child: const Text('取消')),
          TextButton(
              onPressed: _chord == null || _saving ? null : _save,
              child: Text(_saving ? '保存中…' : '保存')),
        ],
      );
}

enum ProxyModeEnum {
  noProxy,
  systemProxy,
  customProxy,
}

extension ProxyMode on ProxyConfig {
  ProxyModeEnum get proxyMode {
    if (!enable) {
      return ProxyModeEnum.noProxy;
    }
    if (system) {
      return ProxyModeEnum.systemProxy;
    }
    return ProxyModeEnum.customProxy;
  }

  set proxyMode(ProxyModeEnum value) {
    switch (value) {
      case ProxyModeEnum.noProxy:
        enable = false;
        break;
      case ProxyModeEnum.systemProxy:
        enable = true;
        system = true;
        break;
      case ProxyModeEnum.customProxy:
        enable = true;
        system = false;
        break;
    }
  }
}

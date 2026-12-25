import 'package:PiliPlus/http/quality_resolver.dart';
import 'package:PiliPlus/pages/live_room/widgets/emote_size_slider.dart';
import 'package:PiliPlus/pages/setting/models/model.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:get/get.dart';
import 'package:material_design_icons_flutter/material_design_icons_flutter.dart';
import 'package:material_ui/material_ui.dart';

List<SettingsModel> get projectFeaturesSettings => [
  const SwitchModel(
    title: '直播飘屏表情',
    subtitle: '在视频弹幕中显示直播表情，动图只显示首帧。所有网络下生效，加载失败时显示原文',
    leading: Icon(Icons.emoji_emotions_outlined),
    setKey: SettingBoxKey.enableLiveDanmakuEmote,
    defaultVal: true,
  ),
  NormalModel(
    title: '直播飘屏表情大小',
    leading: const Icon(Icons.photo_size_select_large_outlined),
    getSubtitle: () => '弹幕字号的 ${Pref.liveDanmakuEmoteSize}% · 仅影响视频上的直播表情',
    onTap: _showEmoteSizeDialog,
  ),
  const SwitchModel(
    title: '第三方高画质解析',
    subtitle: '存在会员限定画质时经解析服务获取更高画质选项；需要大会员观看的番剧、电影等整片锁定内容也会自动尝试解锁。会把账号Cookie提交给第三方服务器，存在风险，开启时会再次确认',
    leading: Icon(Icons.high_quality),
    setKey: SettingBoxKey.enableQualityUnlock,
    defaultVal: false,
  ),
  const SwitchModel(
    title: '向解析服务器共享 IP 属地',
    subtitle: '仅在使用第三方高画质解析时发送 B 站返回的 IP 属地。默认服务器使用明文 HTTP，请注意隐私风险',
    leading: Icon(Icons.location_on_outlined),
    setKey: SettingBoxKey.shareResolverRegion,
  ),
  NormalModel(
    title: '解析服务器',
    leading: const Icon(MdiIcons.server),
    getSubtitle: () => Pref.qualityResolverHome,
    onTap: _showResolverDialog,
  ),
  const SwitchModel(
    title: '自动更新解析地址',
    subtitle: '连接失败时检查脚本中的新地址。脚本和新服务器均使用 HTTPS 时自动更新，否则需手动确认',
    leading: Icon(MdiIcons.autorenew),
    setKey: SettingBoxKey.enableResolverAutoUpdate,
    defaultVal: true,
  ),
];

Future<void> _showEmoteSizeDialog(
  BuildContext context,
  VoidCallback refresh,
) async {
  var percent = Pref.liveDanmakuEmoteSize;
  final selected = await showDialog<int>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('直播飘屏表情大小'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 60,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Text('弹幕预览', style: TextStyle(fontSize: 16)),
                  const SizedBox(width: 6),
                  Icon(
                    Icons.emoji_emotions,
                    size: 16 * percent / 100,
                    color: ColorScheme.of(context).primary,
                  ),
                ],
              ),
            ),
            LiveEmoteSizeSlider(
              percent: percent,
              onChanged: (value) => setState(() => percent = value),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, percent),
            child: const Text('确定'),
          ),
        ],
      ),
    ),
  );
  if (selected != null) {
    await GStorage.setting.put(SettingBoxKey.liveDanmakuEmoteSize, selected);
    refresh();
  }
}

void _showResolverDialog(BuildContext context, VoidCallback setState) {
  final homeController = TextEditingController(text: Pref.qualityResolverHome);
  final scriptController = TextEditingController(
    text: Pref.qualityResolverScriptUrl,
  );
  showDialog(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('解析服务器'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextFormField(
            controller: homeController,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: '服务器地址',
              hintText: 'http://host:port',
            ),
          ),
          TextFormField(
            controller: scriptController,
            decoration: const InputDecoration(
              labelText: '脚本地址',
              hintText: '解析脚本分发地址，用于自动提取服务器',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () async {
            final home = await QualityResolver.updateHomeFromScript(
              source: scriptController.text.trim(),
            );
            if (home != null && context.mounted) {
              homeController.text = home;
            }
          },
          child: const Text('从脚本提取'),
        ),
        TextButton(
          onPressed: Get.back,
          child: Text(
            '取消',
            style: TextStyle(color: ColorScheme.of(context).outline),
          ),
        ),
        TextButton(
          onPressed: () {
            final home = homeController.text.trim();
            if (home.isEmpty) return;
            GStorage.setting.put(SettingBoxKey.qualityResolverHome, home);
            final scriptUrl = scriptController.text.trim();
            if (scriptUrl.isNotEmpty) {
              GStorage.setting.put(
                SettingBoxKey.qualityResolverScriptUrl,
                scriptUrl,
              );
            }
            Get.back();
            setState();
          },
          child: const Text('确定'),
        ),
      ],
    ),
  );
}

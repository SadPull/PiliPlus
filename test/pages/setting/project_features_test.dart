import 'dart:typed_data';

import 'package:PiliPlus/models/common/setting_type.dart';
import 'package:PiliPlus/pages/setting/common_setting.dart';
import 'package:PiliPlus/pages/setting/models/model.dart';
import 'package:PiliPlus/plugin/pl_player/utils/danmaku_options.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart' show Slider;

void main() {
  setUpAll(() async {
    GStorage.setting = await Hive.openBox('setting', bytes: Uint8List(0));
  });
  setUp(() => GStorage.setting.clear());
  tearDownAll(Hive.close);

  test(
    'project features reuse all resolver preferences independently',
    () async {
      expect(Pref.enableLiveDanmakuEmote, isTrue);
      expect(Pref.enableQualityUnlock, isFalse);
      await GStorage.setting.putAll({
        SettingBoxKey.enableQualityUnlock: true,
        SettingBoxKey.shareResolverRegion: true,
        SettingBoxKey.qualityResolverHome: 'https://example.com',
        SettingBoxKey.qualityResolverScriptUrl: 'https://example.com/script',
        SettingBoxKey.enableResolverAutoUpdate: false,
        SettingBoxKey.enableLiveDanmakuEmote: false,
      });
      final features = SettingType.projectFeatures.settings;
      expect(features.whereType<SwitchModel>().map((s) => s.setKey), [
        SettingBoxKey.enableLiveDanmakuEmote,
        SettingBoxKey.enableQualityUnlock,
        SettingBoxKey.shareResolverRegion,
        SettingBoxKey.enableResolverAutoUpdate,
      ]);
      expect(features.first.effectiveSubtitle, contains('直播表情'));
      expect(
        features.singleWhere((m) => m.title == '解析服务器').effectiveSubtitle,
        'https://example.com',
      );
      expect(Pref.enableLiveDanmakuEmote, isFalse);
      expect(Pref.enableQualityUnlock, isTrue);
      expect(Pref.shareResolverRegion, isTrue);
      expect(Pref.qualityResolverScriptUrl, 'https://example.com/script');
      expect(Pref.enableResolverAutoUpdate, isFalse);
      expect(
        SettingType.videoSetting.settings.whereType<SwitchModel>().map(
          (s) => s.setKey,
        ),
        isNot(contains(SettingBoxKey.enableQualityUnlock)),
      );
    },
  );

  test(
    'size is independent of video text, fullscreen and the emote switch',
    () async {
      expect(Pref.liveDanmakuEmoteSize, 200);
      expect(
        DanmakuOptions.get(notFullscreen: true, isLive: true).imageScale,
        2,
      );
      await GStorage.setting.put(SettingBoxKey.liveDanmakuEmoteSize, 260);
      for (final normal in [true, false]) {
        final live = DanmakuOptions.get(notFullscreen: normal, isLive: true);
        final video = DanmakuOptions.get(notFullscreen: normal);
        expect(live.imageScale, 2.6);
        expect(video.imageScale, 1);
        expect(video.fontSize, live.fontSize);
        expect(live.copyWith(duration: 4).imageScale, 2.6);
      }
      await GStorage.setting.put(SettingBoxKey.enableLiveDanmakuEmote, false);
      expect(DanmakuOptions.liveImageScale, 1);
      expect(Pref.liveDanmakuEmoteSize, 260);
      await GStorage.setting.put(SettingBoxKey.liveDanmakuEmoteSize, 500);
      expect(Pref.liveDanmakuEmoteSize, 300);
      await GStorage.setting.put(SettingBoxKey.liveDanmakuEmoteSize, -1);
      expect(Pref.liveDanmakuEmoteSize, 100);
    },
  );

  testWidgets('emote size previews, saves, cancels and resets', (tester) async {
    await tester.pumpWidget(
      const GetMaterialApp(
        home: CommonSetting(settingType: SettingType.projectFeatures),
      ),
    );
    Future<void> tap(String text) async {
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    await tap('直播飘屏表情大小');
    expect(find.text('飘屏表情大小 200%'), findsOneWidget);
    tester.widget<Slider>(find.byType(Slider)).onChanged!(270);
    await tester.pumpAndSettle();
    expect(find.text('飘屏表情大小 270%'), findsOneWidget);
    expect(Pref.liveDanmakuEmoteSize, 200);
    await tap('确定');
    expect(Pref.liveDanmakuEmoteSize, 270);
    expect(find.textContaining('弹幕字号的 270%'), findsOneWidget);
    await tap('直播飘屏表情大小');
    await tester.tap(find.byTooltip('恢复默认大小'));
    await tester.pumpAndSettle();
    expect(find.text('飘屏表情大小 200%'), findsOneWidget);
    await tap('取消');
    expect(Pref.liveDanmakuEmoteSize, 270);
    await tap('直播飘屏表情大小');
    await tester.tap(find.byTooltip('恢复默认大小'));
    await tester.pumpAndSettle();
    await tap('确定');
    expect(Pref.liveDanmakuEmoteSize, 200);
  });

  testWidgets(
    'the live switch persists and resolver still requires confirmation',
    (tester) async {
      await tester.pumpWidget(
        const GetMaterialApp(
          home: CommonSetting(settingType: SettingType.projectFeatures),
        ),
      );
      expect(find.text('本项目特色'), findsOneWidget);
      await tester.tap(find.text('直播飘屏表情'));
      await tester.pumpAndSettle();
      expect(Pref.enableLiveDanmakuEmote, isFalse);
      await tester.tap(find.text('第三方高画质解析'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Cookie'), findsWidgets);
      expect(find.text('开启第三方高画质解析？'), findsOneWidget);
      expect(Pref.enableQualityUnlock, isFalse);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(Pref.enableQualityUnlock, isFalse);
      expect(Pref.enableLiveDanmakuEmote, isFalse);
    },
  );
}

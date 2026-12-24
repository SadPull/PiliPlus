import 'dart:typed_data';

import 'package:PiliPlus/models/common/setting_type.dart';
import 'package:PiliPlus/pages/setting/common_setting.dart';
import 'package:PiliPlus/pages/setting/models/model.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';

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
      expect(features[3].effectiveSubtitle, 'https://example.com');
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

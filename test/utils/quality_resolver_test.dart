import 'dart:typed_data';

import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/http/quality_resolver.dart';
import 'package:PiliPlus/http/sponsor_block_api.dart';
import 'package:PiliPlus/models/video/play/url.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

void main() {
  group('Resolver settings', () {
    setUpAll(() async {
      GStorage.setting = await Hive.openBox('setting', bytes: Uint8List(0));
    });
    setUp(() => GStorage.setting.clear());
    tearDownAll(() => GStorage.setting.close());

    test('defaults to off and keeps the two services independent', () {
      expect(Pref.enableQualityUnlock, isFalse);
      expect(Pref.qualityResolverHome, HttpString.qualityResolverBaseUrl);
      expect(
        Pref.qualityResolverScriptUrl,
        HttpString.qualityResolverScriptUrl,
      );
      expect(Pref.blockServer, SponsorBlockApi.server);
    });

    test('maps retired addresses and preserves custom settings', () async {
      await GStorage.setting.putAll({
        SettingBoxKey.qualityResolverHome:
            HttpString.qualityResolverLegacyBaseUrls.first,
        SettingBoxKey.qualityResolverScriptUrl:
            HttpString.qualityResolverLegacyScriptUrls.first,
      });
      expect(Pref.qualityResolverHome, HttpString.qualityResolverBaseUrl);
      expect(
        Pref.qualityResolverScriptUrl,
        HttpString.qualityResolverScriptUrl,
      );

      await GStorage.setting.putAll({
        SettingBoxKey.qualityResolverHome: 'https://example.org',
        SettingBoxKey.qualityResolverScriptUrl: 'https://example.org/script',
        SettingBoxKey.enableResolverAutoUpdate: false,
      });
      expect(Pref.qualityResolverHome, 'https://example.org');
      expect(Pref.qualityResolverScriptUrl, 'https://example.org/script');
      expect(Pref.enableResolverAutoUpdate, isFalse);
      expect(Pref.blockServer, SponsorBlockApi.server);
    });
  });

  test('an invalid response leaves the original stream playable', () {
    final base = PlayUrlModel.fromJson({
      'dash': {
        'duration': 30,
        'video': [
          {'id': 80, 'baseUrl': 'https://example.org/original'},
        ],
      },
    });
    expect(QualityResolver.mergeInto(base, {}, .ugc), isFalse);
    expect(base.dash!.video!.single.baseUrl, 'https://example.org/original');
  });
}

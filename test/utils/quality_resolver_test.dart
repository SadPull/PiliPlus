import 'dart:typed_data';

import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/quality_resolver.dart';
import 'package:PiliPlus/http/sponsor_block_api.dart';
import 'package:PiliPlus/models/common/account_type.dart';
import 'package:PiliPlus/models/user/info.dart';
import 'package:PiliPlus/models/video/play/url.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

void main() {
  group('Resolver settings', () {
    setUpAll(() async {
      GStorage.setting = await Hive.openBox('setting', bytes: Uint8List(0));
      Hive.registerAdapter(UserInfoDataAdapter());
      GStorage.userInfo = await Hive.openBox<UserInfoData>(
        'userInfo',
        bytes: Uint8List(0),
      );
    });
    setUp(() => GStorage.setting.clear());
    tearDownAll(Hive.close);

    test('defaults to off and keeps the two services independent', () {
      expect(Pref.enableQualityUnlock, isFalse);
      expect(Pref.shareResolverRegion, isFalse);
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

    test(
      'does not save a failed script or a server returning HTTP 500',
      () async {
        Request();
        final requests = <String>[];
        final mock = InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options.uri.host);
            final script = options.uri.host == 'script.invalid';
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: script && requests.length > 1 ? 200 : 500,
                data: 'box={home:"https://new.invalid"}',
              ),
            );
          },
        );
        Request.dio.interceptors.insert(0, mock);
        addTearDown(() => Request.dio.interceptors.remove(mock));
        await GStorage.setting.put(
          SettingBoxKey.qualityResolverScriptUrl,
          'https://script.invalid/test.js',
        );
        expect(await QualityResolver.updateHomeFromScript(auto: true), isNull);
        expect(requests, ['script.invalid']);
        expect(await QualityResolver.updateHomeFromScript(auto: true), isNull);
        expect(requests, ['script.invalid', 'script.invalid', 'new.invalid']);
        expect(Pref.qualityResolverHome, HttpString.qualityResolverBaseUrl);
      },
    );

    test('only shares the profile region after explicit opt-in', () async {
      final requests = <RequestOptions>[];
      Request();
      final mock = InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.method == 'POST') requests.add(options);
          handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: options.method == 'POST'
                  ? '{"code":2,"message":"更新提示\n第二行"}'
                  : {'code': 1},
            ),
          );
        },
      );
      Request.dio.interceptors.insert(0, mock);
      final index = AccountType.main.index;
      final previous = Accounts.main;
      addTearDown(() {
        Accounts.accountMode[index] = previous;
        Request.dio.interceptors.remove(mock);
      });
      Accounts.accountMode[index] = LoginAccount(
        BiliCookieJar.fromJson({
          'DedeUserID': '123',
          'SESSDATA': 'fixture',
          'bili_jct': 'fixture',
        }),
        null,
        null,
      );
      await GStorage.setting.putAll({
        SettingBoxKey.enableQualityUnlock: true,
        SettingBoxKey.qualityResolverHome: 'https://example.invalid',
      });
      await GStorage.userInfo.put(
        'userInfoCache',
        UserInfoData.fromJson({'mid': 123, 'ip_region': '  测试地区  '}),
      );
      final errors = <String>[];
      Future<void> resolve() async {
        await QualityResolver.resolvePlayUrl(
          videoType: .ugc,
          cid: 1,
          qn: 80,
          tryLook: false,
          silent: true,
          onFail: errors.add,
        );
      }

      await resolve();
      expect(requests.single.data['ui'], isNot(contains('region')));
      expect(requests.single.followRedirects, isFalse);
      expect(errors.single, contains('更新提示\n第二行'));
      await GStorage.setting.put(SettingBoxKey.shareResolverRegion, true);
      await resolve();
      expect(requests.last.data['ui']['region'], '测试地区');
      await GStorage.setting.put(SettingBoxKey.shareResolverRegion, false);
      await resolve();
      expect(requests.last.data['ui'], isNot(contains('region')));
      await GStorage.setting.put(
        SettingBoxKey.qualityResolverHome,
        'https://new.invalid',
      );
      await resolve();
      expect(requests.last.uri.host, 'new.invalid');
      await GStorage.userInfo.put(
        'userInfoCache',
        UserInfoData.fromJson({'mid': 999, 'ip_region': '其他账号'}),
      );
      await resolve();
      expect(errors.last, '获取账号信息失败');
      expect(requests, hasLength(4));
      await GStorage.setting.put(SettingBoxKey.enableQualityUnlock, false);
      await resolve();
      expect(requests, hasLength(4));
    });
  });

  test('ignores absent, blank and unexpected ip_region values', () {
    for (final value in [null, '', '  ', 123, false]) {
      expect(UserInfoData.fromJson({'ip_region': value}).ipRegion, isNull);
    }
  });

  test('accepts valid data but only recovers malformed error messages', () {
    expect(QualityResolver.decodeEnvelope('{"code":0,"data":{}}'), {
      'code': 0,
      'data': isEmpty,
    });
    expect(
      QualityResolver.decodeEnvelope('{"code":2,"message":"a\r\nb","data":{}}'),
      {'code': 2, 'message': 'a\r\nb'},
    );
    expect(QualityResolver.decodeEnvelope('{"code":0,"data":"a\nb"}'), isNull);
    expect(QualityResolver.decodeEnvelope('<html>offline</html>'), isNull);
    expect(QualityResolver.decodeEnvelope('[]'), isNull);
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

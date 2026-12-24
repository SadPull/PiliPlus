import 'dart:convert' show jsonDecode;
import 'dart:math' show max;

import 'package:PiliPlus/http/browser_ua.dart';
import 'package:PiliPlus/http/init.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/user.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models/common/video/base_quality.dart';
import 'package:PiliPlus/models/common/video/video_type.dart';
import 'package:PiliPlus/models/user/info.dart';
import 'package:PiliPlus/models/video/play/url.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';

// 不跨账号、服务器或属地授权状态复用注册状态和播放地址。
class _ResolverSession {
  _ResolverSession(this.mid)
    : home = Pref.qualityResolverHome,
      shareRegion = Pref.shareResolverRegion;

  final int mid;
  final String home;
  final bool shareRegion;
  final cache = <String, Map<String, dynamic>>{};
  bool registered = false;
  bool checkedRegion = false;

  bool get isCurrent =>
      QualityResolver.canUse &&
      Accounts.main.mid == mid &&
      Pref.qualityResolverHome == home &&
      Pref.shareResolverRegion == shareRegion;
}

/// 第三方高画质解析（移植自「网盘下载助手」油猴脚本）
///
/// 原理：把完整 wbi 签名的 playurl 请求地址连同账号信息（ui，含完整 Cookie）
/// 提交给解析服务器，由服务器携带用户 Cookie 代为请求 B 站并返回可替换的
/// playurl 响应，从而获得会员限定的高画质（qn > 80）。
///
/// 注意：该功能会把 B 站完整 Cookie 上报给第三方服务器（明文 HTTP），
/// 存在 Cookie 暴露与账号风控风险；每档画质消耗一次解析，有每日免费上限。
abstract final class QualityResolver {
  // ---- 会话状态 ----
  static _ResolverSession? _session;

  static _ResolverSession _sessionFor(int mid) {
    final current = _session;
    if (current != null && current.isCurrent) return current;
    _circuitOpenUntil.clear();
    _quotaTipUntil = null;
    return _session = _ResolverSession(mid);
  }

  static DateTime? _quotaTipUntil;
  static final Map<String, DateTime> _circuitOpenUntil = {};
  static DateTime? _autoUpdateAttemptAt;

  // ---- 常量 ----
  /// 服务器响应中混淆过的 CDN 域名片段 → 真实片段
  static const String _mirrorCosObf = 'mirrorcosov';
  static const String _mirrorCos = 'mirrorcos';

  /// 从脚本文本提取服务器地址：`box={home:"http://host:port",...}`
  static final RegExp _scriptHomeRe = RegExp(
    "box\\s*=\\s*\\{\\s*home\\s*:\\s*['\"]([^'\"]+)['\"]",
  );

  /// 兜底：脚本头 `// @homepage http://host:port`
  static final RegExp _scriptHomepageRe = RegExp(r'@homepage\s+(\S+)');

  /// 功能开关 + 已登录
  static bool get canUse =>
      Pref.enableQualityUnlock && Accounts.main is LoginAccount;

  static LoginAccount? get _loginAccount =>
      Accounts.main is LoginAccount ? Accounts.main as LoginAccount : null;

  /// 连接层失败后的熔断(按接口隔离, 10 分钟)：避免持续拖慢播放;
  /// bzview3 失败不影响 bzview2, 反之亦然
  static bool _circuitOpen(String api) {
    final until = _circuitOpenUntil[api];
    return until != null && DateTime.now().isBefore(until);
  }

  static bool _isSuccessStatus(int? status) =>
      status != null && status >= 200 && status < 300;

  static Options get _options => Options(
    contentType: Headers.jsonContentType,
    responseType: ResponseType.plain,
    followRedirects: false,
    validateStatus: (status) => true,
    // 脚本经 GM_xmlhttpRequest 携带浏览器 UA 发请求, 对齐以免被服务端防护拦截
    headers: {'User-Agent': BrowserUa.pc},
    // 解析服务器处理较慢(实测 >20s)，覆盖全局 10s 超时
    sendTimeout: const Duration(seconds: 20),
    receiveTimeout: const Duration(seconds: 90),
    // 外部服务器，不注入 B 站 Cookie / 账号头
    extra: {'account': const NoAccount()},
  );

  /// v0.0.8 新增的 region 仅在单独授权后使用。
  static Future<Map<String, dynamic>?> _buildUi(
    _ResolverSession session,
  ) async {
    final account = _loginAccount;
    if (account == null || !session.isCurrent) return null;
    final cookies = account.cookieJar.toJson();
    // 与脚本一致：缺少关键 Cookie 时直接放弃
    if (!cookies.containsKey('SESSDATA') || !cookies.containsKey('bili_jct')) {
      return null;
    }
    UserInfoData? user = Pref.userInfoCache;
    if (user?.mid != session.mid) user = null;
    // 磁盘缓存不含属地，开启共享后每个会话最多为此刷新一次。
    if (user == null ||
        (session.shareRegion &&
            user.ipRegion == null &&
            !session.checkedRegion)) {
      session.checkedRegion = true;
      user = await _refreshUserInfo(session) ?? user;
    }
    if (user == null || !session.isCurrent) return null;
    final money = user.money;
    return {
      'ua': BrowserUa.pc,
      'mid': account.mid.toString(),
      'vip': (user.vipStatus ?? 0) == 0 ? 0 : 1,
      'level': user.levelInfo?.currentLevel ?? 0,
      // 脚本逻辑：硬币数解析失败或 <1 记为 0
      'money': money != null && money >= 1 ? money.toInt() : 0,
      'cookie': cookies.entries.map((e) => '${e.key}=${e.value}').join('; '),
      'csrf': cookies['bili_jct'],
      if (session.shareRegion) 'region': ?user.ipRegion,
      'name': user.uname,
      'face': user.face,
    };
  }

  static Future<UserInfoData?> _refreshUserInfo(
    _ResolverSession session,
  ) async {
    try {
      final res = await UserHttp.userInfo();
      if (res case Success(:final response)) {
        if (!session.isCurrent || response.mid != session.mid) return null;
        await GStorage.userInfo.put('userInfoCache', response);
        return response;
      }
    } catch (_) {}
    return null;
  }

  /// 部分服务端错误消息包含未转义的换行。仅容错读取错误，不能将
  /// 格式损坏的播放数据当作成功响应。
  @visibleForTesting
  static Map<String, dynamic>? decodeEnvelope(Object? body) {
    if (body is Map<String, dynamic>) return body;
    if (body is! String) return null;
    try {
      final result = jsonDecode(body);
      return result is Map<String, dynamic> ? result : null;
    } on FormatException {
      if (!body.contains('\n') && !body.contains('\r')) return null;
      try {
        final result = jsonDecode(
          body.replaceAll('\r', r'\r').replaceAll('\n', r'\n'),
        );
        if (result case {'code': final int code, 'message': final String msg}
            when code != 0) {
          return {'code': code, 'message': msg};
        }
      } on FormatException {
        return null;
      }
      return null;
    }
  }

  static Future<String?> _ensureRegistered(
    _ResolverSession session,
    Map<String, dynamic> ui,
  ) async {
    if (session.registered) return null;
    final res = await Request().post(
      '${session.home}/api/bzusta',
      data: {'ui': ui},
      options: _options,
    );
    if (!session.isCurrent) return '解析设置或账号已更改';
    if (res.statusCode == -1) {
      // 服务器变更后重新建立会话，不把本次请求重放到另一台服务器。
      if (await _autoUpdateHome()) return '解析地址已更新，请重试';
      return '连接解析服务器失败';
    }
    if (!_isSuccessStatus(res.statusCode)) {
      return '解析服务器返回 HTTP ${res.statusCode}';
    }
    final envelope = decodeEnvelope(res.data);
    if (envelope == null) return '解析服务器无有效响应 (HTTP ${res.statusCode})';
    if (envelope['code'] != 0) return '解析服务器返回：${_envelopeError(envelope)}';
    session.registered = true;
    return null;
  }

  /// 连接失败时从脚本自动提取新地址（30 分钟冷却）。返回地址是否发生了变化
  static Future<bool> _autoUpdateHome() async {
    if (!Pref.enableResolverAutoUpdate) return false;
    final now = DateTime.now();
    final last = _autoUpdateAttemptAt;
    if (last != null && now.isBefore(last.add(const Duration(minutes: 30)))) {
      return false;
    }
    _autoUpdateAttemptAt = now;
    return await updateHomeFromScript(auto: true) != null;
  }

  /// 从脚本分发地址抓取脚本文本并提取解析服务器地址
  ///
  /// 返回提取到的地址（含连通性校验），失败返回 null：
  /// - [auto] 为 true（自动模式）：仅从 HTTPS 脚本自动应用可达的 HTTPS 地址
  /// - [auto] 为 false（手动模式）：给出结果 Toast，可达与否都返回提取到的地址但不保存
  ///   （由调用方决定是否应用）
  static Future<String?> updateHomeFromScript({
    bool auto = false,
    String? source,
  }) async {
    String? failToast(String reason) {
      if (!auto) SmartDialog.showToast(reason);
      return null;
    }

    final scriptUrl = source ?? Pref.qualityResolverScriptUrl;
    final previousHome = Pref.qualityResolverHome;
    if (!_isValidHome(scriptUrl)) return failToast('脚本地址无效');
    String? text;
    try {
      final res = await Request().get(
        scriptUrl,
        options: Options(
          responseType: ResponseType.plain,
          followRedirects: !auto,
          validateStatus: (status) => true,
          // 分发地址可能拦截非浏览器 UA（dio 默认 UA 曾被旧空间拒绝）
          headers: {'User-Agent': BrowserUa.pc},
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 30),
          // 外部地址，不注入 B 站 Cookie / 账号头
          extra: {'account': const NoAccount()},
        ),
      );
      if (_isSuccessStatus(res.statusCode)) {
        if (res.data is String) text = res.data as String;
      }
    } catch (_) {}
    if (text == null || text.isEmpty) {
      return failToast('获取脚本失败：$scriptUrl');
    }

    String? home;
    for (final re in [_scriptHomeRe, _scriptHomepageRe]) {
      final match = re.firstMatch(text);
      final candidate = match?.group(1);
      if (candidate != null && _isValidHome(candidate)) {
        home = _normalizeHome(candidate);
        break;
      }
    }
    if (home == null) {
      return failToast('未能从脚本中提取到解析服务器地址');
    }

    if (auto) {
      if (home == previousHome) return null;
      // HTTP 脚本可能被篡改，不能据此自动更换接收账号信息的服务器。
      if (!Uri.parse(scriptUrl).isScheme('https') ||
          !Uri.parse(home).isScheme('https')) {
        SmartDialog.showToast('发现新解析地址，请在解析服务器设置中手动核对');
        return null;
      }
      if (!await _probeHome(home) ||
          previousHome != Pref.qualityResolverHome ||
          scriptUrl != Pref.qualityResolverScriptUrl ||
          !Pref.enableResolverAutoUpdate) {
        return null;
      }
      await GStorage.setting.put(SettingBoxKey.qualityResolverHome, home);
      SmartDialog.showToast('解析服务器地址已自动更新\n$home');
      return home;
    }
    final reachable = await _probeHome(home);
    SmartDialog.showToast(
      reachable ? '提取成功：$home' : '已提取到 $home\n（当前连通性检查未通过）',
    );
    return home;
  }

  static bool _isValidHome(String home) {
    final uri = Uri.tryParse(home.trim());
    return uri != null &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        (uri.isScheme('http') || uri.isScheme('https'));
  }

  static String _normalizeHome(String home) {
    final value = home.trim();
    return value.endsWith('/') ? value.substring(0, value.length - 1) : value;
  }

  /// 仅检查首页状态，不能据此推断播放是否可用。
  static Future<bool> _probeHome(String home) async {
    try {
      final res = await Request().get(
        home,
        options: Options(
          followRedirects: false,
          validateStatus: (status) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 10),
          extra: {'account': const NoAccount()},
        ),
      );
      return _isSuccessStatus(res.statusCode);
    } catch (_) {
      return false;
    }
  }

  /// 经解析服务器换取 [qn] 画质的 playurl 响应信封
  ///
  /// 返回原始信封 JSON（ugc 为 {code, data}，pgc 为 {code, result}），
  /// 失败返回 null（已按需 Toast 提示原因）。
  ///
  /// 通道选择（与脚本一致）：
  /// - 番剧(pgc)：优先 POST /api/bzview3（转发 web 播放器的 playview 请求体），
  ///   失败自动回退 bzview2 + playurl 签名地址；
  /// - 普通视频(ugc/pugv)：POST /api/bzview2（playurl 签名地址）。
  static Future<Map<String, dynamic>?> resolvePlayUrl({
    required VideoType videoType,
    int? avid,
    String? bvid,
    required int cid,
    dynamic epid,
    dynamic seasonId,
    required bool tryLook,
    String? language,
    bool voiceBalance = false,
    required int qn,
    bool silent = false,
    bool iic = false,
    void Function(String reason)? onFail,
  }) async {
    final account = _loginAccount;
    if (account == null || !Pref.enableQualityUnlock) return null;
    final session = _sessionFor(account.mid);
    final key = '${videoType.name}:${bvid ?? avid}:$cid:$qn';
    final cached = session.cache[key];
    if (cached != null) return cached;

    Map<String, dynamic>? fail(String reason) {
      if (!silent) SmartDialog.showToast(reason);
      onFail?.call(reason);
      return null;
    }

    try {
      final ui = await _buildUi(session);
      if (ui == null || !session.isCurrent) return fail('获取账号信息失败');
      final registerError = await _ensureRegistered(session, ui);
      if (registerError != null) return fail(registerError);

      Map<String, dynamic>? envelope;
      var bzview3Error = '';
      if (videoType == .pgc && !_circuitOpen('bzview3')) {
        // 番剧: 转发 ogv/player/playview 请求; url 与当前 web 播放器实抓
        // 请求逐参数一致(GET, 全部参数在 query, wbi 签名), 无请求体,
        // 与油猴脚本转发的浏览器请求形状相同
        envelope = await _post(session, 'bzview3', {
          // 脚本以原 playview 响应是否含 AreaLimitPanel(地区限制) 置位;
          // B 站对地区限制/整片锁定内容直接报错(对应 base:null 的整集解析
          // 路径), 需要服务器走其区域代理解锁, 此时置 true
          'iic': iic,
          'url': await VideoHttp.buildSignedPlayViewUrl(
            videoType: videoType,
            epid: epid,
            seasonId: seasonId,
            cid: cid,
            qn: qn,
          ),
          'ui': ui,
        });
        if (envelope != null && envelope['code'] != 0) {
          if (envelope['code'] == 9) {
            _toastQuota();
            return fail('今日免费使用次数已达上限');
          }
          // 记录 bzview3 失败原因, 继续走 bzview2 兜底
          bzview3Error = _envelopeError(envelope);
          envelope = null;
        } else if (envelope == null && _circuitOpen('bzview3')) {
          bzview3Error = '无响应';
        }
      }
      var bzview2Error = '';
      if (envelope == null && !_circuitOpen('bzview2')) {
        // 与脚本一致：先剥离 dm_* 本地行为字段再提交解析
        final signedUrl = await VideoHttp.buildSignedPlayUrl(
          videoType: videoType,
          avid: avid,
          bvid: bvid,
          cid: cid,
          qn: qn,
          epid: epid,
          seasonId: seasonId,
          tryLook: tryLook,
          language: language,
          voiceBalance: voiceBalance,
        );
        envelope = await _post(session, 'bzview2', {
          'ui': ui,
          'url': signedUrl.replaceAll(RegExp('dm_.+?&'), ''),
        });
        if (envelope != null && envelope['code'] != 0) {
          if (envelope['code'] == 9) {
            _toastQuota();
            return fail('今日免费使用次数已达上限');
          }
          bzview2Error = _envelopeError(envelope);
          envelope = null;
        } else if (envelope == null) {
          bzview2Error = _circuitOpen('bzview2') ? '无响应' : '响应异常';
        }
      }
      if (envelope == null) {
        final parts = [
          if (bzview3Error.isNotEmpty) 'bzview3: $bzview3Error',
          if (bzview2Error.isNotEmpty) 'bzview2: $bzview2Error',
        ];
        return fail(parts.isEmpty ? '解析失败' : parts.join('；'));
      }

      switch (envelope['code']) {
        case 0:
          return session.cache[key] = envelope;
        case 9:
          _toastQuota();
          return fail('今日免费使用次数已达上限');
        default:
          return fail(_envelopeError(envelope));
      }
    } catch (_) {
      return fail('解析异常');
    }
  }

  /// 信封错误原因: 优先服务器 message, 补充 code 便于定位
  static String _envelopeError(Map<String, dynamic> envelope) {
    final message = envelope['message'];
    return message is String && message.isNotEmpty
        ? '$message(code=${envelope['code']})'
        : 'code=${envelope['code']}';
  }

  /// 向解析服务器的 /api/[api] 发送 POST，返回信封 JSON；连接层失败触发该接口熔断
  static Future<Map<String, dynamic>?> _post(
    _ResolverSession session,
    String api,
    Map<String, dynamic> data,
  ) async {
    if (!session.isCurrent) return null;
    try {
      final res = await Request().post(
        '${session.home}/api/$api',
        data: data,
        options: _options,
      );
      if (!session.isCurrent) return null;
      if (res.statusCode == -1) {
        // 连接层失败（超时/不可达/被重置），该接口熔断一段时间
        _circuitOpenUntil[api] = DateTime.now().add(
          const Duration(minutes: 10),
        );
        return null;
      }
      if (!_isSuccessStatus(res.statusCode)) {
        return {'code': res.statusCode, 'message': 'HTTP ${res.statusCode}'};
      }
      final envelope = decodeEnvelope(res.data);
      if (envelope != null) _restoreMirrorCos(envelope);
      return envelope;
    } catch (_) {
      return null;
    }
  }

  /// 服务器会把 CDN 域名中的 mirrorcos 混淆成 mirrorcosov，需还原
  /// （等价于脚本的 JSON 字符串替换，对缓存副本同样生效）
  static void _restoreMirrorCos(dynamic node) {
    if (node is Map) {
      for (final key in node.keys.toList()) {
        final value = node[key];
        if (value is String) {
          if (value.contains(_mirrorCosObf)) {
            node[key] = value.replaceAll(_mirrorCosObf, _mirrorCos);
          }
        } else {
          _restoreMirrorCos(value);
        }
      }
    } else if (node is List) {
      for (var i = 0; i < node.length; i++) {
        final value = node[i];
        if (value is String) {
          if (value.contains(_mirrorCosObf)) {
            node[i] = value.replaceAll(_mirrorCosObf, _mirrorCos);
          }
        } else {
          _restoreMirrorCos(value);
        }
      }
    }
  }

  /// code=9 提示的 15 分钟冷却（与脚本一致）
  static void _toastQuota() {
    final now = DateTime.now();
    if (_quotaTipUntil != null && now.isBefore(_quotaTipUntil!)) return;
    _quotaTipUntil = now.add(const Duration(minutes: 15));
    SmartDialog.showToast('今日免费使用次数已达上限\n给任意视频投币可重置');
  }

  /// 剥离 need_login/need_vip 标记（等价于脚本的字符串替换）
  static void _stripFlags(dynamic node) {
    if (node is Map) {
      node.removeWhere(
        (key, value) =>
            (key == 'need_login' || key == 'need_vip') && value == true,
      );
      for (final value in node.values) {
        _stripFlags(value);
      }
    } else if (node is List) {
      for (final item in node) {
        _stripFlags(item);
      }
    }
  }

  /// 从服务器响应信封中取出对应 videoType 的 playurl 数据
  static Map<String, dynamic>? _payloadOf(
    VideoType videoType,
    Map<String, dynamic> envelope,
  ) {
    try {
      switch (videoType) {
        case .ugc:
        case .pugv:
          return envelope['data'] is Map<String, dynamic>
              ? envelope['data']
              : null;
        case .pgc:
          // v2 playurl 中继: {code, result: {video_info}}
          final result = envelope['result'];
          if (result is Map && result['video_info'] is Map<String, dynamic>) {
            return result['video_info'];
          }
          // ogv playview 中继: {code, data: {video_info}} 或 data 即播放数据
          final data = envelope['data'];
          if (data is Map && data['video_info'] is Map<String, dynamic>) {
            return data['video_info'];
          }
          if (data is Map<String, dynamic> &&
              (data['dash'] != null || data['durl'] != null)) {
            return data;
          }
          return null;
      }
    } catch (_) {
      return null;
    }
  }

  /// 把解析结果合并进 [base]（仅新增原响应中没有的画质），任何异常 fail-open
  static bool mergeInto(
    PlayUrlModel base,
    Map<String, dynamic> envelope,
    VideoType videoType,
  ) {
    try {
      final payload = _payloadOf(videoType, envelope);
      if (payload == null) return false;
      _stripFlags(payload);
      final unlocked = PlayUrlModel.fromJson(payload);
      final dash = base.dash;
      final newDash = unlocked.dash;
      if (dash == null || newDash?.video == null) return false;

      // 视频轨：同一画质可能有多种编码，按 qn+codecs 去重后按 qn 降序排列
      //（播放器默认取列表首个为最高画质）
      final mergedVideo = [...?dash.video, ...?newDash?.video];
      final seen = <String>{};
      mergedVideo
        ..retainWhere((e) => seen.add('${e.id}|${e.codecs ?? ''}'))
        ..sort((a, b) => b.quality.code.compareTo(a.quality.code));
      if (mergedVideo.length == (dash.video?.length ?? 0)) return false;
      dash.video = mergedVideo;

      // 音频轨（解析响应可能携带更高规格音轨）
      final knownAudio = <int>{
        ...?dash.audio?.map((e) => e.id).whereType<int>(),
      };
      final newAudio = newDash?.audio;
      if (newAudio != null) {
        for (final item in newAudio) {
          if (knownAudio.add(item.id)) {
            (dash.audio ??= []).add(item);
          }
        }
      }

      // 画质列表（support_formats）与 accept_quality/accept_description 取更全的一份
      if ((unlocked.supportFormats?.length ?? 0) >
          (base.supportFormats?.length ?? 0)) {
        base.supportFormats = unlocked.supportFormats;
      }
      final uq = unlocked.acceptQuality;
      if (uq != null && uq.length > (base.acceptQuality?.length ?? 0)) {
        // 过滤未知码值并保持 accept_description 一一对应
        final validCodes = {for (final qa in VideoQuality.values) qa.code};
        final ud = unlocked.acceptDesc;
        final pairs = <int, dynamic>{
          for (var i = 0; i < uq.length; i++)
            if (validCodes.contains(uq[i]))
              uq[i]: (ud != null && i < ud.length) ? ud[i] : null,
        };
        if (pairs.length > (base.acceptQuality?.length ?? 0)) {
          base.acceptQuality = pairs.keys.toList()
            ..sort((a, b) => b.compareTo(a));
          base.acceptDesc = [for (final qn in base.acceptQuality!) pairs[qn]];
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  /// PGC 解锁(番剧/电影等):
  /// - [base] 为试看数据或 null(整片被锁, B站未返回可播数据, 如大会员专享电影):
  ///   经服务器解析整集, 返回完整 PlayUrlModel 用于替换
  /// - [base] 为非试看数据(免费剧集): 仅合并更高画质(原地修改 base, 返回 null)
  /// 任何失败 fail-open(返回 null, 保持原有试看/画质不变), 原因经 [onFail] 上报。
  static Future<PlayUrlModel?> resolvePgcReplacement({
    String? bvid,
    required int cid,
    dynamic epid,
    dynamic seasonId,
    required int qn,
    PlayUrlModel? base,
    void Function(String reason)? onFail,
  }) async {
    if (!canUse) return null;
    try {
      if (base != null && !base.isPreview) {
        await unlockHighest(
          videoType: .pgc,
          bvid: bvid,
          cid: cid,
          epid: epid,
          seasonId: seasonId,
          tryLook: false,
          base: base,
        );
        return null;
      }
      final envelope = await resolvePlayUrl(
        videoType: .pgc,
        bvid: bvid,
        cid: cid,
        epid: epid,
        seasonId: seasonId,
        tryLook: false,
        qn: qn,
        silent: true,
        // 整片锁定(B 站直接报错, base 为 null)时需要服务器走区域代理
        iic: base == null,
        onFail: onFail,
      );
      if (envelope == null) return null;
      final payload = _payloadOf(.pgc, envelope);
      if (payload == null) {
        onFail?.call('响应中无播放数据');
        return null;
      }
      // 服务器仍返回试看数据则替换无意义
      //（ogv 中继的试看标记在外层 data.play_video_type, 与 v2 的 is_preview 兼容）
      final relayData = envelope['data'];
      final stillPreview =
          payload['is_preview'] == 1 ||
          payload['is_preview'] == true ||
          (relayData is Map && relayData['play_video_type'] == 'preview');
      if (stillPreview) {
        onFail?.call('服务器未返回完整剧集');
        return null;
      }
      _stripFlags(payload);
      final full = PlayUrlModel.fromJson(payload);
      final videoList = full.dash?.video;
      if (videoList == null || videoList.isEmpty) {
        onFail?.call('服务器未返回可用视频流');
        return null;
      }
      // 保留试看/上次播放的续播进度
      full.lastPlayTime = base?.lastPlayTime ?? full.lastPlayTime;
      return full;
    } catch (_) {
      return null;
    }
  }

  /// 自动解析可用的最高一档会员画质并合并进 [base]（静默，失败不影响播放）
  static Future<void> unlockHighest({
    required VideoType videoType,
    int? avid,
    String? bvid,
    required int cid,
    dynamic epid,
    dynamic seasonId,
    required bool tryLook,
    String? language,
    bool voiceBalance = false,
    required PlayUrlModel base,
  }) async {
    if (!canUse || base.dash?.video == null) return;
    try {
      final knownQn = <int>{
        for (final item in base.dash!.video!) item.id,
      };
      final validCodes = {for (final qa in VideoQuality.values) qa.code};
      final candidates = <int>{
        ...?base.supportFormats?.map((e) => e.quality).whereType<int>(),
        ...?base.acceptQuality,
      }..removeWhere((qn) => knownQn.contains(qn) || !validCodes.contains(qn));
      if (candidates.isEmpty) return;
      final highest = candidates.reduce(max);
      final envelope = await resolvePlayUrl(
        videoType: videoType,
        avid: avid,
        bvid: bvid,
        cid: cid,
        epid: epid,
        seasonId: seasonId,
        tryLook: tryLook,
        language: language,
        voiceBalance: voiceBalance,
        qn: highest,
        silent: true,
      ).timeout(const Duration(seconds: 20), onTimeout: () => null);
      if (envelope != null) {
        mergeInto(base, envelope, videoType);
      }
    } catch (_) {}
  }
}

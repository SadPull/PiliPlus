part of 'package:PiliPlus/pages/live_room/controller.dart';

mixin _LiveDMStreamMixin
    on
        GetxController,
        _LiveDMTrimMixin,
        _LiveSCMixin,
        _LiveDMMixin,
        _LiveBlockMixin {
  LiveMessageStream? _msgStream;
  LiveMessageStream? get msgStream => _msgStream;

  late final RxString title = ''.obs;
  late final RxnString onlineCount = RxnString();
  late final RxnString watchedShow = RxnString();
  Widget get watchedWidget => Obx(() {
    if (watchedShow.value case final watchedShow?) {
      return Text(
        watchedShow,
        style: const TextStyle(
          fontSize: 12,
          color: Colors.white,
        ),
      );
    }
    return const SizedBox.shrink();
  });

  void startLiveMsgStream() {
    if (messages.isEmpty) {
      prefetchDM();
      if (showSuperChat) getSuperChatMsg();
    }
    if (_msgStream != null) {
      return;
    }
    if (dmInfo != null) {
      initDm(dmInfo!);
      return;
    }
    LiveHttp.liveRoomGetDanmakuToken(roomId: roomId).then((res) {
      if (res case Success(:final response)) {
        initDm(dmInfo = response);
      }
    });
  }

  Future<void> initDm(LiveDmInfoData info) async {
    if (info.hostList.isEmpty) return;
    _msgStream =
        LiveMessageStream(
            streamToken: info.token,
            roomId: roomId,
            uid: Accounts.heartbeat.mid,
            servers: info.hostList
                .map((host) => 'wss://${host.host}:${host.wssPort}/sub')
                .toList(),
          )
          ..addEventListener(_danmakuListener)
          ..init();
  }

  LiveEmoteLoader? _emoteLoader;
  StreamSubscription? _emoteSetting;

  LiveEmoteLoader _createEmoteLoader(int id) {
    _emoteSetting ??= GStorage.setting
        .watch(key: SettingBoxKey.enableLiveDanmakuEmote)
        .listen((_) => _clearEmotes());
    return LiveEmoteLoader(
      loadImage: (url) async {
        final file = await CacheManager.manager.getSingleFile(
          ImageUtils.safeThumbnailUrl(url, quality: 10),
        );
        return decodeLiveEmote(await ImmutableBuffer.fromFilePath(file.path));
      },
      loadCatalog: () async {
        final groups = (await LiveHttp.getLiveEmoticons(roomId: id)).dataOrNull;
        return [
          if (groups != null)
            for (final group in groups) ...?group.emoticons,
        ];
      },
    );
  }

  void _clearEmotes() {
    _emoteLoader?.dispose();
    _emoteLoader = null;
  }

  void _showOverlay(
    DanmakuContentItem<DanmakuExtra> item,
    LiveMessageEmotes emotes,
    LiveDanmaku extra,
  ) {
    final controller = danmakuController;
    if (controller == null || isClosed) return;
    if (!Pref.enableLiveDanmakuEmote) {
      controller.addDanmaku(item);
      return;
    }

    final id = roomId;
    (_emoteLoader ??= _createEmoteLoader(id)).add(
      item,
      emotes,
      standalone: extra.dmType == 1,
      emit: (content) {
        if (!isClosed &&
            roomId == id &&
            identical(controller, danmakuController) &&
            plPlayerController.showDanmaku &&
            plPlayerController.enableShowLiveDanmaku.value &&
            !isBlocked(item.text, extra.mid)) {
          controller.addDanmaku(Pref.enableLiveDanmakuEmote ? content : item);
        }
      },
    );
  }

  void addDm(
    dynamic msg, {
    DanmakuContentItem<DanmakuExtra>? item,
    LiveMessageEmotes? emotes,
  }) {
    _trimDm();

    if (plPlayerController.showDanmaku) {
      if (item != null &&
          emotes != null &&
          msg is DanmakuMsg &&
          plPlayerController.enableShowLiveDanmaku.value) {
        _showOverlay(item, emotes, msg.extra);
      }
      if (autoScroll && !disableAutoScroll.value) {
        messages.add(msg);
        scrollToBottom();
        return;
      }
    }

    messages.addOnly(msg);
  }

  @pragma('vm:notify-debugger-on-exception')
  void _danmakuListener(dynamic obj) {
    try {
      // logger.i(' 原始弹幕消息 ======> ${jsonEncode(obj)}');
      switch (obj['cmd']) {
        case 'DANMU_MSG':
          final info = obj['info'];
          final first = info[0];
          final content = first[15];
          final user = content['user'];
          // final midHash = first[7];
          final uid = user['uid'] as int;
          final msg = info[1];
          if (isBlocked(msg, uid)) {
            return;
          }
          final rawExtra = content['extra'];
          final Map<String, dynamic> extra = rawExtra is String
              ? jsonDecode(rawExtra)
              : rawExtra;
          final name = user['base']['name'];
          final emotes = LiveMessageEmotes(first[13], extra['emots']);
          final checkInfo = info[9];
          final liveExtra = LiveDanmaku(
            id: extra['id_str'],
            mid: uid,
            dmType: extra['dm_type'],
            ts: checkInfo['ts'],
            ct: checkInfo['ct'],
          );
          Owner? reply;
          final replyMid = extra['reply_mid'];
          if (replyMid != null && replyMid != 0) {
            reply = Owner(
              mid: replyMid,
              name: extra['reply_uname'],
            );
          }
          addDm(
            DanmakuMsg(
              name: name,
              text: msg,
              emots: emotes.inline,
              uemote: emotes.single,
              extra: liveExtra,
              reply: reply,
              medalInfo: GlobalData().showMedal
                  ? UinfoMedal.lightMedal(user['medal'])
                  : null,
            ),
            emotes: emotes,
            item: DanmakuContentItem(
              msg,
              color: DanmakuOptions.blockColorful
                  ? Colors.white
                  : DmUtils.decimalToColor(extra['color']),
              type: DmUtils.getPosition(extra['mode']),
              // extra['send_from_me'] is invalid
              selfSend: isMainLogin && uid == mid,
              extra: liveExtra,
            ),
          );
          break;
        case 'SUPER_CHAT_MESSAGE' when showSuperChat:
          final item = SuperChatItem.fromJson(obj['data'], roomId);
          superChatMsg.insert(0, item);
          addDm(item);
          if (!enableFSSC) return;
          if (Platform.isAndroid && AndroidHelper.isPipMode) return;
          if (plPlayerController.showDanmaku &&
              (isFullScreen || plPlayerController.isDesktopPip)) {
            fsSC.value = item.copyWith(
              endTime: math.min(
                item.endTime,
                DateTime.now().millisecondsSinceEpoch ~/ 1000 + 10,
              ),
            );
          }
          break;
        // case 'SUPER_CHAT_MESSAGE_DELETE' when showSuperChat:
        //   if (obj['roomid'] == roomId) {
        //     final ids = obj['data']?['ids'] as List?;
        //     if (ids != null && ids.isNotEmpty) {
        //       if (superChatType == .valid) {
        //         superChatMsg.removeWhere((e) => ids.contains(e.id));
        //       } else {
        //         bool? refresh;
        //         for (final id in ids) {
        //           if (superChatMsg.firstWhereOrNull((e) => e.id == id)
        //               case final item?) {
        //             item.deleted = true;
        //             refresh ??= true;
        //           }
        //         }
        //         if (refresh ?? false) {
        //           superChatMsg.refresh();
        //         }
        //       }
        //     }
        //   }
        case 'WATCHED_CHANGE':
          watchedShow.value = obj['data']['text_large'];
          break;
        case 'ONLINE_RANK_COUNT':
          onlineCount.value = NumUtils.numFormat(obj['data']['count']);
          break;
        case 'ROOM_CHANGE':
          title.value = obj['data']['title'];
          break;
        case 'MESSAGEBOX_USER_MEDAL_CHANGE':
          if (kDebugMode) {
            debugPrint(Utils.jsonEncoder.convert(obj));
          }
          if (isMainLogin) {
            final json = obj['data']['uinfo_medal'];
            final updateRuid = json['ruid'];
            final medalRuid = medal.rawValue?.ruid;
            if (medalRuid == updateRuid ||
                (medalRuid == null && updateRuid == ruid)) {
              medal.value = .fromJson(json);
            }
          }
          break;
      }
    } catch (e, s) {
      if (kDebugMode) {
        Utils.reportError(e, s);
      }
    }
  }

  void stopLiveMsgStream() {
    _emoteSetting?.cancel();
    _emoteSetting = null;
    _clearEmotes();
    _msgStream?.close();
    _msgStream = null;
  }
}

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:PiliPlus/models_new/live/live_emote/emoticon.dart';
import 'package:PiliPlus/pages/live_room/live_emote_loader.dart';
import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

ui.Image _red([int width = 8, int height = 4]) {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const Color(0xffff0000), ui.BlendMode.src);
  final picture = recorder.endRecording();
  final image = picture.toImageSync(width, height);
  picture.dispose();
  return image;
}

LiveMessageEmotes _single(String id) => LiveMessageEmotes({
  'url': '//i0.hdslb.com/$id.png',
  'emoticon_unique': id,
}, null);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('decodes only the first frame of an animated GIF', () async {
    final bytes = await File('assets/images/live.gif').readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    expect(codec.frameCount, greaterThan(1));
    final first = (await codec.getNextFrame()).image;
    final actual = await decodeLiveEmote(
      await ui.ImmutableBuffer.fromUint8List(bytes),
    );
    expect(
      (await actual.toByteData())!.buffer.asUint8List(),
      (await first.toByteData())!.buffer.asUint8List(),
    );
    first.dispose();
    actual.dispose();
    codec.dispose();
  });

  testWidgets(
    'plain text is immediate, single images preserve raw data and share requests',
    (tester) async {
      final requests = <String>[];
      var catalogs = 0;
      final loader = LiveEmoteLoader(
        loadImage: (url) async {
          requests.add(url);
          return _red();
        },
        loadCatalog: () async {
          catalogs++;
          return [];
        },
      );
      final output = <DanmakuContentItem<int>>[];
      final item = DanmakuContentItem(
        '原文',
        type: .bottom,
        selfSend: true,
        extra: 17,
      );
      for (final id in [
        'official_1',
        'official_1',
        'room_6_2',
        'upower_[鼓掌]',
      ]) {
        loader.add(item, _single(id), standalone: true, emit: output.add);
      }
      loader.add(
        item,
        LiveMessageEmotes(null, null),
        standalone: false,
        emit: output.add,
      );
      expect(output, [item]);
      await tester.pump();
      expect(requests, hasLength(3));
      expect(requests.first, 'https://i0.hdslb.com/official_1.png');
      expect(catalogs, 0);
      expect(output, hasLength(5));
      for (final entry in output.skip(1)) {
        expect(entry.text, item.text);
        expect(entry.selfSend, isTrue);
        expect(entry.type, DanmakuItemType.bottom);
        expect(entry.extra, 17);
        expect(entry.images.single.start, 0);
        expect(entry.images.single.end, item.text.length);
      }
      loader.dispose();
      expect(output.last.images.single.image.debugDisposed, isTrue);
    },
  );

  testWidgets(
    'mixed text uses escaped repeated tokens, unique IDs and a shared room catalog',
    (tester) async {
      var catalogs = 0;
      final urls = <String>[];
      final loader = LiveEmoteLoader(
        loadImage: (url) async {
          urls.add(url);
          if (url.endsWith('bad')) throw const FormatException();
          return _red();
        },
        loadCatalog: () async {
          catalogs++;
          return [
            Emoticon(
              emoji: '[赞]',
              emoticonUnique: 'room_6_2',
              url: 'https://i0.hdslb.com/like',
            ),
          ];
        },
      );
      final emotes = LiveMessageEmotes({}, {
        '[a+]': {'url': '//i0.hdslb.com/a'},
        '[坏]': {'url': 'https://i0.hdslb.com/bad'},
        '[无]': {'url': 'file:///local'},
        '': {'url': 'https://i0.hdslb.com/b'},
        '[错]': 1,
      });
      expect(emotes.inline!.keys, ['[a+]', '[坏]']);
      final output = <DanmakuContentItem>[];
      const text = '😀[a+][a+]字[赞][无][错][坏]';
      loader
        ..add(
          DanmakuContentItem(text),
          emotes,
          standalone: false,
          emit: output.add,
        )
        ..add(
          DanmakuContentItem('房间表情'),
          LiveMessageEmotes({'emoticon_unique': 'room_6_2'}, null),
          standalone: true,
          emit: output.add,
        );
      await tester.pump();
      expect(catalogs, 1);
      expect(urls, hasLength(3));
      final spans = output.singleWhere((m) => m.text == text).images;
      expect(spans.map((s) => text.substring(s.start, s.end)), [
        '[a+]',
        '[a+]',
        '[赞]',
      ]);
      expect(output.singleWhere((m) => m.text != text).images.single.end, 4);
      loader.dispose();
    },
  );

  testWidgets(
    'one 800ms budget covers catalog and download, late images never replay',
    (tester) async {
      final pending = Completer<ui.Image>();
      final loader = LiveEmoteLoader(
        loadImage: (_) => pending.future,
        loadCatalog: () async {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          return [Emoticon(emoji: '[赞]', url: 'https://i0.hdslb.com/a')];
        },
      );
      final output = <DanmakuContentItem>[];
      final item = DanmakuContentItem('[赞]');
      loader.add(
        item,
        LiveMessageEmotes(null, null),
        standalone: false,
        emit: output.add,
      );
      await tester.pump(const Duration(milliseconds: 799));
      expect(output, isEmpty);
      await tester.pump(const Duration(milliseconds: 1));
      expect(output, [item]);
      pending.complete(_red());
      await tester.pump();
      expect(output, [item]);
      loader.dispose();
    },
  );

  testWidgets('bounded concurrent requests and disposal cancel queued work', (
    tester,
  ) async {
    final downloads = <Completer<ui.Image>>[];
    final loader = LiveEmoteLoader(
      loadImage: (_) {
        final download = Completer<ui.Image>();
        downloads.add(download);
        return download.future;
      },
      loadCatalog: () async => [],
    );
    final output = <DanmakuContentItem>[];
    for (var i = 0; i < 12; i++) {
      loader.add(
        DanmakuContentItem('x'),
        _single('official_$i'),
        standalone: true,
        emit: output.add,
      );
    }
    await tester.pump();
    expect(downloads, hasLength(4));
    downloads.first.complete(_red());
    await tester.pump();
    expect(downloads, hasLength(5));
    loader.dispose();
    final lateImages = [for (final _ in downloads.skip(1)) _red()];
    for (var i = 0; i < lateImages.length; i++) {
      downloads[i + 1].complete(lateImages[i]);
    }
    await tester.pump(const Duration(seconds: 1));
    expect(downloads, hasLength(5));
    expect(output, hasLength(1));
    expect(lateImages.every((image) => image.debugDisposed), isTrue);
  });

  testWidgets(
    'timed-out queue entries are skipped unless another message still needs them',
    (tester) async {
      final downloads = <Completer<ui.Image>>[];
      final loader = LiveEmoteLoader(
        loadImage: (_) {
          final download = Completer<ui.Image>();
          downloads.add(download);
          return download.future;
        },
        loadCatalog: () async => [],
      );
      final output = <DanmakuContentItem>[];
      void send(int i) => loader.add(
        DanmakuContentItem('x'),
        _single('official_$i'),
        standalone: true,
        emit: output.add,
      );
      for (var i = 0; i < 6; i++) {
        send(i);
      }
      await tester.pump(const Duration(milliseconds: 400));
      send(5);
      await tester.pump(const Duration(milliseconds: 400));
      expect(output, hasLength(6));
      expect(output.every((item) => item.images.isEmpty), isTrue);
      for (final pending in downloads) {
        pending.complete(_red());
      }
      await tester.pump();
      expect(downloads, hasLength(5));
      downloads.last.complete(_red());
      await tester.pump();
      expect(output.last.images, hasLength(1));
      loader.dispose();
    },
  );

  testWidgets('unavailable room catalog leaves unknown tokens intact', (
    tester,
  ) async {
    final loader = LiveEmoteLoader(
      loadImage: (_) => throw StateError('unexpected download'),
      loadCatalog: () async => throw StateError('login required'),
    );
    final output = <DanmakuContentItem>[];
    final item = DanmakuContentItem('[未知]');
    loader.add(
      item,
      LiveMessageEmotes(null, null),
      standalone: false,
      emit: output.add,
    );
    await tester.pump();
    expect(output, [item]);
    loader.dispose();
  });

  for (final (side, count) in [(8, 128), (256, 64)]) {
    testWidgets('LRU evicts after $count images at $side px', (tester) async {
      final images = <ui.Image>[];
      final loader = LiveEmoteLoader(
        loadImage: (_) async {
          images.add(_red(side, side));
          return images.last;
        },
        loadCatalog: () async => [],
      );
      Future<void> send(int i) async {
        loader.add(
          DanmakuContentItem('x'),
          _single('official_$i'),
          standalone: true,
          emit: (_) {},
        );
        await tester.pump();
      }

      for (var i = 0; i < count; i++) {
        await send(i);
      }
      expect(images.first.debugDisposed, isFalse);
      await send(0);
      await send(count);
      expect(images, hasLength(count + 1));
      expect(images[0].debugDisposed, isFalse);
      expect(images[1].debugDisposed, isTrue);
      loader.dispose();
      expect(images.every((image) => image.debugDisposed), isTrue);
    });
  }

  testWidgets(
    'changing image scale reflows live emotes without changing text size',
    (tester) async {
      late DanmakuController<int> controller;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 1),
            child: DanmakuScreen<int>(
              createdController: (c) => controller = c,
              option: const DanmakuOption(
                fontSize: 20,
                imageScale: 2,
                strokeWidth: 2,
              ),
            ),
          ),
        ),
      );
      final source = _red();
      for (final type in [
        DanmakuItemType.scroll,
        DanmakuItemType.top,
        DanmakuItemType.bottom,
      ]) {
        expect(
          controller.addDanmaku(
            DanmakuContentItem<int>(
              'a[x]b',
              type: type,
              images: [DanmakuImageSpan(1, 4, source)],
            ),
          ),
          isTrue,
        );
      }
      source.dispose();
      expect(
        controller.addDanmaku(DanmakuContentItem<int>('ab', type: .top)),
        isTrue,
      );
      await tester.pump();
      final top = controller.staticDanmaku.first!;
      final plain = controller.staticDanmaku[1]!;
      final scroll = controller.scrollDanmaku.first.single;
      final originalTracks = controller.trackCount;
      expect(controller.staticDanmaku.last!.width, closeTo(122, 0.1));
      expect(plain.width, closeTo(42, 0.1));
      final textRaster = plain.image;
      for (final scale in [2.0, 3.0, 1.0]) {
        controller.updateOption(controller.option.copyWith(imageScale: scale));
        await tester.pump();
        expect(top.width, closeTo(42 + 40 * scale, 0.1));
        expect(scroll.width, top.width);
        expect(plain.image, same(textRaster));
        expect(plain.width, closeTo(42, 0.1));
        if (scale == 3) expect(controller.trackCount, lessThan(originalTracks));
        if (scale == 1) {
          expect(controller.trackCount, greaterThan(originalTracks));
        }
        final raster = top.image!;
        final pixels = (await tester.runAsync(raster.toByteData))!;
        final center = raster.height ~/ 2 * raster.width;
        expect(pixels.getUint32(4 * (center + 30)), 0xff0000ff);
        expect(pixels.getUint32(4 * (center + raster.width - 10)), 0xffffffff);
        // At 100% the configured 1.6 line height still reserves 32 px.
        final secondRow = scale == 1 ? 32.0 : top.height;
        expect(
          controller.findSingleDanmaku(Offset(400, secondRow + 2))?.$2,
          same(plain),
        );
      }
      controller.updateOption(
        controller.option.copyWith(imageScale: 3, area: 0.1),
      );
      await tester.pump();
      expect(controller.trackCount, 1);
      expect(top.width, closeTo(162, 0.1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'canvas paints inline images on all tracks and relayout survives cache disposal',
    (tester) async {
      late DanmakuController<int> controller;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 1),
            child: DanmakuScreen<int>(
              createdController: (c) => controller = c,
              option: const DanmakuOption(fontSize: 20, strokeWidth: 2),
            ),
          ),
        ),
      );
      final image = _red();
      for (final type in [
        DanmakuItemType.scroll,
        DanmakuItemType.top,
        DanmakuItemType.bottom,
      ]) {
        expect(
          controller.addDanmaku(
            DanmakuContentItem<int>(
              'a[x]b[x]',
              type: type,
              extra: 8,
              images: [
                DanmakuImageSpan(1, 4, image),
                DanmakuImageSpan(5, 8, image),
              ],
            ),
          ),
          isTrue,
        );
      }
      image.dispose();
      await tester.pump();
      final top = controller.staticDanmaku.first!;
      final bottom = controller.staticDanmaku.last!;
      final scroll = controller.scrollDanmaku.first.single;
      expect(top.width, closeTo(122, 0.1));
      expect(scroll.width, top.width);
      expect(bottom.width, top.width);
      final hit = controller
          .findSingleDanmaku(Offset(top.xPosition + 30, 5))!
          .$2;
      expect(hit.content.text, 'a[x]b[x]');
      expect(hit.content.extra, 8);
      final pixels = (await tester.runAsync(() => top.image!.toByteData()))!;
      final center = (top.image!.height ~/ 2) * top.image!.width;
      for (final x in [40, 100]) {
        expect(pixels.getUint32(4 * (center + x)), 0xff0000ff);
      }
      expect(pixels.getUint32(4 * (center + 70)), 0xffffffff);
      controller.updateOption(
        controller.option.copyWith(
          fontSize: 30,
          strokeWidth: 0,
          lineHeight: 1.5,
        ),
      );
      await tester.pump();
      expect(top.width, closeTo(180, 0.1));
      expect(bottom.content.images.first.image.debugDisposed, isTrue);
      expect(top.content.images.first.image.debugDisposed, isFalse);
      controller.clear();
      expect(top.content.images.first.image.debugDisposed, isTrue);
      expect(scroll.content.images.last.image.debugDisposed, isTrue);
      final loader =
          LiveEmoteLoader(
            loadImage: (_) async => _red(),
            loadCatalog: () async => [],
          )..add(
            DanmakuContentItem<int>('单个表情', type: .top),
            _single('room_6_2'),
            standalone: true,
            emit: controller.addDanmaku,
          );
      await tester.pump();
      loader.dispose();
      final single = controller.staticDanmaku.first!;
      expect(single.width, closeTo(60, 0.1));
      final bytes = (await tester.runAsync(() => single.image!.toByteData()))!;
      expect(
        bytes.getUint32(
          4 * (single.image!.height ~/ 2 * single.image!.width + 30),
        ),
        0xff0000ff,
      );
      await tester.pumpWidget(const SizedBox());
      expect(single.content.images.first.image.debugDisposed, isTrue);
    },
  );
}

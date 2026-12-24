import 'dart:async';
import 'dart:ui' as ui;

import 'package:PiliPlus/models_new/live/live_danmaku/live_emote.dart';
import 'package:PiliPlus/models_new/live/live_emote/emoticon.dart';
import 'package:canvas_danmaku/canvas_danmaku.dart';

String? _imageUrl(Object? value) {
  if (value is! String || value.isEmpty) return null;
  final uri = Uri.tryParse(value.startsWith('//') ? 'https:$value' : value);
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return uri.replace(scheme: 'https').toString();
}

/// Parse each entry separately so a malformed emoticon cannot drop a message.
class LiveMessageEmotes {
  final BaseEmote? single;
  final String? unique;
  final Map<String, BaseEmote>? inline;

  LiveMessageEmotes(Object? uemote, Object? emots)
    : single = _parse(uemote),
      unique = switch (uemote) {
        {'emoticon_unique': final String id} when id.isNotEmpty => id,
        _ => null,
      },
      inline = _parseInline(emots);

  static BaseEmote? _parse(Object? data) {
    if (data is! Map) return null;
    final url = _imageUrl(data['url']);
    if (url == null) return null;
    double? dimension(Object? n) =>
        n is num && n.isFinite && n > 0 ? n.toDouble() : null;
    return BaseEmote.fromJson({
      'url': url,
      'emoticon_unique': data['emoticon_unique'] is String
          ? data['emoticon_unique']
          : '',
      'width': dimension(data['width']) ?? 24,
      'height': dimension(data['height']),
    });
  }

  static Map<String, BaseEmote>? _parseInline(Object? data) {
    if (data is! Map || data.isEmpty) return null;
    final result = <String, BaseEmote>{};
    for (final entry in data.entries) {
      final key = entry.key;
      if (key is! String || key.isEmpty) continue;
      if (_parse(entry.value) case final emote?) result[key] = emote;
    }
    return result.isEmpty ? null : result;
  }
}

Future<ui.Image> decodeLiveEmote(ui.ImmutableBuffer buffer) async {
  final codec = await ui.instantiateImageCodecWithSize(
    buffer,
    getTargetSize: (width, height) {
      if (width <= 256 && height <= 256) return const ui.TargetImageSize();
      return width > height
          ? const ui.TargetImageSize(width: 256)
          : const ui.TargetImageSize(height: 256);
    },
  );
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

typedef _Match = (int, int, String);

/// One instance per live stream. The emit callback borrows images synchronously.
class LiveEmoteLoader {
  LiveEmoteLoader({required this.loadImage, required this.loadCatalog});

  final Future<ui.Image> Function(String url) loadImage;
  final Future<Iterable<Emoticon>> Function() loadCatalog;

  static const _maxEntries = 128;
  static const _maxBytes = 16 * 1024 * 1024;
  static const _budget = Duration(milliseconds: 800);
  static final _token = RegExp(r'\[[^\[\]\r\n]{1,64}\]');
  final _cache = <String, ui.Image>{};
  final _pending = <String, Completer<void>>{};
  // Each queued URL keeps only the messages still interested in it.
  final _queue = <String, Set<Object>>{};
  Future<Map<String, String>>? _catalog;
  int _bytes = 0;
  int _active = 0;
  bool _disposed = false;

  void add<T>(
    DanmakuContentItem<T> item,
    LiveMessageEmotes emotes, {
    required bool standalone,
    required void Function(DanmakuContentItem<T>) emit,
  }) {
    if (_disposed) return;
    final text = item.text;
    if (emotes.single == null &&
        emotes.inline == null &&
        emotes.unique == null &&
        !standalone &&
        !_token.hasMatch(text)) {
      emit(item);
      return;
    }
    // A late catalogue response must not start downloads for expired messages.
    final request = Object();
    var expired = false;
    Future<List<_Match>> prepare() async {
      final matches = await _resolve(text, emotes, standalone);
      if (_disposed || expired) return [];
      final urls = matches.map((match) => match.$3).toSet();
      await Future.wait(urls.map((url) => _warm(url, request)));
      return matches;
    }

    prepare()
        .timeout(
          _budget,
          onTimeout: () {
            expired = true;
            _queue.removeWhere((url, waiting) {
              if (!waiting.remove(request) || waiting.isNotEmpty) return false;
              _pending.remove(url)?.complete();
              return true;
            });
            return [];
          },
        )
        .then((matches) {
          if (_disposed) return;
          final spans = <DanmakuImageSpan>[];
          for (final (start, end, url) in matches) {
            if (_touch(url) case final image?) {
              spans.add(DanmakuImageSpan(start, end, image));
            }
          }
          emit(spans.isEmpty ? item : item.withImages(spans));
        });
  }

  Future<List<_Match>> _resolve(
    String text,
    LiveMessageEmotes emotes,
    bool standalone,
  ) async {
    if (emotes.single case final single?) return [(0, text.length, single.url)];
    final urls = <String, String>{
      for (final entry
          in emotes.inline?.entries ?? const <MapEntry<String, BaseEmote>>[])
        if (text.contains(entry.key)) entry.key: entry.value.url,
    };
    final unknown = _token
        .allMatches(text)
        .map((m) => m[0]!)
        .where((key) => !urls.containsKey(key))
        .toSet();
    if (unknown.isNotEmpty ||
        emotes.unique != null ||
        (standalone && urls.isEmpty)) {
      final catalog = await (_catalog ??= _readCatalog());
      if (standalone || emotes.unique != null) {
        final url = catalog[emotes.unique] ?? catalog[text];
        if (url != null) return [(0, text.length, url)];
      }
      for (final token in unknown) {
        if (catalog[token] case final url?) urls[token] = url;
      }
    }
    if (urls.isEmpty) return [];
    final keys = urls.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    final pattern = RegExp(keys.map(RegExp.escape).join('|'));
    return [
      for (final m in pattern.allMatches(text)) (m.start, m.end, urls[m[0]]!),
    ];
  }

  Future<Map<String, String>> _readCatalog() async {
    final result = <String, String>{};
    try {
      for (final emote in await loadCatalog()) {
        final url = _imageUrl(emote.url);
        if (url == null) continue;
        for (final key in [emote.emoticonUnique, emote.emoji]) {
          if (key != null && key.isNotEmpty) result[key] = url;
        }
      }
    } catch (_) {
      // The catalogue can be unavailable for logged-out viewers.
    }
    return result;
  }

  ui.Image? _touch(String url) {
    final image = _cache.remove(url);
    if (image != null) _cache[url] = image;
    return image;
  }

  Future<void> _warm(String url, Object request) {
    if (_touch(url) != null) return Future.value();
    if (_pending[url] case final existing?) {
      _queue[url]?.add(request);
      return existing.future;
    }
    if (_pending.length >= _maxEntries) return Future.value();
    final done = _pending[url] = Completer<void>();
    _queue[url] = {request};
    _drain();
    return done.future;
  }

  void _drain() {
    while (!_disposed && _active < 4 && _queue.isNotEmpty) {
      _active++;
      final url = _queue.keys.first;
      _queue.remove(url);
      unawaited(_download(url));
    }
  }

  static int _size(ui.Image image) => image.width * image.height * 4;

  Future<void> _download(String url) async {
    try {
      final image = await loadImage(url);
      if (_disposed || _size(image) > _maxBytes) {
        image.dispose();
        return;
      }
      _cache[url] = image;
      _bytes += _size(image);
      while (_cache.length > _maxEntries || _bytes > _maxBytes) {
        final evicted = _cache.remove(_cache.keys.first)!;
        _bytes -= _size(evicted);
        evicted.dispose();
      }
    } catch (_) {
      // Keep the corresponding text on network or codec errors.
    } finally {
      _active--;
      _pending.remove(url)?.complete();
      _drain();
    }
  }

  void dispose() {
    _disposed = true;
    _queue.clear();
    for (final pending in _pending.values) {
      pending.complete();
    }
    _pending.clear();
    for (final image in _cache.values) {
      image.dispose();
    }
    _cache.clear();
  }
}

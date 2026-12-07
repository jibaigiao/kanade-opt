import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/data_ext.dart';
import '../src/rust/api/music.dart' as api;
import '../src/rust/api/types.dart';

/// 下载列表和进度。记录在 Rust 的数据库里，这里只是一份跟着改动更新的副本。
class DownloadController extends ChangeNotifier {
  DownloadController() {
    _reload();
    _sub = api.watchDownloads().listen(_onEvent);
  }

  final _items = <String, DownloadItem>{};
  late final StreamSubscription<DownloadEvent> _sub;
  late int concurrency = api.getDownloadConcurrency();
  late bool wifiOnly = api.getDownloadWifiOnly();

  /// 桌面的下载文件夹；Android 固定存到 MediaStore。
  late String dir = api.getDownloadDir();
  late bool embedLyrics = api.getDownloadEmbedLyrics();

  final _live = <String, ValueNotifier<DownloadItem>>{};

  DownloadItem? item(String mid) => _items[mid];

  /// 先加入的在前。
  Iterable<DownloadItem> get items => _items.values;

  /// 已导入或扫描到的本地歌曲（新的在前）。
  List<Song> get localSongs => [
    for (final d in _items.values.toList().reversed)
      if (d.state == DownloadState.done && isLocalSong(d.song)) d.song,
  ];

  /// 取出最近一次 `importFiles` / `importFolder` 涉及的全部本地歌曲（含已存在重选的），供一键加入「我喜欢」。
  List<Song> lastImportedSongs() {
    final raw = api.getPref(key: '_last_imported_mids');
    if (raw == null || raw.isEmpty) return const [];
    try {
      final mids = (jsonDecode(raw) as List<dynamic>).cast<String>();
      return [
        for (final mid in mids)
          if (_items[mid] case final d? when d.state == DownloadState.done)
            d.song,
      ];
    } catch (_) {
      return const [];
    }
  }

  /// 这首歌的最新记录，下载进度也跟着变。只有进度往前走时不通知本控制器的监听者，
  /// 免得整个下载页每 300ms 重建一次；要显示进度的地方监听这个。
  ValueListenable<DownloadItem> live(DownloadItem d) =>
      // 已移出列表、还在淡出的行不再登记
      _items.containsKey(d.song.mid)
      ? _live.putIfAbsent(d.song.mid, () => ValueNotifier(d))
      : ValueNotifier(d);

  bool get waitingForWifi => api.downloadWaitingForWifi();

  void _reload() {
    _items.clear();
    for (final d in api.getDownloads()) {
      _items[d.song.mid] = d;
    }
    _live.removeWhere((mid, live) {
      final d = _items[mid];
      if (d != null) live.value = d;
      return d == null;
    });
  }

  void _put(DownloadItem d) {
    final old = _items[d.song.mid];
    _items[d.song.mid] = d;
    _live[d.song.mid]?.value = d;
    if (old == null ||
        old.state != d.state ||
        old.quality != d.quality ||
        old.error != d.error ||
        old.file != d.file) {
      notifyListeners();
    }
  }

  // 移出列表的行还在淡出，可能还在监听，不 dispose
  void _drop(String mid) {
    _items.remove(mid);
    _live.remove(mid);
    notifyListeners();
  }

  void _onEvent(DownloadEvent e) {
    switch (e) {
      case DownloadEvent_Changed(field0: final d):
        _put(d);
      case DownloadEvent_Removed(:final mid):
        _drop(mid);
    }
  }

  Future<void> download(List<Song> songs, Quality quality) =>
      api.downloadSongs(songs: songs, quality: quality);

  Future<void> pause(List<String> mids) => api.pauseDownloads(mids: mids);

  /// 继续暂停的、重试失败的。
  Future<void> resume(List<String> mids) => api.resumeDownloads(mids: mids);

  /// 按下载文件夹里的文件补回记录（重装后用），返回补回的首数。
  /// Android 上要先授权读文件夹，用户拒绝时返回 null。
  Future<int?> restore() async {
    if (Platform.isAndroid &&
        await const MethodChannel('kanade/downloads')
                .invokeMethod<bool>('pickFolder') !=
            true) {
      return null;
    }
    final n = await api.restoreDownloads();
    _reload();
    notifyListeners();
    return n;
  }

  static const _audioExtensions = [
    'flac',
    'mp3',
    'm4a',
    'ogg',
    'wav',
    'opus',
    'aac',
    'lrc',
  ];

  /// 选择音频文件导入本地歌曲；取消选择返回 null。
  Future<int?> importFiles() async {
    final List<String> entries;
    if (Platform.isAndroid) {
      final picked = await const MethodChannel(
        'kanade/downloads',
      ).invokeListMethod<String>('pickAudioFiles');
      if (picked == null || picked.isEmpty) return null;
      entries = picked;
    } else {
      final files = await openFiles(
        acceptedTypeGroups: const [
          XTypeGroup(label: 'Audio', extensions: _audioExtensions),
        ],
      );
      if (files.isEmpty) return null;
      entries = [
        for (final f in files)
          '${f.path}\t${f.name}\t${await f.length()}\t',
      ];
    }
    final n = await api.importLocalSongs(entries: entries);
    _reload();
    notifyListeners();
    return n;
  }

  /// 选择文件夹批量扫描导入本地歌曲；取消选择返回 null。
  Future<int?> importFolder() async {
    final List<String> entries;
    if (Platform.isAndroid) {
      final picked = await const MethodChannel(
        'kanade/downloads',
      ).invokeListMethod<String>('pickLocalFolder');
      if (picked == null) return null;
      entries = picked;
    } else {
      final path = await getDirectoryPath();
      if (path == null) return null;
      entries = await _scanDesktopDirectory(Directory(path));
    }
    final n = await api.importLocalSongs(entries: entries);
    _reload();
    notifyListeners();
    return n;
  }

  static Future<List<String>> _scanDesktopDirectory(Directory root) async {
    final out = <String>[];
    Future<void> walk(Directory dir, int depth) async {
      if (depth > 4) return;
      try {
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is Directory) {
            await walk(entity, depth + 1);
          } else if (entity is File) {
            final name = entity.uri.pathSegments.lastWhere(
              (s) => s.isNotEmpty,
              orElse: () => entity.path,
            );
            final dot = name.lastIndexOf('.');
            if (dot < 0) continue;
            final ext = name.substring(dot + 1).toLowerCase();
            if (!_audioExtensions.contains(ext)) continue;
            final len = await entity.length();
            out.add('${entity.path}\t$name\t$len\t');
          }
        }
      } catch (_) {}
    }

    await walk(root, 0);
    return out;
  }

  Future<void> remove(String mid) => api.removeDownload(mid: mid);

  Future<void> setConcurrency(int n) {
    concurrency = n;
    notifyListeners();
    return api.setDownloadConcurrency(n: n);
  }

  Future<void> setWifiOnly(bool on) {
    wifiOnly = on;
    notifyListeners();
    return api.setDownloadWifiOnly(enabled: on);
  }

  void setDir(String path) {
    api.setDownloadDir(dir: path);
    dir = api.getDownloadDir();
    notifyListeners();
  }

  void setEmbedLyrics(bool on) {
    api.setDownloadEmbedLyrics(enabled: on);
    embedLyrics = on;
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(_sub.cancel());
    super.dispose();
  }
}

/// 需要整首解码的音质下载下来是 WAV。
bool savesAsWav(Quality q) =>
    q == Quality.dts || q == Quality.ra360 || q == Quality.aicodec;

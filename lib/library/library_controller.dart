import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../auth/auth_controller.dart';
import '../data/data_ext.dart';
import '../src/rust/api/music.dart' as api;
import '../src/rust/api/types.dart';

/// 红心状态和自己的歌单。写操作只在用户点击后发出。
/// 在线歌曲同步到 QQ 音乐「我喜欢」，本地歌曲（`local:...`）保存在本机数据库并合并进「我喜欢」顶部。
class LibraryController extends ChangeNotifier {
  LibraryController(this._auth) {
    _loadLikedLocal();
    _auth.addListener(_onAuthChanged);
    _onAuthChanged();
  }

  static const _localLikedPrefKey = 'liked_local_mids';

  final AuthController _auth;
  Set<int> _liked = {};

  /// 已加红心的本地歌曲 mid（最新加入的排在最前）。
  final List<String> _likedLocal = [];
  final Set<String> _likedLocalSet = {};
  int _localLikedRevision = 0;

  /// 本地红心集合变更序号，用于 Android 双进程之间同步 `pref:liked_local_mids`。
  int get localLikedRevision => _localLikedRevision;

  int get likedLocalCount => _likedLocal.length;

  /// 正在提交的歌曲，防止连点。
  final Set<int> _pending = {};

  List<String> _readLikedLocalFromStore() {
    final raw = api.getPref(key: _localLikedPrefKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final seen = <String>{};
      return [
        for (final item in jsonDecode(raw) as List<dynamic>)
          if (item is String && item.startsWith('local:') && seen.add(item))
            item,
      ];
    } catch (_) {
      return const [];
    }
  }

  void _loadLikedLocal() {
    final loaded = _readLikedLocalFromStore();
    _likedLocal
      ..clear()
      ..addAll(loaded);
    _likedLocalSet
      ..clear()
      ..addAll(loaded);
  }

  /// 从共享 SQLite 重新读取本地红心列表（供 Android `:playback` 与界面进程同步）。
  bool reloadLikedLocal({bool notify = true}) {
    final next = _readLikedLocalFromStore();
    if (listEquals(next, _likedLocal)) return false;
    _likedLocal
      ..clear()
      ..addAll(next);
    _likedLocalSet
      ..clear()
      ..addAll(next);
    _localLikedRevision++;
    _playlistsVersion++;
    if (notify) notifyListeners();
    return true;
  }

  void _saveLikedLocal() {
    _localLikedRevision++;
    api.setPref(key: _localLikedPrefKey, value: jsonEncode(_likedLocal));
  }

  bool isLiked(Song s) => isLocalSong(s)
      ? _likedLocalSet.contains(s.mid)
      : _liked.contains(s.id.toInt());

  /// 刚加上红心的歌，在通知之前发出；“我喜欢”页面拿它插到最前面。
  Stream<Song> get songLiked => _songLiked.stream;
  final _songLiked = StreamController<Song>.broadcast(sync: true);

  bool _like(Song s) {
    if (isLocalSong(s)) {
      if (!_likedLocalSet.add(s.mid)) return false;
      _likedLocal.insert(0, s.mid);
      _saveLikedLocal();
      _songLiked.add(s);
      return true;
    }
    final added = _liked.add(s.id.toInt());
    if (added) _songLiked.add(s);
    return added;
  }

  bool _unlike(Song s) {
    if (isLocalSong(s)) {
      if (!_likedLocalSet.remove(s.mid)) return false;
      _likedLocal.remove(s.mid);
      _saveLikedLocal();
      return true;
    }
    return _liked.remove(s.id.toInt());
  }

  void _setLiked(Song s, bool liked) {
    // 提交途中被 dispose 了
    if (_songLiked.isClosed) return;
    liked ? _like(s) : _unlike(s);
  }

  void updateLiked(Song song, bool liked) {
    final changed = liked ? _like(song) : _unlike(song);
    if (changed) notifyListeners();
  }

  /// 批量把本地歌曲加入「我喜欢」（导入本地歌曲勾选「同时加入我喜欢」或多选喜欢时用），返回新加入的首数。
  int likeLocalSongs(Iterable<Song> songs) {
    var added = 0;
    // 逆序插入顶部，保持原列表顺序
    for (final s in songs.toList().reversed) {
      if (!isLocalSong(s)) continue;
      if (_likedLocalSet.add(s.mid)) {
        _likedLocal.insert(0, s.mid);
        _songLiked.add(s);
        added++;
      }
    }
    if (added > 0) {
      _saveLikedLocal();
      _playlistsVersion++;
      notifyListeners();
    }
    return added;
  }

  /// 清理已被彻底移除记录的本地歌曲红心残留。
  void removeLocalMid(String mid) {
    if (!_likedLocalSet.remove(mid)) return;
    _likedLocal.remove(mid);
    _saveLikedLocal();
    _playlistsVersion++;
    notifyListeners();
  }

  /// 当前仍存在的本地「我喜欢」歌曲列表（按收藏时间从新到旧）。
  List<Song> get likedLocalSongs {
    if (_likedLocal.isEmpty) return const [];
    final out = <Song>[];
    final missing = <String>[];
    try {
      final byMid = {
        for (final d in api.getDownloads())
          if (d.state == DownloadState.done) d.song.mid: d.song,
      };
      for (final mid in _likedLocal) {
        if (byMid[mid] case final song?) {
          out.add(song);
        } else {
          missing.add(mid);
        }
      }
    } catch (_) {
      // 单测未实现 getDownloads 时跳过清理
    }
    if (missing.isNotEmpty) {
      _likedLocal.removeWhere(missing.contains);
      _likedLocalSet.removeAll(missing);
      _saveLikedLocal();
    }
    return out;
  }

  int get likedCount => _liked.length + _likedLocal.length;

  /// 在线歌需要登录；本地歌任何时候都能加红心。
  bool get canLike => _auth.loggedIn;

  bool canLikeSong(Song? s) => s != null && (isLocalSong(s) || _auth.loggedIn);

  bool isPending(Song s) =>
      !isLocalSong(s) && _pending.contains(s.id.toInt());

  /// 登录状态每变一次加一，之前发出的红心请求回来时不再算数。
  int _authGeneration = 0;

  void _onAuthChanged() {
    _authGeneration++;
    _liked = {};
    _loadingPlaylists = null;
    notifyListeners();
    if (_auth.loggedIn) unawaited(refreshLiked());
  }

  Future<void> refreshLiked() async {
    final generation = _authGeneration;
    try {
      final ids = await api.getLikedSongIds();
      if (generation != _authGeneration) return;
      _liked = ids.map((e) => e.toInt()).toSet();
      notifyListeners();
    } catch (_) {
      // 拿不到红心列表只影响图标显示，点击时会照常提交
    }
  }

  /// 切换红心，返回新状态；失败时抛出 ApiError，状态保持不变。
  Future<bool> toggleLike(Song s) async {
    if (isLocalSong(s)) {
      final liked = !isLiked(s);
      liked ? _like(s) : _unlike(s);
      _playlistsVersion++;
      notifyListeners();
      return liked;
    }
    final id = s.id.toInt();
    if (_pending.contains(id)) return isLiked(s);
    final liked = !_liked.contains(id);
    _pending.add(id);
    notifyListeners();
    try {
      await api.setSongLiked(songId: s.id, liked: liked);
      _setLiked(s, liked);
      return liked;
    } finally {
      _pending.remove(id);
      notifyListeners();
    }
  }

  Future<List<MyPlaylist>> myPlaylists() => api.getMyPlaylists();

  /// 歌单列表（名字、歌曲数）每次被改动后加一，列表页用它作 key 重新加载。
  int get playlistsVersion => _playlistsVersion;
  int _playlistsVersion = 0;

  /// 改动前发出的请求拿到的是旧列表，改动后不再共用。
  void _playlistsChanged() {
    _loadingPlaylists = null;
    _playlistsVersion++;
    notifyListeners();
  }

  Future<List<PlaylistBrief>>? _loadingPlaylists;

  /// 侧栏和“我的”同时要歌单列表时共用一次请求。
  Future<List<PlaylistBrief>> userPlaylists() {
    if (_loadingPlaylists case final f?) return f;
    late final Future<List<PlaylistBrief>> f;
    f = api.getUserPlaylists().whenComplete(() {
      if (identical(_loadingPlaylists, f)) _loadingPlaylists = null;
    });
    return _loadingPlaylists = f;
  }

  Future<MyPlaylist> createPlaylist(String name) async {
    final playlist = await api.createPlaylist(name: name);
    _playlistsChanged();
    return playlist;
  }

  Future<void> addToPlaylist(MyPlaylist p, Song s) async {
    if (isLocalSong(s)) {
      if (isLikedPlaylist(p)) {
        if (_like(s)) {
          _playlistsVersion++;
          notifyListeners();
        }
      }
      return;
    }
    await api.addSongToPlaylist(dirId: p.dirId, songId: s.id);
    if (isLikedPlaylist(p)) _setLiked(s, true);
    _playlistsChanged();
  }

  Future<void> removeFromPlaylist(MyPlaylist p, Song s) async {
    if (isLocalSong(s)) {
      if (isLikedPlaylist(p) && _unlike(s)) {
        _playlistsVersion++;
        notifyListeners();
      }
      return;
    }
    await api.removeSongFromPlaylist(dirId: p.dirId, songId: s.id);
    if (isLikedPlaylist(p)) _setLiked(s, false);
    _playlistsChanged();
  }

  Future<void> renamePlaylist(MyPlaylist p, String name) async {
    await api.renamePlaylist(dirId: p.dirId, name: name);
    _playlistsChanged();
  }

  Future<void> deletePlaylist(MyPlaylist p) async {
    await api.deletePlaylist(dirId: p.dirId);
    _playlistsChanged();
  }

  Future<bool> isPlaylistFaved(String id) =>
      api.isPlaylistFaved(id: int.parse(id));

  /// 收藏 / 取消收藏别人的歌单，侧栏和“我的”里的收藏列表随之重新加载。
  Future<void> setPlaylistFaved(String id, bool faved) async {
    await api.setPlaylistFaved(id: int.parse(id), faved: faved);
    _playlistsChanged();
  }

  /// 歌单 id（tid）属于自己时返回对应歌单，用来决定能不能删歌；没登录或不是自己的返回 null。
  Future<MyPlaylist?> ownPlaylist(String id) async {
    if (!_auth.loggedIn) return null;
    try {
      return (await api.getMyPlaylists())
          .where((p) => p.tid.toString() == id)
          .firstOrNull;
    } catch (_) {
      return null;
    }
  }

  @override
  void dispose() {
    _auth.removeListener(_onAuthChanged);
    _songLiked.close();
    super.dispose();
  }
}

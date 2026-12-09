import 'package:flutter_test/flutter_test.dart';
import 'package:kanade/auth/auth_controller.dart';
import 'package:kanade/l10n/localizations_delegates.dart';
import 'package:kanade/l10n/app_localizations.dart';
import 'package:kanade/library/library_controller.dart';
import 'package:kanade/player/player_controller.dart';
import 'package:kanade/settings/glass_quality_controller.dart';
import 'package:kanade/settings/lyric_settings.dart';
import 'package:kanade/src/rust/api/types.dart';
import 'package:kanade/src/rust/frb_generated.dart';
import 'package:kanade/ui/glass.dart';
import 'package:kanade/ui/player_lyrics.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

class _MockApi extends Fake implements RustLibApi {
  final prefs = <String, String>{};
  final downloads = <String, DownloadItem>{};

  @override
  String? crateApiMusicGetPref({required String key}) => prefs[key];

  @override
  void crateApiMusicSetPref({required String key, required String value}) {
    prefs[key] = value;
  }

  @override
  List<DownloadItem> crateApiMusicGetDownloads() => downloads.values.toList();
}

class _FakePlayer extends ChangeNotifier implements PlayerController {
  @override
  final position = ValueNotifier(const Duration(seconds: 50));

  @override
  Lyric? lyric = Lyric(
    lines: [
      for (var i = 0; i < 60; i++)
        LyricLine(
          timeMs: i * 2000,
          text: '第 $i 句测试歌词 Line $i',
          trans: '翻译 $i',
          roma: '',
          words: const [],
        ),
    ],
    plain: '',
  );

  @override
  int lyricIndexAt(Duration pos) =>
      (pos.inMilliseconds ~/ 2000).clamp(0, lyric!.lines.length - 1);

  @override
  Future<void> seek(Duration d) async {
    position.value = d;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuth extends ChangeNotifier implements AuthController {
  @override
  UserInfo? get user => null;
  @override
  bool get loggedIn => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final mockApi = _MockApi();

  setUpAll(() {
    RustLib.initMock(api: mockApi);
  });

  setUp(() {
    mockApi.prefs.clear();
    mockApi.downloads.clear();
  });

  Song localSong(String hex, String name) => Song(
    id: 0,
    mid: 'local:$hex',
    name: name,
    singers: const [],
    albumMid: '',
    albumName: '',
    durationSecs: 200,
    mediaMid: 'local:$hex',
    coverUrl: '',
    vip: false,
    hasHq: false,
    hasFlac: true,
    mvVid: '',
  );

  test(
    'LibraryController supports importing and liking local songs without login or id=0 collisions',
    () async {
      final auth = _FakeAuth();
      final lib = LibraryController(auth);
      addTearDown(lib.dispose);

      final s1 = localSong('0001', 'Local Track 1');
      final s2 = localSong('0002', 'Local Track 2');
      final s3 = localSong('0003', 'Local Track 3');
      for (final s in [s1, s2, s3]) {
        mockApi.downloads[s.mid] = DownloadItem(
          song: s,
          quality: Quality.lossless,
          state: DownloadState.done,
          received: BigInt.from(1024),
          total: BigInt.from(1024),
          file: '${s.name}.flac',
        );
      }

      // 未登录时本地歌曲依然可加红心，而在线歌曲需要登录
      expect(lib.canLike, isFalse);
      expect(lib.canLikeSong(s1), isTrue);

      final emitted = <String>[];
      final sub = lib.songLiked.listen((s) => emitted.add(s.mid));
      addTearDown(sub.cancel);

      // 批量导入加入「我喜欢」，保持顺序且互不因 id == 0 冲突
      expect(lib.likeLocalSongs([s1, s2]), 2);
      expect(lib.isLiked(s1), isTrue);
      expect(lib.isLiked(s2), isTrue);
      expect(lib.isLiked(s3), isFalse);
      expect(lib.likedCount, 2);
      expect(lib.likedLocalSongs.map((s) => s.mid).toList(), [
        'local:0001',
        'local:0002',
      ]);

      // 单首切换红心
      expect(await lib.toggleLike(s3), isTrue);
      expect(lib.likedLocalSongs.first.mid, 'local:0003');
      expect(await lib.toggleLike(s1), isFalse);
      expect(lib.isLiked(s1), isFalse);
      expect(lib.isLiked(s2), isTrue);

      // 重建控制器后持久化不丢失，移除本地记录后同步清理
      final reloaded = LibraryController(auth);
      addTearDown(reloaded.dispose);
      expect(reloaded.likedLocalSongs.map((s) => s.mid).toList(), [
        'local:0003',
        'local:0002',
      ]);
      reloaded.removeLocalMid('local:0003');
      expect(reloaded.isLiked(s3), isFalse);
      expect(reloaded.likedCount, 1);
      expect(emitted, containsAll(['local:0001', 'local:0002', 'local:0003']));

      // 模拟 Android 双进程（界面进程写入 liked_local_mids，:playback 进程通过 reloadLikedLocal 同步）
      final playbackLib = LibraryController(auth);
      addTearDown(playbackLib.dispose);
      expect(playbackLib.isLiked(s1), isFalse);
      expect(reloaded.likeLocalSongs([s1]), 1);
      expect(playbackLib.reloadLikedLocal(), isTrue);
      expect(playbackLib.isLiked(s1), isTrue);
      expect(playbackLib.isLiked(s2), isTrue);
    },
  );

  testWidgets('GlassQualityController switches three tiers and persists pref', (
    tester,
  ) async {
    final controller = GlassQualityController();
    expect(controller.mode, GlassQuality.premium);

    late GlassQuality observed;
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: controller,
        child: MaterialApp(
          home: Builder(
            builder: (context) {
              observed = KanadeGlass.qualityOf(context);
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    // FLUTTER_TEST 环境下高画质上限为 standard；切到 minimal 则立即变为 minimal
    expect(observed, GlassQuality.standard);

    controller.setMode(GlassQuality.minimal);
    await tester.pump();
    expect(observed, GlassQuality.minimal);
    expect(mockApi.prefs['glass_quality'], 'minimal');

    controller.setMode(GlassQuality.standard);
    await tester.pump();
    expect(observed, GlassQuality.standard);
    expect(mockApi.prefs['glass_quality'], 'standard');
  });

  testWidgets(
    'LyricView positions directly on current playing line on very first frame without starting at top',
    (tester) async {
      final player = _FakePlayer();
      final lyricSettings = LyricSettings();

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthController>.value(value: _FakeAuth()),
            ChangeNotifierProvider<PlayerController>.value(value: player),
            ChangeNotifierProvider<LyricSettings>.value(value: lyricSettings),
          ],
          child: const MaterialApp(
            locale: Locale('zh'),
            localizationsDelegates: localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SizedBox(width: 400, height: 700, child: LyricView()),
            ),
          ),
        ),
      );
      // 不调用额外 pump()：第一帧挂载完成时滚动偏移就必须已经在第 25 句（50s），绝不在 0.0 顶部！
      final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
      expect(scrollable.position.pixels, greaterThan(500));
    },
  );
}

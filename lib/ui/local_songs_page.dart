import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../data/data_ext.dart';
import '../download/download_controller.dart';
import '../l10n/l10n_ext.dart';
import '../library/library_controller.dart';
import '../player/player_controller.dart';
import '../src/rust/api/music.dart' as api;
import 'glass.dart';
import 'sheet.dart';
import 'song_select_page.dart';
import 'song_tile.dart';
import 'toast.dart';

enum _ImportSource { files, folder, existing }

/// 弹出「导入本地歌曲」选择面板（选文件 / 扫文件夹 / 从已导入选择），支持勾选「同时加入『我喜欢』」。
Future<void> showImportLocalSheet(
  BuildContext context, {
  bool defaultLike = false,
}) async {
  final l = AppLocalizations.of(context);
  final downloads = context.read<DownloadController>();
  final library = context.read<LibraryController>();
  final unlikedExisting = [
    for (final s in downloads.localSongs)
      if (!library.isLiked(s)) s,
  ];
  var alsoLike = defaultLike || api.getPref(key: 'import_also_like') == '1';
  final picked = await showKanadeSheet<({_ImportSource src, bool like})>(
    context: context,
    builder: (sheet) => StatefulBuilder(
      builder: (context, setModalState) {
        final scheme = Theme.of(context).colorScheme;
        void setLike(bool v) {
          setModalState(() => alsoLike = v);
          if (!defaultLike) {
            api.setPref(key: 'import_also_like', value: v ? '1' : '0');
          }
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(title: l.importLocalSongs, subtitle: l.importLocalHint),
            SheetGroup(
              children: [
                if (defaultLike && unlikedExisting.isNotEmpty)
                  SheetRow(
                    leading: Icon(
                      Icons.playlist_add_check_rounded,
                      color: scheme.primary,
                    ),
                    title: l.pickImportedLocalSongs,
                    subtitle: l.pickImportedLocalSongsHint(
                      unlikedExisting.length,
                    ),
                    chevron: true,
                    onTap: () => Navigator.pop(
                      sheet,
                      (src: _ImportSource.existing, like: true),
                    ),
                  ),
                SheetRow(
                  leading: Icon(
                    alsoLike
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    color: alsoLike ? scheme.primary : null,
                  ),
                  title: l.importAlsoLike,
                  subtitle: l.importAlsoLikeHint,
                  trailing: Switch(
                    value: alsoLike,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onChanged: setLike,
                  ),
                  onTap: () => setLike(!alsoLike),
                ),
                SheetRow(
                  leading: const Icon(Icons.audio_file_outlined),
                  title: l.importLocalFiles,
                  subtitle: l.importLocalFilesHint,
                  onTap: () => Navigator.pop(
                    sheet,
                    (src: _ImportSource.files, like: alsoLike),
                  ),
                ),
                SheetRow(
                  leading: const Icon(Icons.create_new_folder_outlined),
                  title: l.importLocalFolder,
                  subtitle: l.importLocalFolderHint,
                  onTap: () => Navigator.pop(
                    sheet,
                    (src: _ImportSource.folder, like: alsoLike),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    ),
  );
  if (picked == null || !context.mounted) return;
  if (picked.src == _ImportSource.existing) {
    await Navigator.of(context).push(SongSelectPage.route(unlikedExisting));
    return;
  }
  try {
    final count = picked.src == _ImportSource.folder
        ? await downloads.importFolder()
        : await downloads.importFiles();
    if (count == null || !context.mounted) return;
    if (picked.like) {
      final batch = downloads.lastImportedSongs();
      final likedAdded = library.likeLocalSongs(batch);
      final total = count > 0 ? count : likedAdded;
      total > 0
          ? showToast(
              context,
              l.importLocalLikedDone(total),
              kind: ToastKind.liked,
            )
          : showToast(context, l.importLocalNone);
      return;
    }
    count > 0
        ? showToast(
            context,
            l.importLocalDone(count),
            kind: ToastKind.success,
          )
        : showToast(context, l.importLocalNone);
  } catch (e) {
    if (context.mounted) {
      showToast(
        context,
        l.actionFailed(errorText(l, e)),
        kind: ToastKind.error,
      );
    }
  }
}

/// 本地歌曲管理页：浏览、过滤、多选加入「我喜欢」、一键播放全部或继续导入音频。
class LocalSongsPage extends StatefulWidget {
  const LocalSongsPage({super.key});

  static Route<void> route() =>
      MaterialPageRoute(builder: (_) => const LocalSongsPage());

  @override
  State<LocalSongsPage> createState() => _LocalSongsPageState();
}

class _LocalSongsPageState extends State<LocalSongsPage> {
  final _filterController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _filterController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final top = MediaQuery.paddingOf(context).top;
    final allSongs = context.watch<DownloadController>().localSongs;
    final q = _query.trim().toLowerCase();
    final songs = q.isEmpty
        ? allSongs
        : [
            for (final s in allSongs)
              if (s.name.toLowerCase().contains(q) ||
                  singerNames(s).toLowerCase().contains(q) ||
                  s.albumName.toLowerCase().contains(q))
                s,
          ];

    return GlassBackScaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(76, top + 8, 12, 0),
            child: SizedBox(
              height: 44,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      l.localSongs,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (songs.isNotEmpty)
                    IconButton(
                      tooltip: l.multiSelect,
                      onPressed: () => Navigator.of(
                        context,
                      ).push(SongSelectPage.route(songs)),
                      icon: const Icon(Icons.checklist_rounded),
                    ),
                  const SizedBox(width: 4),
                  FilledButton.tonalIcon(
                    onPressed: () => showImportLocalSheet(context),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: Text(l.importAction),
                  ),
                ],
              ),
            ),
          ),
          if (allSongs.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: TextField(
                controller: _filterController,
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: l.filterSongsHint,
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () {
                            _filterController.clear();
                            setState(() => _query = '');
                          },
                        ),
                  filled: true,
                  fillColor: scheme.surfaceContainerHigh,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
          Expanded(
            child: allSongs.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.library_music_outlined,
                            size: 48,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            l.localSongsEmpty,
                            textAlign: TextAlign.center,
                            style: TextStyle(color: scheme.onSurfaceVariant),
                          ),
                          const SizedBox(height: 16),
                          FilledButton.icon(
                            onPressed: () => showImportLocalSheet(context),
                            icon: const Icon(Icons.folder_open_rounded),
                            label: Text(l.importLocalSongs),
                          ),
                        ],
                      ),
                    ),
                  )
                : songs.isEmpty
                ? Center(
                    child: Text(
                      l.searchNoResults,
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.only(bottom: 120),
                    itemCount: songs.length + 1,
                    itemBuilder: (context, i) {
                      if (i == 0) {
                        final library = context.watch<LibraryController>();
                        final unliked = [
                          for (final s in songs)
                            if (!library.isLiked(s)) s,
                        ];
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 12, 4),
                          child: Row(
                            children: [
                              IconButton(
                                tooltip: l.playAll(songs.length),
                                style: IconButton.styleFrom(
                                  fixedSize: const Size(44, 44),
                                  backgroundColor: scheme.primaryContainer,
                                  foregroundColor: scheme.onPrimaryContainer,
                                ),
                                onPressed: () => context
                                    .read<PlayerController>()
                                    .playList(songs, 0),
                                icon: const Icon(
                                  Icons.play_arrow_rounded,
                                  size: 26,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  '${l.playAllTitle} · ${l.songCount(songs.length)}',
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              TextButton.icon(
                                onPressed: unliked.isEmpty
                                    ? null
                                    : () {
                                        final added = library.likeLocalSongs(
                                          unliked,
                                        );
                                        if (added > 0) {
                                          showToast(
                                            context,
                                            l.addedLocalToLiked(added),
                                            kind: ToastKind.liked,
                                          );
                                        }
                                      },
                                icon: Icon(
                                  unliked.isEmpty
                                      ? Icons.favorite_rounded
                                      : Icons.favorite_border_rounded,
                                  size: 18,
                                  color: unliked.isEmpty
                                      ? scheme.primary
                                      : null,
                                ),
                                label: Text(
                                  unliked.isEmpty
                                      ? l.allInLiked
                                      : l.likeAllLocal,
                                ),
                              ),
                            ],
                          ),
                        );
                      }
                      return SongTile(
                        songs: songs,
                        index: i - 1,
                        showLike: true,
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

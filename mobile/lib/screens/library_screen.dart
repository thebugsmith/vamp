import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/app_settings.dart';
import '../models/library_song.dart';
import '../services/laptop_api_service.dart';
import '../state/providers.dart';
import '../theme/app_theme.dart';
import 'settings_sheet.dart';

/// Displays local ChordBook songs or favorited tracks with search and sorting.
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({
    super.key,
    required this.favoritesOnly,
    required this.onOpenSong,
    required this.onGoToUpload,
  });

  final bool favoritesOnly;
  final ValueChanged<LibrarySong> onOpenSong;
  final VoidCallback onGoToUpload;

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  late final TextEditingController _searchController;

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController(
      text: ref.read(librarySearchQueryProvider),
    );
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _sortLabel(SortOrder order) => switch (order) {
        SortOrder.recent => 'Recent',
        SortOrder.title => 'A-Z',
        SortOrder.key => 'Key',
        SortOrder.bpm => 'BPM',
      };

  Future<void> _pickFolder() async {
    try {
      final picked = await FilePicker.platform.getDirectoryPath();
      if (picked == null || picked.trim().isEmpty || !mounted) return;
      await ref.read(appSettingsProvider.notifier).setCustomFolderPath(picked);
      await ref.read(librarySongsProvider.notifier).refresh();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open folder picker: $e')),
      );
    }
  }

  Future<void> _handleServerPillTap() async {
    final baseUrl = ref.read(appSettingsProvider).laptopBaseUrl;
    if (baseUrl == null || baseUrl.trim().isEmpty) {
      await showSettingsSheet(context);
      return;
    }
    await ref.read(serverHealthProvider.notifier).refresh();
    if (!mounted) return;
    final health = ref.read(serverHealthProvider).valueOrNull;
    final message = (health != null && health.reachable)
        ? 'Server online · ${health.songsCount} songs'
        : 'Server offline';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _clearSearch() {
    _searchController.clear();
    ref.read(librarySearchQueryProvider.notifier).state = '';
  }

  Future<void> _confirmDelete(LibrarySong song) async {
    final colors = VampColors.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: colors.border, width: 1),
        ),
        title: Text(
          'Delete from device?',
          style: TextStyle(
            color: colors.ink,
            fontSize: 17,
            fontWeight: FontWeight.w700,
          ),
        ),
        content: Text(
          'Remove "${song.title}" and its local audio from ChordBook.',
          style: TextStyle(color: colors.muted, fontSize: 13.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text('Cancel', style: TextStyle(color: colors.muted)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFEF4444),
              foregroundColor: Colors.white,
              elevation: 0,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await ref.read(librarySongsProvider.notifier).deleteSong(song.slug);
    }
  }

  Future<void> _showSongActions(LibrarySong song) async {
    final colors = VampColors.of(context);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        side: BorderSide(color: colors.border, width: 1),
      ),
      builder: (sheetContext) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 10, 8, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colors.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          song.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.ink,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: colors.border),
                ListTile(
                  leading: Icon(Icons.play_arrow_rounded, color: colors.ink),
                  title: Text(
                    'Open song',
                    style: TextStyle(color: colors.ink, fontSize: 14),
                  ),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    widget.onOpenSong(song);
                  },
                ),
                ListTile(
                  leading: Icon(
                    song.isFavorite
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    color: song.isFavorite ? colors.accent : colors.ink,
                  ),
                  title: Text(
                    'Toggle favorite',
                    style: TextStyle(color: colors.ink, fontSize: 14),
                  ),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    ref
                        .read(librarySongsProvider.notifier)
                        .toggleFavorite(song.slug);
                  },
                ),
                ListTile(
                  leading: const Icon(
                    Icons.delete_outline_rounded,
                    color: Color(0xFFEF4444),
                  ),
                  title: const Text(
                    'Delete from device',
                    style: TextStyle(color: Color(0xFFEF4444), fontSize: 14),
                  ),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _confirmDelete(song);
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = VampColors.of(context);
    final isDark = ref.watch(appSettingsProvider.select((s) => s.isDarkMode));
    final laptopBaseUrl =
        ref.watch(appSettingsProvider.select((s) => s.laptopBaseUrl));
    final healthAsync = ref.watch(serverHealthProvider);
    final query = ref.watch(librarySearchQueryProvider);
    final sortOrder = ref.watch(librarySortOrderProvider);
    final allSongsAsync = ref.watch(librarySongsProvider);
    final filteredAsync = ref.watch(filteredLibrarySongsProvider);

    if (_searchController.text != query) {
      _searchController.value = TextEditingValue(
        text: query,
        selection: TextSelection.collapsed(offset: query.length),
      );
    }

    return Scaffold(
      backgroundColor: colors.canvas,
      body: SafeArea(
        child: Column(
          children: [
            _LibraryTopBar(
              title: widget.favoritesOnly ? 'Favorites' : 'Library',
              songCount: allSongsAsync.valueOrNull == null
                  ? null
                  : (widget.favoritesOnly
                      ? allSongsAsync.valueOrNull!
                          .where((s) => s.isFavorite)
                          .length
                      : allSongsAsync.valueOrNull!.length),
              isDark: isDark,
              laptopBaseUrl: laptopBaseUrl,
              healthAsync: healthAsync,
              onServerTap: _handleServerPillTap,
              onToggleTheme: () => ref
                  .read(appSettingsProvider.notifier)
                  .setDarkMode(!isDark),
              onOpenSettings: () => showSettingsSheet(context),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 40,
                      child: TextField(
                        controller: _searchController,
                        style: TextStyle(fontSize: 13.5, color: colors.ink),
                        onChanged: (value) {
                          ref
                              .read(librarySearchQueryProvider.notifier)
                              .state = value;
                        },
                        decoration: InputDecoration(
                          hintText: 'Search title, artist or key',
                          hintStyle: TextStyle(
                            fontSize: 13,
                            color: colors.muted,
                          ),
                          prefixIcon: Icon(
                            Icons.search_rounded,
                            size: 18,
                            color: colors.muted,
                          ),
                          suffixIcon: query.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: 'Clear search',
                                  onPressed: _clearSearch,
                                  icon: Icon(
                                    Icons.close_rounded,
                                    size: 17,
                                    color: colors.muted,
                                  ),
                                ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 0,
                          ),
                          fillColor: colors.surface,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(20),
                            borderSide:
                                BorderSide(color: colors.border, width: 1),
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(20),
                            borderSide:
                                BorderSide(color: colors.border, width: 1),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(20),
                            borderSide:
                                BorderSide(color: colors.accent, width: 1.2),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  PopupMenuButton<SortOrder>(
                    tooltip: 'Sort songs',
                    color: colors.surface,
                    elevation: 2,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                      side: BorderSide(color: colors.border, width: 1),
                    ),
                    initialValue: sortOrder,
                    onSelected: (next) {
                      ref.read(librarySortOrderProvider.notifier).state = next;
                    },
                    itemBuilder: (context) => SortOrder.values.map((order) {
                      final active = order == sortOrder;
                      return PopupMenuItem<SortOrder>(
                        value: order,
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                _sortLabel(order),
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: active
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: active ? colors.accent : colors.ink,
                                ),
                              ),
                            ),
                            if (active)
                              Icon(
                                Icons.check_rounded,
                                size: 16,
                                color: colors.accent,
                              ),
                          ],
                        ),
                      );
                    }).toList(),
                    child: Container(
                      height: 40,
                      padding: const EdgeInsets.symmetric(horizontal: 11),
                      decoration: BoxDecoration(
                        color: colors.surface,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: colors.border, width: 1),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.sort_rounded,
                            size: 16,
                            color: colors.muted,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            _sortLabel(sortOrder),
                            style: vampMonoStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: colors.ink,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: RefreshIndicator(
                color: colors.accent,
                backgroundColor: colors.surface,
                onRefresh: () =>
                    ref.read(librarySongsProvider.notifier).refresh(),
                child: filteredAsync.when(
                  loading: () => ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      const SizedBox(height: 120),
                      Center(
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: colors.accent,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Center(
                        child: Text(
                          'Scanning ChordBook...',
                          style: vampMonoStyle(
                            fontSize: 12,
                            color: colors.muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                  error: (error, _) => ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(24),
                    children: [
                      const SizedBox(height: 80),
                      Icon(
                        Icons.error_outline_rounded,
                        size: 36,
                        color: colors.muted,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Could not read ChordBook folder',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: colors.ink,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '$error',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12.5, color: colors.muted),
                      ),
                      const SizedBox(height: 16),
                      Center(
                        child: OutlinedButton.icon(
                          onPressed: () => ref
                              .read(librarySongsProvider.notifier)
                              .refresh(),
                          icon: const Icon(Icons.refresh_rounded, size: 16),
                          label: const Text('Retry'),
                        ),
                      ),
                    ],
                  ),
                  data: (filteredSongs) {
                    final allSongs = allSongsAsync.valueOrNull ?? const [];
                    final visibleSongs = widget.favoritesOnly
                        ? filteredSongs.where((s) => s.isFavorite).toList()
                        : filteredSongs;
                    final hasBaseItems = widget.favoritesOnly
                        ? allSongs.any((s) => s.isFavorite)
                        : allSongs.isNotEmpty;

                    if (!hasBaseItems) {
                      return _EmptyStateScroll(
                        child: widget.favoritesOnly
                            ? _EmptyMessage(
                                colors: colors,
                                icon: Icons.favorite_border_rounded,
                                title: 'No favorite songs yet',
                                subtitle:
                                    'Tap the heart on any track to pin it here.',
                              )
                            : _EmptyMessage(
                                colors: colors,
                                icon: Icons.library_music_outlined,
                                title: 'No songs in ChordBook yet',
                                subtitle:
                                    'Pick a folder with song bundles or send a track to your server.',
                                actions: [
                                  FilledButton.icon(
                                    onPressed: _pickFolder,
                                    icon: const Icon(
                                      Icons.folder_open_outlined,
                                      size: 16,
                                    ),
                                    label: const Text('Pick folder'),
                                    style: FilledButton.styleFrom(
                                      backgroundColor: colors.accent,
                                      foregroundColor: colors.onAccent,
                                      elevation: 0,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                    ),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: widget.onGoToUpload,
                                    icon: const Icon(
                                      Icons.cloud_upload_outlined,
                                      size: 16,
                                    ),
                                    label: const Text('Upload or sync'),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: colors.ink,
                                      side: BorderSide(
                                        color: colors.border,
                                        width: 1,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                      );
                    }

                    if (visibleSongs.isEmpty) {
                      return _EmptyStateScroll(
                        child: _EmptyMessage(
                          colors: colors,
                          icon: Icons.search_off_rounded,
                          title: "No songs match '${query.trim()}'",
                          subtitle:
                              'Try another title, artist or key signature.',
                          actions: [
                            OutlinedButton.icon(
                              onPressed: _clearSearch,
                              icon: const Icon(Icons.close_rounded, size: 16),
                              label: const Text('Clear search'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: colors.ink,
                                side: BorderSide(
                                  color: colors.border,
                                  width: 1,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    }

                    return ListView.separated(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                      itemCount: visibleSongs.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (context, index) {
                        final song = visibleSongs[index];
                        return _SongRow(
                          song: song,
                          colors: colors,
                          isDark: isDark,
                          onTap: () => widget.onOpenSong(song),
                          onLongPress: () => _showSongActions(song),
                          onToggleFavorite: () => ref
                              .read(librarySongsProvider.notifier)
                              .toggleFavorite(song.slug),
                        );
                      },
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LibraryTopBar extends StatelessWidget {
  const _LibraryTopBar({
    required this.title,
    required this.songCount,
    required this.isDark,
    required this.laptopBaseUrl,
    required this.healthAsync,
    required this.onServerTap,
    required this.onToggleTheme,
    required this.onOpenSettings,
  });

  final String title;
  final int? songCount;
  final bool isDark;
  final String? laptopBaseUrl;
  final AsyncValue<ServerHealth> healthAsync;
  final VoidCallback onServerTap;
  final VoidCallback onToggleTheme;
  final VoidCallback onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final colors = VampColors.of(context);
    final configured =
        laptopBaseUrl != null && laptopBaseUrl!.trim().isNotEmpty;
    final reachable = healthAsync.valueOrNull?.reachable == true;

    final Color dotColor;
    final String pillLabel;
    if (healthAsync.isLoading) {
      dotColor = const Color(0xFFF59E0B);
      pillLabel = 'Server';
    } else if (reachable) {
      dotColor = const Color(0xFF22C55E);
      pillLabel = 'Online';
    } else if (configured) {
      dotColor = const Color(0xFFF59E0B);
      pillLabel = 'Offline';
    } else {
      dotColor = const Color(0xFF64748B);
      pillLabel = 'Setup';
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
      child: Row(
        children: [
          Flexible(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Image.asset(
                  isDark
                      ? 'assets/brand/vamp-logo.png'
                      : 'assets/brand/vamp-logo-light.png',
                  key: const ValueKey('vamp_brand_logo'),
                  width: 28,
                  height: 28,
                  fit: BoxFit.contain,
                  semanticLabel: 'Vamp',
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      color: colors.ink,
                      letterSpacing: -0.6,
                    ),
                  ),
                ),
                if (songCount != null && songCount! > 0) ...[
                  const SizedBox(width: 8),
                  Text(
                    '$songCount',
                    style: vampMonoStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: colors.muted,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            onTap: onServerTap,
            borderRadius: BorderRadius.circular(18),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: colors.border, width: 1),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: dotColor,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    pillLabel,
                    style: vampMonoStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: colors.ink,
                    ),
                  ),
                ],
              ),
            ),
          ),
          IconButton(
            tooltip: isDark ? 'Switch to light theme' : 'Switch to dark theme',
            onPressed: onToggleTheme,
            icon: Icon(
              isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
              size: 20,
              color: colors.ink,
            ),
          ),
          IconButton(
            tooltip: 'Settings',
            onPressed: onOpenSettings,
            icon: Icon(
              Icons.tune_rounded,
              size: 20,
              color: colors.ink,
            ),
          ),
        ],
      ),
    );
  }
}

class _SongRow extends StatelessWidget {
  const _SongRow({
    required this.song,
    required this.colors,
    required this.isDark,
    required this.onTap,
    required this.onLongPress,
    required this.onToggleFavorite,
  });

  final LibrarySong song;
  final VampColors colors;
  final bool isDark;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onToggleFavorite;

  String _buildMetaLine() {
    final parts = <String>[];
    if (song.effectiveCapo > 0) {
      parts.add('Capo ${song.effectiveCapo}');
    }
    if (song.bpm != null && song.bpm! > 0) {
      parts.add('${song.bpm!.round()} BPM');
    }
    if (song.keyLabel.isNotEmpty && song.keyLabel != 'Unknown') {
      parts.add(song.keyLabel);
    }
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final metaLine = _buildMetaLine();

    return Material(
      color: colors.surface,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        onSecondaryTap: onLongPress,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: colors.border, width: 1),
          ),
          child: Row(
            children: [
              _AlbumArtTile(song: song, colors: colors, isDark: isDark),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      song.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: colors.ink,
                        letterSpacing: -0.2,
                      ),
                    ),
                    if (song.artist != null && song.artist!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        song.artist!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: colors.muted,
                        ),
                      ),
                    ],
                    if (metaLine.isNotEmpty || !song.hasAudio) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (metaLine.isNotEmpty)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: colors.elevated,
                                borderRadius: BorderRadius.circular(5),
                                border: Border.all(
                                  color: colors.border,
                                  width: 1,
                                ),
                              ),
                              child: Text(
                                metaLine,
                                style: vampMonoStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w600,
                                  color: colors.muted,
                                ),
                              ),
                            ),
                          if (!song.hasAudio)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.transparent,
                                borderRadius: BorderRadius.circular(5),
                                border: Border.all(
                                  color: colors.border,
                                  width: 1,
                                ),
                              ),
                              child: Text(
                                'No audio',
                                style: vampMonoStyle(
                                  fontSize: 10.5,
                                  color: colors.inactiveLyrics,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: song.isFavorite
                    ? 'Remove from favorites'
                    : 'Add to favorites',
                onPressed: onToggleFavorite,
                icon: Icon(
                  song.isFavorite
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  size: 21,
                  color: song.isFavorite ? colors.accent : colors.muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AlbumArtTile extends StatelessWidget {
  const _AlbumArtTile({
    required this.song,
    required this.colors,
    required this.isDark,
  });

  final LibrarySong song;
  final VampColors colors;
  final bool isDark;

  String _initials(String title) {
    final cleaned = title.trim();
    if (cleaned.isEmpty) return 'CH';
    final words =
        cleaned.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.length >= 2) {
      return '${words[0][0]}${words[1][0]}'.toUpperCase();
    }
    final first = words.first;
    if (first.length >= 2) return first.substring(0, 2).toUpperCase();
    return first.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final monogram = Container(
      width: 52,
      height: 52,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF27241E) : const Color(0xFFD6C7B2),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: colors.accent.withValues(alpha: isDark ? 0.35 : 0.32),
          width: 1,
        ),
      ),
      child: Text(
        _initials(song.title),
        style: vampMonoStyle(
          fontSize: 16,
          fontWeight: FontWeight.w800,
          color: isDark ? colors.accent : const Color(0xFF2B241D),
          letterSpacing: 0.5,
        ),
      ),
    );

    if (!song.hasCover) return monogram;

    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Image.file(
        File(song.coverPath!),
        width: 52,
        height: 52,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => monogram,
      ),
    );
  }
}

class _EmptyStateScroll extends StatelessWidget {
  const _EmptyStateScroll({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight * 0.78),
            child: Center(child: child),
          ),
        ],
      ),
    );
  }
}

class _EmptyMessage extends StatelessWidget {
  const _EmptyMessage({
    required this.colors,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.actions = const [],
  });

  final VampColors colors;
  final IconData icon;
  final String title;
  final String subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 56,
            height: 56,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: colors.border, width: 1),
            ),
            child: Icon(icon, size: 26, color: colors.muted),
          ),
          const SizedBox(height: 16),
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: colors.ink,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              color: colors.muted,
              height: 1.4,
            ),
          ),
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 18),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              alignment: WrapAlignment.center,
              children: actions,
            ),
          ],
        ],
      ),
    );
  }
}

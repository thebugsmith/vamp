import 'package:flutter/material.dart';

import '../models/library_song.dart';
import '../theme/app_theme.dart';
import 'library_screen.dart';
import 'player_screen.dart';
import 'upload_screen.dart';

/// Root 3-tab navigation shell with a minimal hardware-styled bottom dock.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;

  void _setIndex(int index) {
    if (_index == index) return;
    setState(() => _index = index);
  }

  void _openSong(LibrarySong song) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerScreen(song: song),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = ChordiColors.of(context);

    return Scaffold(
      backgroundColor: colors.canvas,
      body: IndexedStack(
        index: _index,
        children: [
          LibraryScreen(
            favoritesOnly: false,
            onOpenSong: _openSong,
            onGoToUpload: () => _setIndex(1),
          ),
          UploadScreen(onOpenSong: _openSong),
          LibraryScreen(
            favoritesOnly: true,
            onOpenSong: _openSong,
            onGoToUpload: () => _setIndex(1),
          ),
        ],
      ),
      bottomNavigationBar: _BottomDock(
        currentIndex: _index,
        colors: colors,
        onSelect: _setIndex,
      ),
    );
  }
}

class _BottomDock extends StatelessWidget {
  const _BottomDock({
    required this.currentIndex,
    required this.colors,
    required this.onSelect,
  });

  final int currentIndex;
  final ChordiColors colors;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(
          top: BorderSide(color: colors.border, width: 1),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 62,
          child: Row(
            children: [
              Expanded(
                child: _DockItem(
                  label: 'Home',
                  icon: Icons.library_music_outlined,
                  activeIcon: Icons.library_music_rounded,
                  selected: currentIndex == 0,
                  colors: colors,
                  onTap: () => onSelect(0),
                ),
              ),
              Expanded(
                child: _UploadDockItem(
                  selected: currentIndex == 1,
                  colors: colors,
                  onTap: () => onSelect(1),
                ),
              ),
              Expanded(
                child: _DockItem(
                  label: 'Favorites',
                  icon: Icons.favorite_border_rounded,
                  activeIcon: Icons.favorite_rounded,
                  selected: currentIndex == 2,
                  colors: colors,
                  onTap: () => onSelect(2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DockItem extends StatelessWidget {
  const _DockItem({
    required this.label,
    required this.icon,
    required this.activeIcon,
    required this.selected,
    required this.colors,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final IconData activeIcon;
  final bool selected;
  final ChordiColors colors;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? colors.accent : colors.muted;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              selected ? activeIcon : icon,
              size: 22,
              color: fg,
            ),
            const SizedBox(height: 3),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: fg,
                letterSpacing: 0.1,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _UploadDockItem extends StatelessWidget {
  const _UploadDockItem({
    required this.selected,
    required this.colors,
    required this.onTap,
  });

  final bool selected;
  final ChordiColors colors;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final badgeBg = selected ? colors.accent : colors.accentSoft;
    final badgeBorder = selected
        ? colors.accent
        : colors.accent.withValues(alpha: 0.45);
    final iconColor = selected ? colors.onAccent : colors.accent;
    final labelColor = selected ? colors.accent : colors.muted;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              width: 34,
              height: 24,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: badgeBg,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: badgeBorder, width: 1),
              ),
              child: Icon(
                Icons.add_rounded,
                size: 18,
                color: iconColor,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              'Upload',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                color: labelColor,
                letterSpacing: 0.1,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

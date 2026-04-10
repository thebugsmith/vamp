import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/app_settings.dart';
import '../services/laptop_api_service.dart';
import '../state/providers.dart';
import '../theme/app_theme.dart';

/// Opens Chordi's settings modal bottom sheet.
Future<void> showSettingsSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (context) => const SettingsSheet(),
  );
}

class SettingsSheet extends ConsumerStatefulWidget {
  const SettingsSheet({super.key});

  @override
  ConsumerState<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends ConsumerState<SettingsSheet> {
  late final TextEditingController _urlController;
  String? _resolvedFolderPath;
  String? _lastCustomPath;
  bool _resolvingFolder = false;
  bool _rescanning = false;
  bool _scanningLan = false;
  bool _lanScanCompleted = false;
  List<DiscoveredServer> _discoveredServers = const [];
  String? _folderMessage;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(appSettingsProvider);
    _urlController = TextEditingController(text: settings.laptopBaseUrl ?? '');
    _lastCustomPath = settings.customFolderPath;
    _resolveFolder(settings.customFolderPath);
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _resolveFolder(String? customPath) async {
    setState(() {
      _resolvingFolder = true;
      _folderMessage = null;
    });
    try {
      final service = ref.read(localLibraryServiceProvider);
      final dir = await service.resolveRootDirectory(customPath: customPath);
      if (!mounted) return;
      setState(() {
        _resolvedFolderPath = dir.path;
        _resolvingFolder = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _resolvedFolderPath = 'Unavailable';
        _resolvingFolder = false;
        _folderMessage = 'Could not access folder: $e';
      });
    }
  }

  Future<void> _chooseFolder() async {
    try {
      final picked = await FilePicker.platform.getDirectoryPath();
      if (picked == null || picked.trim().isEmpty || !mounted) return;
      await ref.read(appSettingsProvider.notifier).setCustomFolderPath(picked);
      await ref.read(librarySongsProvider.notifier).refresh();
      await _resolveFolder(picked);
      if (!mounted) return;
      setState(() {
        _folderMessage = 'Folder updated and rescanned.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _folderMessage = 'Folder picker failed: $e';
      });
    }
  }

  Future<void> _resetDefaultFolder() async {
    await ref.read(appSettingsProvider.notifier).setCustomFolderPath(null);
    await ref.read(librarySongsProvider.notifier).refresh();
    await _resolveFolder(null);
    if (!mounted) return;
    setState(() {
      _folderMessage = 'Reverted to default ChordBook folder.';
    });
  }

  Future<void> _rescanLibrary() async {
    setState(() {
      _rescanning = true;
      _folderMessage = null;
    });
    try {
      await ref.read(librarySongsProvider.notifier).refresh();
      if (!mounted) return;
      final count = ref.read(librarySongsProvider).valueOrNull?.length;
      setState(() {
        _rescanning = false;
        _folderMessage = count == null
            ? 'Rescan finished.'
            : count == 1
                ? 'Found 1 song.'
                : 'Found $count songs.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _rescanning = false;
        _folderMessage = 'Rescan failed: $e';
      });
    }
  }

  Future<void> _saveServerUrl({bool testAfter = false}) async {
    final normalized = LaptopApiService.normalizeBaseUrl(_urlController.text);
    _urlController.text = normalized;
    await ref
        .read(appSettingsProvider.notifier)
        .setLaptopBaseUrl(normalized.isEmpty ? null : normalized);
    if (!mounted) return;
    if (testAfter || normalized.isNotEmpty) {
      await ref.read(serverHealthProvider.notifier).refresh();
    }
  }

  Future<void> _scanLan() async {
    setState(() {
      _scanningLan = true;
      _lanScanCompleted = false;
      _discoveredServers = const [];
    });
    final api = ref.read(laptopApiServiceProvider);
    final results = await api.discoverServers();
    if (!mounted) return;
    setState(() {
      _scanningLan = false;
      _lanScanCompleted = true;
      _discoveredServers = results;
    });
  }

  Future<void> _applyDiscoveredServer(DiscoveredServer server) async {
    _urlController.text = server.baseUrl;
    await ref
        .read(appSettingsProvider.notifier)
        .setLaptopBaseUrl(server.baseUrl);
    await ref.read(serverHealthProvider.notifier).refresh();
  }

  @override
  Widget build(BuildContext context) {
    final colors = ChordiColors.of(context);
    final settings = ref.watch(appSettingsProvider);
    final healthAsync = ref.watch(serverHealthProvider);
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    if (settings.customFolderPath != _lastCustomPath) {
      _lastCustomPath = settings.customFolderPath;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _resolveFolder(settings.customFolderPath);
      });
    }

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: DraggableScrollableSheet(
        initialChildSize: 0.82,
        minChildSize: 0.45,
        maxChildSize: 0.94,
        expand: false,
        builder: (context, scrollController) {
          return Container(
            decoration: BoxDecoration(
              color: colors.canvas,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(18)),
              border: Border(
                top: BorderSide(color: colors.border, width: 1),
                left: BorderSide(color: colors.border, width: 1),
                right: BorderSide(color: colors.border, width: 1),
              ),
            ),
            child: Column(
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colors.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 12, 8),
                  child: Row(
                    children: [
                      Text(
                        'Settings',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: colors.ink,
                          letterSpacing: -0.3,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        tooltip: 'Close settings',
                        onPressed: () => Navigator.of(context).pop(),
                        icon: Icon(Icons.close_rounded, color: colors.muted),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: colors.border),
                Expanded(
                  child: ListView(
                    controller: scrollController,
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
                    children: [
                      _SectionLabel('APPEARANCE', colors: colors),
                      const SizedBox(height: 8),
                      _SettingsCard(
                        colors: colors,
                        child: SwitchListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 2,
                          ),
                          title: Text(
                            settings.isDarkMode ? 'Studio Dark' : 'Swiss Light',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: colors.ink,
                            ),
                          ),
                          subtitle: Text(
                            settings.isDarkMode
                                ? 'Low-glare charcoal surface with amber accent'
                                : 'High-contrast daylight paper with vermilion accent',
                            style: TextStyle(fontSize: 12, color: colors.muted),
                          ),
                          value: settings.isDarkMode,
                          activeThumbColor: colors.onAccent,
                          activeTrackColor: colors.accent,
                          onChanged: (value) {
                            ref
                                .read(appSettingsProvider.notifier)
                                .setDarkMode(value);
                          },
                        ),
                      ),
                      const SizedBox(height: 20),
                      _SectionLabel('LOCAL CHORDBOOK FOLDER', colors: colors),
                      const SizedBox(height: 8),
                      _SettingsCard(
                        colors: colors,
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.folder_outlined,
                                  size: 16,
                                  color: colors.accent,
                                ),
                                const SizedBox(width: 8),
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
                                    settings.customFolderPath == null
                                        ? 'DEFAULT'
                                        : 'CUSTOM',
                                    style: chordiMonoStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      color: colors.muted,
                                      letterSpacing: 0.4,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: colors.canvas,
                                borderRadius: BorderRadius.circular(8),
                                border:
                                    Border.all(color: colors.border, width: 1),
                              ),
                              child: Text(
                                _resolvingFolder
                                    ? 'Resolving folder path...'
                                    : (_resolvedFolderPath ?? 'Default folder'),
                                style: chordiMonoStyle(
                                  fontSize: 11.5,
                                  color: colors.ink,
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                _ActionButton(
                                  colors: colors,
                                  icon: Icons.folder_open_outlined,
                                  label: 'Choose folder',
                                  onPressed: _chooseFolder,
                                  primary: true,
                                ),
                                if (settings.customFolderPath != null &&
                                    settings.customFolderPath!.isNotEmpty)
                                  _ActionButton(
                                    colors: colors,
                                    icon: Icons.restore_rounded,
                                    label: 'Reset default',
                                    onPressed: _resetDefaultFolder,
                                  ),
                                _ActionButton(
                                  colors: colors,
                                  icon: Icons.refresh_rounded,
                                  label: _rescanning ? 'Scanning...' : 'Rescan',
                                  onPressed:
                                      _rescanning ? null : _rescanLibrary,
                                ),
                              ],
                            ),
                            if (_folderMessage != null) ...[
                              const SizedBox(height: 8),
                              Text(
                                _folderMessage!,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colors.muted,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),
                      _SectionLabel('LAPTOP ANALYSIS SERVER', colors: colors),
                      const SizedBox(height: 8),
                      _SettingsCard(
                        colors: colors,
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            TextField(
                              controller: _urlController,
                              keyboardType: TextInputType.url,
                              autocorrect: false,
                              style: chordiMonoStyle(
                                fontSize: 13,
                                color: colors.ink,
                              ),
                              decoration: InputDecoration(
                                labelText: 'Server URL',
                                hintText: 'http://192.168.1.10:8765',
                                labelStyle: TextStyle(
                                  fontSize: 13,
                                  color: colors.muted,
                                ),
                                fillColor: colors.canvas,
                              ),
                              onSubmitted: (_) => _saveServerUrl(testAfter: true),
                            ),
                            const SizedBox(height: 10),
                            _ServerStatusRow(
                              colors: colors,
                              configuredUrl: settings.laptopBaseUrl,
                              healthAsync: healthAsync,
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                _ActionButton(
                                  colors: colors,
                                  icon: Icons.save_outlined,
                                  label: 'Save',
                                  onPressed: () =>
                                      _saveServerUrl(testAfter: false),
                                  primary: true,
                                ),
                                _ActionButton(
                                  colors: colors,
                                  icon: Icons.wifi_tethering_rounded,
                                  label: 'Test',
                                  onPressed: () =>
                                      _saveServerUrl(testAfter: true),
                                ),
                                _ActionButton(
                                  colors: colors,
                                  icon: Icons.radar_rounded,
                                  label: _scanningLan
                                      ? 'Scanning...'
                                      : 'Scan LAN',
                                  onPressed: _scanningLan ? null : _scanLan,
                                ),
                              ],
                            ),
                            if (_discoveredServers.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              Text(
                                'Discovered servers',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: colors.muted,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: _discoveredServers.map((server) {
                                  final selected = settings.laptopBaseUrl ==
                                      server.baseUrl;
                                  return ActionChip(
                                    avatar: Icon(
                                      Icons.computer_rounded,
                                      size: 15,
                                      color: selected
                                          ? colors.accent
                                          : colors.muted,
                                    ),
                                    label: Text(
                                      '${server.name} · ${server.host}:${server.port}',
                                      style: chordiMonoStyle(
                                        fontSize: 11.5,
                                        color: selected
                                            ? colors.accent
                                            : colors.ink,
                                      ),
                                    ),
                                    backgroundColor: selected
                                        ? colors.accentSoft
                                        : colors.canvas,
                                    side: BorderSide(
                                      color: selected
                                          ? colors.accent
                                          : colors.border,
                                      width: 1,
                                    ),
                                    onPressed: () =>
                                        _applyDiscoveredServer(server),
                                  );
                                }).toList(),
                              ),
                            ] else if (_lanScanCompleted && !_scanningLan) ...[
                              const SizedBox(height: 10),
                              Text(
                                'No servers found on local network. Enter the URL manually.',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colors.muted,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),
                      _SectionLabel('PRACTICE DEFAULTS', colors: colors),
                      const SizedBox(height: 8),
                      _SettingsCard(
                        colors: colors,
                        child: Column(
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          'Instrument',
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w600,
                                            color: colors.ink,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          'Chord diagrams and voicings',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: colors.muted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  _InstrumentToggle(
                                    colors: colors,
                                    selected: settings.instrument,
                                    onChanged: (inst) {
                                      ref
                                          .read(appSettingsProvider.notifier)
                                          .setInstrument(inst);
                                    },
                                  ),
                                ],
                              ),
                            ),
                            Divider(height: 1, color: colors.border),
                            SwitchListTile(
                              contentPadding:
                                  const EdgeInsets.symmetric(horizontal: 14),
                              title: Text(
                                'Left-Handed Mode',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: colors.ink,
                                ),
                              ),
                              subtitle: Text(
                                'Mirror chord fretboards horizontally',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colors.muted,
                                ),
                              ),
                              value: settings.leftHanded,
                              activeThumbColor: colors.onAccent,
                              activeTrackColor: colors.accent,
                              onChanged: (v) => ref
                                  .read(appSettingsProvider.notifier)
                                  .setLeftHanded(v),
                            ),
                            Divider(height: 1, color: colors.border),
                            SwitchListTile(
                              contentPadding:
                                  const EdgeInsets.symmetric(horizontal: 14),
                              title: Text(
                                'Simplified Chords',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: colors.ink,
                                ),
                              ),
                              subtitle: Text(
                                'Reduce extensions to core triads',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colors.muted,
                                ),
                              ),
                              value: settings.simplifiedChords,
                              activeThumbColor: colors.onAccent,
                              activeTrackColor: colors.accent,
                              onChanged: (v) => ref
                                  .read(appSettingsProvider.notifier)
                                  .setSimplifiedChords(v),
                            ),
                            Divider(height: 1, color: colors.border),
                            SwitchListTile(
                              contentPadding:
                                  const EdgeInsets.symmetric(horizontal: 14),
                              title: Text(
                                '1-Bar Pre-Roll on Seek',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: colors.ink,
                                ),
                              ),
                              subtitle: Text(
                                'Count in one bar after jumping to a section',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colors.muted,
                                ),
                              ),
                              value: settings.preRollEnabled,
                              activeThumbColor: colors.onAccent,
                              activeTrackColor: colors.accent,
                              onChanged: (v) => ref
                                  .read(appSettingsProvider.notifier)
                                  .setPreRollEnabled(v),
                            ),
                            Divider(height: 1, color: colors.border),
                            SwitchListTile(
                              contentPadding:
                                  const EdgeInsets.symmetric(horizontal: 14),
                              title: Text(
                                'Show Native Script',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: colors.ink,
                                ),
                              ),
                              subtitle: Text(
                                'For Romanized Hindi songs',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colors.muted,
                                ),
                              ),
                              value: settings.showNativeScript,
                              activeThumbColor: colors.onAccent,
                              activeTrackColor: colors.accent,
                              onChanged: (v) => ref
                                  .read(appSettingsProvider.notifier)
                                  .setShowNativeScript(v),
                            ),
                            Divider(height: 1, color: colors.border),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Default Bluetooth Latency Offset',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: colors.ink,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Compensates for wireless headphone delay',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: colors.muted,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Row(
                                    children: [
                                      _StepButton(
                                        colors: colors,
                                        label: '-50ms',
                                        onPressed:
                                            settings.defaultLatencyMs <= -500
                                                ? null
                                                : () => ref
                                                    .read(appSettingsProvider
                                                        .notifier)
                                                    .setDefaultLatencyMs(
                                                      settings.defaultLatencyMs -
                                                          50,
                                                    ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Container(
                                          height: 36,
                                          alignment: Alignment.center,
                                          decoration: BoxDecoration(
                                            color: colors.canvas,
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            border: Border.all(
                                              color: colors.border,
                                              width: 1,
                                            ),
                                          ),
                                          child: Text(
                                            _formatLatency(
                                              settings.defaultLatencyMs,
                                            ),
                                            style: chordiMonoStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w700,
                                              color:
                                                  settings.defaultLatencyMs == 0
                                                      ? colors.muted
                                                      : colors.accent,
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      _StepButton(
                                        colors: colors,
                                        label: '+50ms',
                                        onPressed:
                                            settings.defaultLatencyMs >= 500
                                                ? null
                                                : () => ref
                                                    .read(appSettingsProvider
                                                        .notifier)
                                                    .setDefaultLatencyMs(
                                                      settings.defaultLatencyMs +
                                                          50,
                                                    ),
                                      ),
                                      const SizedBox(width: 8),
                                      TextButton(
                                        style: TextButton.styleFrom(
                                          foregroundColor: colors.muted,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                          ),
                                          minimumSize: const Size(0, 36),
                                        ),
                                        onPressed:
                                            settings.defaultLatencyMs == 0
                                                ? null
                                                : () => ref
                                                    .read(appSettingsProvider
                                                        .notifier)
                                                    .setDefaultLatencyMs(0),
                                        child: Text(
                                          '0ms',
                                          style: chordiMonoStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  String _formatLatency(int ms) {
    if (ms > 0) return '+${ms}ms';
    return '${ms}ms';
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text, {required this.colors});

  final String text;
  final ChordiColors colors;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 2),
      child: Text(
        text,
        style: chordiMonoStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: colors.muted,
          letterSpacing: 0.8,
        ),
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({
    required this.colors,
    required this.child,
    this.padding,
  });

  final ChordiColors colors;
  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.border, width: 1),
      ),
      child: child,
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.colors,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.primary = false,
  });

  final ChordiColors colors;
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    if (primary) {
      return FilledButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 16),
        label: Text(
          label,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        style: FilledButton.styleFrom(
          backgroundColor: colors.accent,
          foregroundColor: colors.onAccent,
          disabledBackgroundColor: colors.elevated,
          disabledForegroundColor: colors.muted,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          minimumSize: const Size(0, 36),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      );
    }

    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 16),
      label: Text(
        label,
        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
      ),
      style: OutlinedButton.styleFrom(
        foregroundColor: colors.ink,
        backgroundColor: colors.canvas,
        disabledForegroundColor: colors.muted,
        elevation: 0,
        side: BorderSide(color: colors.border, width: 1),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        minimumSize: const Size(0, 36),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({
    required this.colors,
    required this.label,
    required this.onPressed,
  });

  final ChordiColors colors;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton(
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        foregroundColor: colors.ink,
        backgroundColor: colors.canvas,
        disabledForegroundColor: colors.muted,
        elevation: 0,
        side: BorderSide(color: colors.border, width: 1),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        minimumSize: const Size(0, 36),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      child: Text(
        label,
        style: chordiMonoStyle(fontSize: 12, fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _InstrumentToggle extends StatelessWidget {
  const _InstrumentToggle({
    required this.colors,
    required this.selected,
    required this.onChanged,
  });

  final ChordiColors colors;
  final InstrumentType selected;
  final ValueChanged<InstrumentType> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: colors.canvas,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.border, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: InstrumentType.values.map((inst) {
          final isSelected = inst == selected;
          return GestureDetector(
            onTap: () => onChanged(inst),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
              decoration: BoxDecoration(
                color: isSelected ? colors.accent : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                inst.label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: isSelected ? colors.onAccent : colors.muted,
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}

class _ServerStatusRow extends StatelessWidget {
  const _ServerStatusRow({
    required this.colors,
    required this.configuredUrl,
    required this.healthAsync,
  });

  final ChordiColors colors;
  final String? configuredUrl;
  final AsyncValue<ServerHealth> healthAsync;

  @override
  Widget build(BuildContext context) {
    final hasUrl = configuredUrl != null && configuredUrl!.trim().isNotEmpty;

    Color dotColor = const Color(0xFF64748B);
    String text = 'No server URL configured';

    if (healthAsync.isLoading) {
      dotColor = const Color(0xFFF59E0B);
      text = 'Checking server...';
    } else if (healthAsync.hasValue) {
      final health = healthAsync.value!;
      if (health.reachable) {
        dotColor = const Color(0xFF22C55E);
        text =
            'Reachable · ${health.songsCount} songs · ${health.queueSize} queued';
      } else if (hasUrl) {
        dotColor = const Color(0xFFF59E0B);
        text = health.error != null && health.error!.isNotEmpty
            ? 'Offline'
            : 'Offline';
      }
    } else if (healthAsync.hasError && hasUrl) {
      dotColor = const Color(0xFFF59E0B);
      text = 'Offline';
    }

    return Row(
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
            color: dotColor,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: chordiMonoStyle(fontSize: 11.5, color: colors.muted),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

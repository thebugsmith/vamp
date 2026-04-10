import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/app_settings.dart';
import '../models/library_song.dart';
import '../models/song_overrides.dart';
import '../services/laptop_api_service.dart';
import '../services/local_library_service.dart';

const String appSettingsPrefsKey = 'chordi_app_settings_v1';

final sharedPreferencesProvider = Provider<SharedPreferences>(
  (ref) => throw UnimplementedError(
    'Override sharedPreferencesProvider in ProviderScope',
  ),
);

final appSettingsProvider =
    NotifierProvider<AppSettingsNotifier, AppSettings>(AppSettingsNotifier.new);

class AppSettingsNotifier extends Notifier<AppSettings> {
  @override
  AppSettings build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final raw = prefs.getString(appSettingsPrefsKey);
    if (raw == null || raw.isEmpty) {
      return AppSettings.defaults;
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return AppSettings.fromJson(decoded);
      }
      if (decoded is Map) {
        return AppSettings.fromJson(
          decoded.map((k, v) => MapEntry(k.toString(), v)),
        );
      }
    } catch (_) {
      // Fall back to defaults on corrupt settings JSON.
    }
    return AppSettings.defaults;
  }

  Future<void> _save(AppSettings next) async {
    state = next;
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setString(appSettingsPrefsKey, jsonEncode(next.toJson()));
  }

  Future<void> setDarkMode(bool value) =>
      _save(state.copyWith(isDarkMode: value));

  Future<void> setCustomFolderPath(String? path) {
    final trimmed = path?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return _save(state.copyWith(clearCustomFolderPath: true));
    }
    return _save(state.copyWith(customFolderPath: trimmed));
  }

  Future<void> setLaptopBaseUrl(String? url) {
    final trimmed = url?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return _save(state.copyWith(clearLaptopBaseUrl: true));
    }
    return _save(
      state.copyWith(laptopBaseUrl: LaptopApiService.normalizeBaseUrl(trimmed)),
    );
  }

  Future<void> setInstrument(InstrumentType instrument) =>
      _save(state.copyWith(instrument: instrument));

  Future<void> setLeftHanded(bool value) =>
      _save(state.copyWith(leftHanded: value));

  Future<void> setSimplifiedChords(bool value) =>
      _save(state.copyWith(simplifiedChords: value));

  Future<void> setPreRollEnabled(bool value) =>
      _save(state.copyWith(preRollEnabled: value));

  Future<void> setDefaultLatencyMs(int ms) =>
      _save(state.copyWith(defaultLatencyMs: ms.clamp(-500, 500)));

  Future<void> setShowNativeScript(bool value) =>
      _save(state.copyWith(showNativeScript: value));
}

final localLibraryServiceProvider = Provider<LocalLibraryService>(
  (ref) => const LocalLibraryService(),
);

final laptopApiServiceProvider = Provider<LaptopApiService>(
  (ref) => LaptopApiService(),
);

final librarySongsProvider =
    AsyncNotifierProvider<LibraryNotifier, List<LibrarySong>>(
  LibraryNotifier.new,
);

class LibraryNotifier extends AsyncNotifier<List<LibrarySong>> {
  @override
  Future<List<LibrarySong>> build() async {
    final customPath = ref.watch(
      appSettingsProvider.select((s) => s.customFolderPath),
    );
    final service = ref.watch(localLibraryServiceProvider);
    return service.scanSongs(customPath: customPath);
  }

  Future<void> refresh() async {
    final customPath = ref.read(appSettingsProvider).customFolderPath;
    final service = ref.read(localLibraryServiceProvider);
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(
      () => service.scanSongs(customPath: customPath),
    );
  }

  Future<void> toggleFavorite(String slug) async {
    final current = state.valueOrNull;
    if (current == null) return;
    final target = _findBySlug(current, slug);
    if (target == null) return;
    final nextOverrides = target.overrides.copyWith(
      favorite: !target.overrides.favorite,
    );
    await updateOverrides(slug, nextOverrides);
  }

  Future<void> updateOverrides(String slug, SongOverrides overrides) async {
    final current = state.valueOrNull;
    if (current == null) return;
    final target = _findBySlug(current, slug);
    if (target == null) return;

    final service = ref.read(localLibraryServiceProvider);
    await service.saveOverrides(target.directoryPath, overrides);

    final updated = [
      for (final song in current)
        if (song.slug == slug) song.copyWith(overrides: overrides) else song,
    ];
    state = AsyncValue.data(updated);
  }

  Future<void> deleteSong(String slug) async {
    final current = state.valueOrNull;
    if (current == null) return;
    final target = _findBySlug(current, slug);
    if (target == null) return;

    final service = ref.read(localLibraryServiceProvider);
    await service.deleteSong(target.directoryPath);

    final remaining = current.where((s) => s.slug != slug).toList();
    state = AsyncValue.data(remaining);
  }

  LibrarySong? _findBySlug(List<LibrarySong> songs, String slug) {
    for (final song in songs) {
      if (song.slug == slug) return song;
    }
    return null;
  }
}

final librarySearchQueryProvider = StateProvider<String>((ref) => '');

final librarySortOrderProvider = StateProvider<SortOrder>(
  (ref) => SortOrder.recent,
);

final filteredLibrarySongsProvider = Provider<AsyncValue<List<LibrarySong>>>(
  (ref) {
    final songsAsync = ref.watch(librarySongsProvider);
    final query = ref.watch(librarySearchQueryProvider).trim().toLowerCase();
    final sortOrder = ref.watch(librarySortOrderProvider);

    return songsAsync.whenData((songs) {
      final filtered = query.isEmpty
          ? List<LibrarySong>.from(songs)
          : songs.where((song) {
              final titleMatch = song.title.toLowerCase().contains(query);
              final artistMatch =
                  (song.artist ?? '').toLowerCase().contains(query);
              final keyMatch = song.keyLabel.toLowerCase().contains(query);
              return titleMatch || artistMatch || keyMatch;
            }).toList();

      filtered.sort((a, b) {
        return switch (sortOrder) {
          SortOrder.recent => b.lastActivityAt.compareTo(a.lastActivityAt),
          SortOrder.title =>
            a.title.toLowerCase().compareTo(b.title.toLowerCase()),
          SortOrder.key =>
            a.keyLabel.toLowerCase().compareTo(b.keyLabel.toLowerCase()),
          SortOrder.bpm => (a.bpm ?? 9999.0).compareTo(b.bpm ?? 9999.0),
        };
      });
      return filtered;
    });
  },
);

final favoriteSongsProvider = Provider<AsyncValue<List<LibrarySong>>>((ref) {
  final songsAsync = ref.watch(librarySongsProvider);
  return songsAsync.whenData(
    (songs) => songs.where((s) => s.isFavorite).toList(growable: false),
  );
});

final serverHealthProvider =
    AsyncNotifierProvider<ServerHealthNotifier, ServerHealth>(
  ServerHealthNotifier.new,
);

class ServerHealthNotifier extends AsyncNotifier<ServerHealth> {
  @override
  Future<ServerHealth> build() async {
    final baseUrl = ref.watch(
      appSettingsProvider.select((s) => s.laptopBaseUrl),
    );
    if (baseUrl == null || baseUrl.trim().isEmpty) {
      return ServerHealth.unreachable;
    }
    final api = ref.watch(laptopApiServiceProvider);
    return api.checkHealth(baseUrl);
  }

  Future<void> refresh() async {
    final baseUrl = ref.read(appSettingsProvider).laptopBaseUrl;
    if (baseUrl == null || baseUrl.trim().isEmpty) {
      state = const AsyncValue.data(ServerHealth.unreachable);
      return;
    }
    final api = ref.read(laptopApiServiceProvider);
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(() => api.checkHealth(baseUrl));
  }
}

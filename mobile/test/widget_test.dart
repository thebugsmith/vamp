import 'package:vamp/main.dart';
import 'package:vamp/models/library_song.dart';
import 'package:vamp/services/laptop_api_service.dart';
import 'package:vamp/state/providers.dart';
import 'package:vamp/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _EmptyLibraryNotifier extends LibraryNotifier {
  @override
  Future<List<LibrarySong>> build() async => const [];
}

class _OfflineServerHealthNotifier extends ServerHealthNotifier {
  @override
  Future<ServerHealth> build() async => ServerHealth.unreachable;
}

class _EmptyDiscoveryApiService extends LaptopApiService {
  @override
  Future<List<DiscoveredServer>> discoverServers({
    Duration timeout = const Duration(seconds: 4),
    int port = LaptopApiService.defaultServerPort,
    bool scanSubnet = true,
    bool includeMdns = true,
  }) async =>
      const [];
}

void main() {
  testWidgets('VampApp mounts HomeShell and navigates all 3 dock tabs', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          librarySongsProvider.overrideWith(_EmptyLibraryNotifier.new),
          serverHealthProvider.overrideWith(_OfflineServerHealthNotifier.new),
          laptopApiServiceProvider.overrideWithValue(
            _EmptyDiscoveryApiService(),
          ),
        ],
        child: const VampApp(),
      ),
    );
    await tester.pumpAndSettle();

    final materialApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(materialApp.themeMode, ThemeMode.dark);
    expect(
      materialApp.darkTheme?.extension<VampColors>()?.canvas,
      const Color(0xFF101114),
    );
    expect(
      materialApp.theme?.extension<VampColors>()?.accent,
      const Color(0xFFFF4D2D),
    );

    expect(find.text('Library'), findsOneWidget);
    expect(find.text('No songs in ChordBook yet'), findsOneWidget);

    await tester.tap(find.text('Upload'));
    await tester.pumpAndSettle();
    expect(find.text('Upload & Sync'), findsOneWidget);

    await tester.tap(find.text('Favorites'));
    await tester.pumpAndSettle();
    expect(find.text('No favorite songs yet'), findsOneWidget);

    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    expect(find.text('Library'), findsOneWidget);
    expect(find.text('No songs in ChordBook yet'), findsOneWidget);
  });
}

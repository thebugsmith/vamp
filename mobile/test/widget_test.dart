import 'package:chordi/main.dart';
import 'package:chordi/models/library_song.dart';
import 'package:chordi/services/laptop_api_service.dart';
import 'package:chordi/state/providers.dart';
import 'package:chordi/theme/app_theme.dart';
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

void main() {
  testWidgets('ChordiApp mounts HomeShell and navigates all 3 dock tabs', (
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
        ],
        child: const ChordiApp(),
      ),
    );
    await tester.pumpAndSettle();

    final materialApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(materialApp.themeMode, ThemeMode.dark);
    expect(
      materialApp.darkTheme?.extension<ChordiColors>()?.canvas,
      const Color(0xFF101114),
    );
    expect(
      materialApp.theme?.extension<ChordiColors>()?.accent,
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

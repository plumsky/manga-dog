import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manga_dog/app.dart';
import 'package:manga_dog/core/objectbox_database.dart';
import 'package:manga_dog/models/objectbox_models.dart';
import 'package:manga_dog/providers/objectbox_database.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('MangaReaderApp renders home shell', (WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          objectBoxDatabaseProvider.overrideWith(
            (ref) async => _FakeObjectBoxDatabase(),
          ),
          recentManagerProvider.overrideWith((ref) async => <Manga>[]),
          databaseStatsProvider.overrideWith(
            (ref) async => DatabaseStats(
              mangaCount: 0,
              bookmarkCount: 0,
              translationCacheCount: 0,
              readingHistoryCount: 0,
              databaseSize: 0,
            ),
          ),
        ],
        child: const MangaReaderApp(),
      ),
    );
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('Manga dog'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.byType(IconButton), findsNWidgets(2));
    expect(find.textContaining('Recent Reads'), findsOneWidget);
  });
}

class _FakeObjectBoxDatabase implements ObjectBoxDatabase {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

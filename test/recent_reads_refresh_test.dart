import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:manga_dog/app.dart';
import 'package:manga_dog/core/objectbox_database.dart';
import 'package:manga_dog/entities/app_config.dart';
import 'package:manga_dog/models/objectbox_models.dart';
import 'package:manga_dog/pages/show_pictures.dart';
import 'package:manga_dog/providers/app_config_provider.dart';
import 'package:manga_dog/providers/objectbox_database.dart';

const _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAACXBIWXMAAAABAAAAAQBPJcTW'
    'AAAAEElEQVR4nGP4y8AARwzEcQCrMw/RBpGVewAAAABJRU5ErkJggg==';

void main() {
  testWidgets('opening a new folder refreshes recent reads on return',
      (tester) async {
    final directory =
        await tester.runAsync(Directory.systemTemp.createTemp) ??
        (throw StateError('Could not create test directory'));
    addTearDown(() => tester.runAsync(() async {
      for (var attempt = 0; attempt < 10; attempt++) {
        try {
          await directory.delete(recursive: true);
          return;
        } on PathAccessException {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    }));
    final cover = File('${directory.path}${Platform.pathSeparator}cover.png');
    await tester.runAsync(() => cover.writeAsBytes(base64Decode(_pngBase64)));

    final db = _InMemoryObjectBoxDatabase();
    for (var i = 0; i < 10; i++) {
      await db.addOrUpdateMangaByPath(
        path: '${directory.path}${Platform.pathSeparator}old_$i',
        title: 'Old $i',
      );
    }

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          objectBoxDatabaseProvider.overrideWith((ref) async => db),
          appConfigProvider.overrideWith(_FakeAppConfigNotifier.new),
        ],
        child: const MangaReaderApp(),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    final container = ProviderScope.containerOf(
      tester.element(find.byType(MangaReaderApp)),
    );
    final before = container.read(recentManagerProvider).value;
    expect(before, isNotNull);
    expect(before!.length, 10);
    expect(before.first.folderPath, isNot(directory.path));
    expect(find.textContaining('(10)'), findsOneWidget);

    // Submit the new folder path through the TextField's real callback. Real
    // dart:io streams and FakeAsync microtasks must be driven alternately.
    final onSubmitted =
        tester.widget<TextField>(find.byType(TextField)).onSubmitted!;
    await tester.runAsync(() async {
      onSubmitted(directory.path);
    });
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    }

    expect(find.byType(ShowPictures), findsOneWidget);

    Navigator.of(tester.element(find.byType(ShowPictures))).pop();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    final after = container.read(recentManagerProvider).value;
    expect(after, isNotNull);
    expect(after!.length, 10);
    expect(after.first.folderPath, directory.path);
    expect(after.first.coverPath, cover.path);
    expect(find.textContaining('(11)'), findsOneWidget);
  });
}

class _FakeAppConfigNotifier extends AppConfigNotifier {
  @override
  AppConfig build() => const AppConfig();
}

/// In-memory stand-in for ObjectBox with strictly increasing read timestamps.
class _InMemoryObjectBoxDatabase implements ObjectBoxDatabase {
  final List<Manga> _mangas = [];
  int _nextId = 1;
  DateTime _clock = DateTime(2027, 1, 1, 10);

  @override
  Future<Manga> addOrUpdateMangaByPath({
    required String path,
    required String title,
    String? coverPath,
    int? totalPages,
    Map<String, dynamic>? metadata,
  }) async {
    _clock = _clock.add(const Duration(seconds: 1));
    final existing = _mangas.firstWhere(
      (manga) => manga.folderPath == path,
      orElse: () => Manga(title: title, folderPath: path),
    );
    if (!_mangas.contains(existing)) {
      existing.id = _nextId++;
      _mangas.add(existing);
    }
    existing.title = title;
    existing.lastReadAt = _clock;
    if (coverPath != null) existing.coverPath = coverPath;
    if (totalPages != null) existing.totalPages = totalPages;
    return existing;
  }

  @override
  Future<List<Manga>> getRecentlyOpenedManga({
    int limit = 20,
    int offset = 0,
  }) async {
    final sorted = List<Manga>.from(_mangas)
      ..sort((a, b) => b.lastReadAt!.compareTo(a.lastReadAt!));
    final end = (offset + limit).clamp(0, sorted.length);
    return sorted.sublist(offset.clamp(0, sorted.length), end);
  }

  @override
  Future<DatabaseStats> getStats() async => DatabaseStats(
        mangaCount: _mangas.length,
        bookmarkCount: 0,
        translationCacheCount: 0,
        readingHistoryCount: 0,
        databaseSize: 0,
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

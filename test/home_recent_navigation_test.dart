import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manga_dog/core/objectbox_database.dart';
import 'package:manga_dog/models/objectbox_models.dart';
import 'package:manga_dog/providers/objectbox_database.dart';
import 'package:manga_dog/app.dart';
import 'package:photo_view/photo_view.dart';

void main() {
  testWidgets('tapping a recent manga opens its folder', (tester) async {
    final directory =
        await tester.runAsync(Directory.systemTemp.createTemp) ??
        (throw StateError('Could not create test directory'));
    addTearDown(() => tester.runAsync(() => directory.delete(recursive: true)));
    final cover = File('${directory.path}${Platform.pathSeparator}cover.png');
    await tester.runAsync(() => cover.writeAsBytes([]));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          objectBoxDatabaseProvider.overrideWith(
            (ref) async => _FakeObjectBoxDatabase(),
          ),
          recentManagerProvider.overrideWith(
            (ref) async => [
              Manga(
                title: 'Recent manga',
                folderPath: directory.path,
                coverPath: cover.path,
              ),
            ],
          ),
          databaseStatsProvider.overrideWith(
            (ref) async => DatabaseStats(
              mangaCount: 1,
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
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.byType(ListView), findsOneWidget);
    debugPrint(
      'Home texts: ${tester.widgetList<Text>(find.byType(Text)).map((text) => text.data).toList()}',
    );
    debugPrint(
      'List axes: ${tester.widgetList<ListView>(find.byType(ListView)).map((list) => list.scrollDirection).toList()}',
    );
    debugPrint(
      'Recent list items: ${find.byType(GestureDetector).evaluate().length}',
    );

    await tester.tap(
      find.descendant(
        of: find.byType(ListView),
        matching: find.byType(GestureDetector),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(PhotoView), findsOneWidget);
  });
}

class _FakeObjectBoxDatabase implements ObjectBoxDatabase {
  @override
  Future<Manga> addOrUpdateMangaByPath({
    required String path,
    required String title,
    String? coverPath,
    int? totalPages,
    Map<String, dynamic>? metadata,
  }) async {
    return Manga(
      title: title,
      folderPath: path,
      coverPath: coverPath,
      totalPages: totalPages,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

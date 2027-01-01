import 'dart:io';

import 'package:material_ui/material_ui.dart';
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
    addTearDown(() => tester.runAsync(() async {
      // On Windows, FileImage can briefly keep the cover file open after the
      // widget tree is torn down; retry rather than failing the whole test.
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
    // 回归断言：列表项若宽度塌陷为 0，finder 会跳过不可见节点。
    expect(
      find.descendant(
        of: find.byType(ListView),
        matching: find.byType(GestureDetector),
      ),
      findsOneWidget,
    );

    // 点击回调会触发 dart:io 的真实异步 I/O（Directory.exists / Directory.list），
    // 需在 runAsync 的真实 zone 中驱动，否则 FakeAsync 无法推进 Stream 事件。
    await tester.runAsync(() async {
      await tester.tap(
        find.descendant(
          of: find.byType(ListView),
          matching: find.byType(GestureDetector),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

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

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manga_dog/pages/show_pictures.dart';
import 'package:manga_dog/providers/reader_shortcuts_provider.dart';
import 'package:manga_dog/utils/page_source.dart';
import 'package:manga_dog/utils/reader_shortcuts.dart';
import 'package:manga_dog/widgets/loading_widget.dart';
import 'package:manga_dog/widgets/rounded_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photo_view/photo_view.dart';

class _CountingPageSource extends MangaPageSource {
  _CountingPageSource(this.count);

  final int count;
  final Map<int, Uint8List> _cache = {};
  final List<int> requests = [];

  static final Uint8List _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAACXBIWXMAAAABAAAAAQBPJcTWAAAAEElEQVR4nGP4y8AARwzEcQCrMw/RBpGVewAAAABJRU5ErkJggg==',
  );

  @override
  int get pageCount => count;

  @override
  Uint8List? getCachedPage(int index) => _cache[index];

  @override
  Future<Uint8List> getPageBytes(int index) async {
    requests.add(index);
    final cached = _cache[index];
    if (cached != null) return cached;
    final bytes = Uint8List.fromList(_png);
    _cache[index] = bytes;
    return bytes;
  }

  @override
  void dispose() {}
}

void main() {
  testWidgets('scrolling thumbnails does not reload the main page',
      (tester) async {
    final source = _CountingPageSource(20);
    Future<void> settleViewer() async {
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        if (find.byType(PhotoView).evaluate().isNotEmpty) return;
      }
    }

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          readerShortcutsProvider.overrideWithValue(ReaderShortcuts.defaults()),
        ],
        child: MaterialApp(home: ShowPictures(source: source)),
      ),
    );
    await settleViewer();

    expect(find.byType(PhotoView), findsOneWidget);
    expect(find.byType(LoadingWidget), findsNothing);
    expect(source.requests.first, 0);

    // Scroll the thumbnail strip so its index notifier updates repeatedly.
    await tester.drag(find.byType(ListView), const Offset(-400, 0));
    await settleViewer();

    // Main view must stay on the already loaded page without flashing loading.
    expect(find.byType(PhotoView), findsOneWidget);
    expect(find.byType(LoadingWidget), findsNothing);
    expect(source.requests.where((index) => index == 0).length, 1);

    // Thumbnails have a fixed, non-null width so scrolling cannot jitter.
    final widths = tester.widgetList<RoundedImage>(find.byType(RoundedImage))
        .map((image) => image.width)
        .toSet();
    expect(widths.length, 1);
    expect(widths.first, isNotNull);

    // Re-selecting page 0 hits the provider cache without a new load.
    await tester.tap(find.byType(ListView));
    await settleViewer();
    expect(source.requests.where((index) => index == 0).length, 1);
  });
}

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:manga_dog/app.dart';
import 'package:manga_dog/entities/app_config.dart';
import 'package:manga_dog/pages/settings_pages.dart';
import 'package:manga_dog/pages/show_pictures.dart';
import 'package:manga_dog/providers/app_config_provider.dart';
import 'package:manga_dog/providers/reader_shortcuts_provider.dart';
import 'package:manga_dog/utils/page_source.dart';
import 'package:manga_dog/utils/reader_shortcuts.dart';
import 'package:photo_view/photo_view.dart';

class _TestPageSource extends MangaPageSource {
  static final Uint8List _png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAACXBIWXMAAAABAAAAAQBPJcTWAAAAEElEQVR4nGP4y8AARwzEcQCrMw/RBpGVewAAAABJRU5ErkJggg==',
  );

  final int count;
  final Map<int, Uint8List> _cache = {};

  _TestPageSource(this.count);

  @override
  int get pageCount => count;

  @override
  Uint8List? getCachedPage(int index) => _cache[index];

  @override
  Future<Uint8List> getPageBytes(int index) async {
    return _cache.putIfAbsent(index, () => Uint8List.fromList(_png));
  }

  @override
  void dispose() {}
}

Future<void> _settleViewer(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    if (find.byType(PhotoView).evaluate().isNotEmpty) return;
  }
}

double _currentScale(WidgetTester tester) {
  final controller = tester.widget<PhotoView>(find.byType(PhotoView)).controller!;
  return controller.scale!;
}

Offset _currentPosition(WidgetTester tester) {
  final controller = tester.widget<PhotoView>(find.byType(PhotoView)).controller!;
  return controller.position;
}

class _FakeConfigNotifier extends AppConfigNotifier {
  static ReaderShortcuts? lastWritten;

  @override
  AppConfig build() => const AppConfig();

  @override
  Future<void> setReaderShortcuts(ReaderShortcuts shortcuts) async {
    lastWritten = shortcuts;
    state = state.copyWith(readerShortcuts: shortcuts.toJson());
  }
}

void _useDesktopPlatform() {
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
}

void main() {

  group('ReaderShortcuts', () {
    test('defaults round-trip through JSON', () {
      final defaults = ReaderShortcuts.defaults();
      final restored = ReaderShortcuts.fromJson(defaults.toJson());

      expect(restored, defaults);
      expect(
        restored.bindingFor(ReaderShortcutAction.previousPage)?.displayLabel,
        '←',
      );
      expect(
        restored.bindingFor(ReaderShortcutAction.nextPage)?.displayLabel,
        '→',
      );
    });

    test('falls back to defaults on malformed or partial JSON', () {
      expect(ReaderShortcuts.fromJson('not-json'), ReaderShortcuts.defaults());
      expect(ReaderShortcuts.fromJson('{}'), ReaderShortcuts.defaults());
      expect(ReaderShortcuts.fromJson(null), ReaderShortcuts.defaults());
    });

    test('rebinding swaps conflicting action instead of duplicating', () {
      final config = ReaderShortcuts.defaults();
      final updated = config.withBinding(
        ReaderShortcutAction.previousPage,
        const ShortcutKey(key: LogicalKeyboardKey.arrowRight),
      );

      expect(
        updated.bindingFor(ReaderShortcutAction.previousPage),
        const ShortcutKey(key: LogicalKeyboardKey.arrowRight),
      );
      expect(
        updated.bindingFor(ReaderShortcutAction.nextPage),
        const ShortcutKey(key: LogicalKeyboardKey.arrowLeft),
      );
      expect(updated.toActivatorMap().length, ReaderShortcutAction.values.length);
    });

    test('modifier combinations serialize and parse', () {
      const combo = ShortcutKey(
        key: LogicalKeyboardKey.keyA,
        control: true,
        shift: true,
      );
      final parsed = ShortcutKey.tryParse(combo.serialize());
      expect(parsed, combo);
      expect(parsed?.displayLabel, contains('Ctrl'));
      expect(parsed?.displayLabel, contains('Shift'));
      expect(ShortcutKey.tryParse('ctrl+1'), isNull);
    });
  });

  testWidgets('arrow keys turn pages on desktop', (tester) async {
    _useDesktopPlatform();
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: ShowPictures(source: _TestPageSource(5))),
      ),
    );
    await _settleViewer(tester);

    expect(find.text('1 / 5'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await _settleViewer(tester);
    expect(find.text('2 / 5'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await _settleViewer(tester);
    expect(find.text('1 / 5'), findsOneWidget);
  });

  testWidgets('custom configured shortcut replaces default binding',
      (tester) async {
    _useDesktopPlatform();
    final custom = ReaderShortcuts.defaults().withBinding(
      ReaderShortcutAction.nextPage,
      const ShortcutKey(key: LogicalKeyboardKey.keyN, control: true),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [readerShortcutsProvider.overrideWithValue(custom)],
        child: MaterialApp(home: ShowPictures(source: _TestPageSource(5))),
      ),
    );
    await _settleViewer(tester);

    // Old binding no longer turns the page.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await _settleViewer(tester);
    expect(find.text('1 / 5'), findsOneWidget);

    // New binding works.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await _settleViewer(tester);
    expect(find.text('2 / 5'), findsOneWidget);
  });

  testWidgets('mouse wheel zooms the displayed page', (tester) async {
    _useDesktopPlatform();
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: ShowPictures(source: _TestPageSource(5))),
      ),
    );
    await _settleViewer(tester);

    final initialScale = _currentScale(tester);
    final center = tester.getCenter(find.byType(PhotoView));

    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: center,
        scrollDelta: const Offset(0, -120),
        kind: PointerDeviceKind.mouse,
      ),
    );
    await tester.pump();

    expect(_currentScale(tester), greaterThan(initialScale));

    // Zooming back to fit restores the thumbnail strip.
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: center,
        scrollDelta: const Offset(0, 120),
        kind: PointerDeviceKind.mouse,
      ),
    );
    await tester.pump();
    expect(_currentScale(tester), closeTo(initialScale, 0.001));
  });

  testWidgets('left mouse button drags a zoomed page', (tester) async {
    _useDesktopPlatform();
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: ShowPictures(source: _TestPageSource(5))),
      ),
    );
    await _settleViewer(tester);

    final center = tester.getCenter(find.byType(PhotoView));
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: center,
        scrollDelta: const Offset(0, -240),
        kind: PointerDeviceKind.mouse,
      ),
    );
    await tester.pump();

    final before = _currentPosition(tester);
    final gesture = await tester.startGesture(
      center,
      kind: PointerDeviceKind.mouse,
      buttons: kPrimaryMouseButton,
    );
    await gesture.moveBy(const Offset(30, 20));
    await tester.pump();
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 100));

    final after = _currentPosition(tester);
    expect(after, isNot(before));
  });

  testWidgets('settings page rebinds shortcut through capture dialog',
      (tester) async {
    _useDesktopPlatform();
    _FakeConfigNotifier.lastWritten = null;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appConfigProvider.overrideWith(_FakeConfigNotifier.new),
        ],
        child: const MaterialApp(home: SettingsPages()),
      ),
    );
    await tester.pump();

    expect(find.text('上一页'), findsOneWidget);
    expect(find.text('←'), findsOneWidget);

    await tester.tap(find.widgetWithText(OutlinedButton, '←'));
    await tester.pumpAndSettle();
    expect(find.text('请按下按键组合…'), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    final written = _FakeConfigNotifier.lastWritten;
    expect(written, isNotNull);
    expect(
      written!.bindingFor(ReaderShortcutAction.previousPage),
      const ShortcutKey(key: LogicalKeyboardKey.keyP, control: true),
    );
    expect(find.widgetWithText(OutlinedButton, 'Ctrl + P'), findsOneWidget);
  });

  testWidgets('capture dialog cancels on Escape', (tester) async {
    _useDesktopPlatform();

    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump();
    final future = showDialog<ShortcutKey>(
      context: tester.element(find.byType(SizedBox)),
      builder: (_) => const ShortcutCaptureDialog(
        action: ReaderShortcutAction.nextPage,
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(await future, isNull);
  });

  testWidgets('settings entry only appears on desktop', (tester) async {
    _useDesktopPlatform();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [appConfigProvider.overrideWith(_FakeConfigNotifier.new)],
        child: const MangaReaderApp(),
      ),
    );
    await tester.pump();
    expect(find.byTooltip('快捷键设置'), findsOneWidget);

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appConfigProvider.overrideWith(_FakeConfigNotifier.new)],
        child: const MangaReaderApp(),
      ),
    );
    expect(find.byTooltip('快捷键设置'), findsNothing);
  });
}

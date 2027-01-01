import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../utils/reader_shortcuts.dart';
import 'app_config_provider.dart';

/// Parsed desktop reader shortcuts, kept in sync with persisted AppSetting.
final readerShortcutsProvider = Provider<ReaderShortcuts>((ref) {
  return ReaderShortcuts.fromJson(
    ref.watch(appConfigProvider).readerShortcuts,
  );
});

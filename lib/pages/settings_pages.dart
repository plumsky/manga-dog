import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:manga_dog/providers/app_config_provider.dart';
import 'package:manga_dog/providers/reader_shortcuts_provider.dart';
import 'package:manga_dog/utils/reader_shortcuts.dart';

/// Desktop settings page for configuring reader keyboard shortcuts.
class SettingsPages extends HookConsumerWidget {
  const SettingsPages({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shortcuts = ref.watch(readerShortcutsProvider);
    final notifier = ref.read(appConfigProvider.notifier);

    Future<void> capture(ReaderShortcutAction action) async {
      final captured = await showDialog<ShortcutKey>(
        context: context,
        builder: (_) => ShortcutCaptureDialog(
          action: action,
          current: shortcuts.bindingFor(action),
        ),
      );
      if (captured == null || !context.mounted) return;
      await notifier.setReaderShortcuts(
        shortcuts.withBinding(action, captured),
      );
    }

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Text(
          '快捷键设置',
          style: TextStyle(color: Colors.white),
        ),
        actions: [
          TextButton(
            onPressed: () =>
                notifier.setReaderShortcuts(ReaderShortcuts.defaults()),
            child: const Text(
              '恢复全部默认',
              style: TextStyle(color: Colors.white70),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        children: [
          const Text(
            '点击按键后按下新的组合键；Esc 取消录制。若与其他操作冲突，将自动交换绑定。',
            style: TextStyle(color: Colors.white70, fontSize: 13),
          ),
          const SizedBox(height: 16),
          for (final action in ReaderShortcutAction.values)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                action.label,
                style: const TextStyle(color: Colors.white),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 160,
                    child: OutlinedButton(
                      onPressed: () => capture(action),
                      child: Text(
                        shortcuts.bindingFor(action)?.displayLabel ?? '未绑定',
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    icon: const Icon(Icons.restore, color: Colors.white70),
                    tooltip: '恢复默认',
                    onPressed: () => notifier.setReaderShortcuts(
                      shortcuts.resetToDefault(action),
                    ),
                  ),
                ],
              ),
            ),
          const Divider(color: Colors.white24),
          const ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('鼠标操作', style: TextStyle(color: Colors.white)),
            subtitle: Text(
              '滚轮缩放 · 左键按住拖动 · 双击复位缩放',
              style: TextStyle(color: Colors.white70),
            ),
          ),
        ],
      ),
    );
  }
}

/// Captures the next non-modifier key combination via a focused listener.
class ShortcutCaptureDialog extends HookWidget {
  const ShortcutCaptureDialog({
    super.key,
    required this.action,
    this.current,
  });

  final ReaderShortcutAction action;
  final ShortcutKey? current;

  @override
  Widget build(BuildContext context) {
    final focusNode = useFocusNode();

    useEffect(() {
      focusNode.requestFocus();
      return null;
    }, [focusNode]);

    return AlertDialog(
      backgroundColor: Colors.grey[900],
      title: Text('为「${action.label}」录制快捷键'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '当前：${current?.displayLabel ?? '未绑定'}',
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
          const SizedBox(height: 16),
          KeyboardListener(
            focusNode: focusNode,
            autofocus: true,
            onKeyEvent: (KeyEvent event) {
              if (event is! KeyDownEvent) return;
              if (event.logicalKey == LogicalKeyboardKey.escape) {
                Navigator.of(context).pop();
                return;
              }
              if (ShortcutKey.isModifier(event.logicalKey)) return;
              Navigator.of(context).pop(ShortcutKey.fromEvent(event));
            },
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 20),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white54),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Text(
                '请按下按键组合…',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    );
  }
}

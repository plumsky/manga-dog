import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show ShortcutActivator, SingleActivator;

/// Actions that can be bound to keyboard shortcuts in the desktop reader.
enum ReaderShortcutAction {
  previousPage('上一页'),
  nextPage('下一页'),
  zoomIn('放大'),
  zoomOut('缩小'),
  resetZoom('重置缩放');

  const ReaderShortcutAction(this.label);

  final String label;
}

/// A single key combination: optional modifiers plus one trigger key.
///
/// Serialized using [LogicalKeyboardKey.keyId] so stored bindings are stable
/// across locales, keyboard layouts, and debug/release builds.
class ShortcutKey {
  const ShortcutKey({
    required this.key,
    this.control = false,
    this.alt = false,
    this.shift = false,
    this.meta = false,
  });

  final LogicalKeyboardKey key;
  final bool control;
  final bool alt;
  final bool shift;
  final bool meta;

  static const _prefixControl = 'ctrl';
  static const _prefixAlt = 'alt';
  static const _prefixShift = 'shift';
  static const _prefixMeta = 'meta';

  /// Builds a combination from a [KeyDownEvent] and the currently held modifiers.
  factory ShortcutKey.fromEvent(
    KeyEvent event, {
    Set<LogicalKeyboardKey>? pressedKeys,
  }) {
    final pressed =
        (pressedKeys ?? HardwareKeyboard.instance.logicalKeysPressed).toSet()
          ..remove(event.logicalKey);

    bool any(LogicalKeyboardKey target) => pressed.any((key) => key == target);

    return ShortcutKey(
      key: event.logicalKey,
      control:
          any(LogicalKeyboardKey.control) ||
          any(LogicalKeyboardKey.controlLeft) ||
          any(LogicalKeyboardKey.controlRight),
      alt:
          any(LogicalKeyboardKey.alt) ||
          any(LogicalKeyboardKey.altLeft) ||
          any(LogicalKeyboardKey.altRight),
      shift:
          any(LogicalKeyboardKey.shift) ||
          any(LogicalKeyboardKey.shiftLeft) ||
          any(LogicalKeyboardKey.shiftRight),
      meta:
          any(LogicalKeyboardKey.meta) ||
          any(LogicalKeyboardKey.metaLeft) ||
          any(LogicalKeyboardKey.metaRight),
    );
  }

  static bool isModifier(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.control ||
      key == LogicalKeyboardKey.controlLeft ||
      key == LogicalKeyboardKey.controlRight ||
      key == LogicalKeyboardKey.alt ||
      key == LogicalKeyboardKey.altLeft ||
      key == LogicalKeyboardKey.altRight ||
      key == LogicalKeyboardKey.shift ||
      key == LogicalKeyboardKey.shiftLeft ||
      key == LogicalKeyboardKey.shiftRight ||
      key == LogicalKeyboardKey.meta ||
      key == LogicalKeyboardKey.metaLeft ||
      key == LogicalKeyboardKey.metaRight;

  /// Encodes to e.g. `ctrl+shift+1057`.
  String serialize() {
    final parts = <String>[];
    if (control) parts.add(_prefixControl);
    if (alt) parts.add(_prefixAlt);
    if (shift) parts.add(_prefixShift);
    if (meta) parts.add(_prefixMeta);
    parts.add(key.keyId.toString());
    return parts.join('+');
  }

  static ShortcutKey? tryParse(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final parts = raw.trim().split('+');
    if (parts.isEmpty) return null;

    final keyId = int.tryParse(parts.last);
    if (keyId == null) return null;
    final key = LogicalKeyboardKey.findKeyByKeyId(keyId);
    if (key == null || isModifier(key)) return null;

    var control = false;
    var alt = false;
    var shift = false;
    var meta = false;
    for (final part in parts.take(parts.length - 1)) {
      switch (part) {
        case _prefixControl:
          control = true;
        case _prefixAlt:
          alt = true;
        case _prefixShift:
          shift = true;
        case _prefixMeta:
          meta = true;
        default:
          return null;
      }
    }
    return ShortcutKey(
      key: key,
      control: control,
      alt: alt,
      shift: shift,
      meta: meta,
    );
  }

  SingleActivator toActivator() => SingleActivator(
        key,
        control: control,
        alt: alt,
        shift: shift,
        meta: meta,
      );

  String get displayLabel {
    final prefix = <String>[];
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    if (control) prefix.add(isMac ? '⌃' : 'Ctrl');
    if (alt) prefix.add(isMac ? '⌥' : 'Alt');
    if (shift) prefix.add(isMac ? '⇧' : 'Shift');
    if (meta) prefix.add(isMac ? '⌘' : 'Meta');

    final symbol = _friendlyLabels[key] ??
        (key.keyLabel.isNotEmpty ? key.keyLabel : 'Key ${key.keyId}');
    return [...prefix, symbol].join(' + ');
  }

  static final Map<LogicalKeyboardKey, String> _friendlyLabels = {
    LogicalKeyboardKey.arrowLeft: '←',
    LogicalKeyboardKey.arrowRight: '→',
    LogicalKeyboardKey.arrowUp: '↑',
    LogicalKeyboardKey.arrowDown: '↓',
    LogicalKeyboardKey.space: 'Space',
    LogicalKeyboardKey.enter: 'Enter',
    LogicalKeyboardKey.escape: 'Esc',
    LogicalKeyboardKey.backspace: 'Backspace',
    LogicalKeyboardKey.tab: 'Tab',
    LogicalKeyboardKey.equal: '=',
    LogicalKeyboardKey.minus: '-',
    LogicalKeyboardKey.digit0: '0',
  };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ShortcutKey &&
          key == other.key &&
          control == other.control &&
          alt == other.alt &&
          shift == other.shift &&
          meta == other.meta;

  @override
  int get hashCode => Object.hash(key, control, alt, shift, meta);

  @override
  String toString() => displayLabel;
}

/// Serializable, user-configurable keyboard bindings for the desktop reader.
class ReaderShortcuts {
  const ReaderShortcuts(this._bindings);

  final Map<ReaderShortcutAction, ShortcutKey> _bindings;

  factory ReaderShortcuts.defaults() => ReaderShortcuts({
        ReaderShortcutAction.previousPage:
            const ShortcutKey(key: LogicalKeyboardKey.arrowLeft),
        ReaderShortcutAction.nextPage:
            const ShortcutKey(key: LogicalKeyboardKey.arrowRight),
        ReaderShortcutAction.zoomIn:
            const ShortcutKey(key: LogicalKeyboardKey.equal),
        ReaderShortcutAction.zoomOut:
            const ShortcutKey(key: LogicalKeyboardKey.minus),
        ReaderShortcutAction.resetZoom:
            const ShortcutKey(key: LogicalKeyboardKey.digit0),
      });

  factory ReaderShortcuts.fromJson(String? raw) {
    final defaults = ReaderShortcuts.defaults();
    if (raw == null || raw.trim().isEmpty) return defaults;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return defaults;

      final bindings = <ReaderShortcutAction, ShortcutKey>{};
      for (final action in ReaderShortcutAction.values) {
        final parsed = ShortcutKey.tryParse(decoded[action.name] as String?);
        if (parsed != null) {
          bindings[action] = parsed;
        }
      }
      // Fill any missing actions from defaults so partial config stays valid.
      for (final action in ReaderShortcutAction.values) {
        bindings.putIfAbsent(action, () => defaults._bindings[action]!);
      }
      return ReaderShortcuts(bindings);
    } catch (_) {
      return defaults;
    }
  }

  String toJson() => jsonEncode({
        for (final action in ReaderShortcutAction.values)
          action.name: _bindings[action]?.serialize(),
      });

  ShortcutKey? bindingFor(ReaderShortcutAction action) => _bindings[action];

  /// Rebinds [action], swapping with any other action that already uses [key]
  /// so two actions never share one combination.
  ReaderShortcuts withBinding(ReaderShortcutAction action, ShortcutKey key) {
    final updated = Map<ReaderShortcutAction, ShortcutKey>.from(_bindings);
    final previous = updated[action];
    for (final other in updated.entries.toList()) {
      if (other.key != action && other.value == key) {
        if (previous != null) {
          updated[other.key] = previous;
        } else {
          updated.remove(other.key);
        }
        break;
      }
    }
    updated[action] = key;
    return ReaderShortcuts(updated);
  }

  ReaderShortcuts resetToDefault(ReaderShortcutAction action) {
    final defaults = ReaderShortcuts.defaults();
    return withBinding(action, defaults._bindings[action]!);
  }

  Map<ShortcutActivator, ReaderShortcutAction> toActivatorMap() => {
        for (final entry in _bindings.entries)
          entry.value.toActivator(): entry.key,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReaderShortcuts && _bindings.length == other._bindings.length &&
          _bindings.entries.every(
            (entry) => other._bindings[entry.key] == entry.value,
          );

  @override
  int get hashCode => Object.hashAllUnordered(
        _bindings.entries.map((e) => Object.hash(e.key, e.value)),
      );
}

/// True on Windows, macOS and Linux; false on mobile and web.
bool isDesktopPlatform(TargetPlatform platform) =>
    platform == TargetPlatform.windows ||
    platform == TargetPlatform.macOS ||
    platform == TargetPlatform.linux;

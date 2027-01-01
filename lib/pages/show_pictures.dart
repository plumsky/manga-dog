import 'dart:collection';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:manga_dog/providers/reader_shortcuts_provider.dart';
import 'package:manga_dog/utils/app_logger.dart';
import 'package:manga_dog/utils/page_source.dart';
import 'package:manga_dog/utils/reader_shortcuts.dart';
import 'package:photo_view/photo_view.dart';

import '../widgets/auto_hide_widget.dart';
import '../widgets/loading_widget.dart';
import '../widgets/rounded_image.dart';

class ShowPictures extends HookConsumerWidget {
  ShowPictures({super.key, required this.source});

  final MangaPageSource source;
  final ScrollController _controller = ScrollController();

  final GlobalKey<ControllableAutoHideWidgetState> _widgetKeyPage = GlobalKey();
  final GlobalKey<_PageViewerState> _pageViewerKey = GlobalKey<_PageViewerState>();

  /// Keeps decoded main-view providers alive even when the source's byte LRU
  /// evicts a page while thumbnail scrolling.
  final LinkedHashMap<int, ImageProvider> _viewerProviders = LinkedHashMap();
  static const _maxViewerProviders = 8;

  static const _thumbnailGap = 8.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final desktop = isDesktopPlatform(defaultTargetPlatform);
    final shortcuts = ref.watch(readerShortcutsProvider);

    final screenHeight = MediaQuery.of(context).size.height;
    final screenWidth = MediaQuery.of(context).size.width;
    final bottomBarHeight = screenHeight / 5;
    final thumbHeight = bottomBarHeight - 24;
    final thumbWidth = thumbHeight * 0.72;
    final itemWidth = thumbWidth + _thumbnailGap;

    final selectedIndex = useState(0);
    final scrollIndex = useState(0);
    final visible = useState(true);

    useEffect(() {
      void onScroll() {
        final maxExtent = _controller.position.maxScrollExtent;
        final current = maxExtent <= 0 || source.pageCount == 0
            ? 0
            : ((_controller.position.pixels - thumbWidth / 2) / itemWidth)
                .round()
                .clamp(0, source.pageCount - 1);
        if (current != scrollIndex.value) {
          scrollIndex.value = current;
        }
      }

      void onSelectedChanged() {
        final maxExtent = _controller.position.maxScrollExtent;
        final target = (selectedIndex.value * itemWidth + thumbWidth / 2)
            .clamp(0.0, maxExtent);
        if ((_controller.position.pixels - target).abs() > 1) {
          _controller.animateTo(
            target,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
          );
        }
      }

      _controller.addListener(onScroll);
      selectedIndex.addListener(onSelectedChanged);
      return () {
        _controller.removeListener(onScroll);
        selectedIndex.removeListener(onSelectedChanged);
        _viewerProviders.clear();
        source.dispose();
      };
    }, []);

    final page = Scaffold(
      backgroundColor: Colors.black,
      body: Column(
        children: [
          Expanded(
            child: ValueListenableBuilder<int>(
              valueListenable: selectedIndex,
              builder: (context, index, _) => _PageViewer(
                key: _pageViewerKey,
                source: source,
                index: index,
                providerCache: _viewerProviders,
                maxCachedProviders: _maxViewerProviders,
                visible: visible,
                overlayKey: _widgetKeyPage,
                desktop: desktop,
              ),
            ),
          ),
          Visibility(
            visible: visible.value,
            maintainState: true,
            maintainAnimation: true,
            maintainSize: true,
            child: Padding(
              padding: const EdgeInsets.all(10.0),
              child: SizedBox(
                height: bottomBarHeight,
                child: Column(
                  children: [
                    ValueListenableBuilder<int>(
                      valueListenable: scrollIndex,
                      builder: (context, current, _) => Row(
                        children: [
                          Spacer(),
                          Text(
                            '${current + 1}',
                            style: TextStyle(color: Colors.white, fontSize: 12),
                          ),
                          SizedBox(width: 8),
                          Expanded(
                            child: LinearProgressIndicator(
                              value: source.pageCount > 1
                                  ? current / (source.pageCount - 1)
                                  : 0,
                              color: Colors.white,
                              backgroundColor: Colors.grey,
                            ),
                          ),
                          SizedBox(width: 8),
                          Text(
                            '${source.pageCount}',
                            style: TextStyle(color: Colors.white, fontSize: 12),
                          ),
                          Spacer(),
                        ],
                      ),
                    ),
                    SizedBox(height: 8),
                    Expanded(
                      child: Stack(
                        alignment: AlignmentDirectional.topCenter,
                        children: [
                          ListView.separated(
                            scrollDirection: Axis.horizontal,
                            controller: _controller,
                            padding: EdgeInsets.symmetric(
                              horizontal: screenWidth / 2,
                            ),
                            itemCount: source.pageCount,
                            separatorBuilder: (_, _) =>
                                SizedBox(width: _thumbnailGap),
                            itemBuilder: (context, index) => _ThumbnailTile(
                              source: source,
                              index: index,
                              width: thumbWidth,
                              height: thumbHeight,
                              onTap: () {
                                selectedIndex.value = index;
                                _widgetKeyPage.currentState?.show();
                              },
                            ),
                          ),
                          IgnorePointer(
                            ignoring: true,
                            child: Container(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  colors: [
                                    Colors.black.withAlpha(230),
                                    Colors.transparent,
                                    Colors.black.withAlpha(230),
                                  ],
                                  stops: [0.1, 0.5, 0.9],
                                  begin: Alignment.centerLeft,
                                  end: Alignment.centerRight,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.startTop,
      floatingActionButton: FloatingActionButton(
        backgroundColor: Colors.transparent,
        onPressed: () {
          Navigator.pop(context);
        },
        child: Icon(CupertinoIcons.back),
      ),
    );

    if (!desktop) return page;

    return Shortcuts(
      shortcuts: {
        for (final entry in shortcuts.toActivatorMap().entries)
          entry.key: _ReaderIntent(entry.value),
      },
      child: Actions(
        actions: {
          _ReaderIntent: CallbackAction<_ReaderIntent>(
            onInvoke: (intent) {
              _handleShortcut(
                intent.action,
                selectedIndex,
                source.pageCount,
              );
              return null;
            },
          ),
        },
        child: Focus(autofocus: true, child: page),
      ),
    );
  }

  void _handleShortcut(
    ReaderShortcutAction action,
    ValueNotifier<int> selectedIndex,
    int pageCount,
  ) {
    switch (action) {
      case ReaderShortcutAction.previousPage:
        if (selectedIndex.value > 0) selectedIndex.value -= 1;
      case ReaderShortcutAction.nextPage:
        if (selectedIndex.value < pageCount - 1) selectedIndex.value += 1;
      case ReaderShortcutAction.zoomIn:
        _pageViewerKey.currentState?.zoomBy(1.25);
      case ReaderShortcutAction.zoomOut:
        _pageViewerKey.currentState?.zoomBy(1 / 1.25);
      case ReaderShortcutAction.resetZoom:
        _pageViewerKey.currentState?.resetZoom();
    }
  }
}

class _ReaderIntent extends Intent {
  const _ReaderIntent(this.action);

  final ReaderShortcutAction action;
}

/// Main page viewer: owns its load lifecycle so thumbnail scrolling never
/// re-issues page loads, and keeps the previous page visible while the next
/// one decodes to avoid black-flash bouncing.
class _PageViewer extends StatefulWidget {
  const _PageViewer({
    super.key,
    required this.source,
    required this.index,
    required this.providerCache,
    required this.maxCachedProviders,
    required this.visible,
    required this.overlayKey,
    required this.desktop,
  });

  final MangaPageSource source;
  final int index;
  final LinkedHashMap<int, ImageProvider> providerCache;
  final int maxCachedProviders;
  final ValueNotifier<bool> visible;
  final GlobalKey<ControllableAutoHideWidgetState> overlayKey;
  final bool desktop;

  @override
  State<_PageViewer> createState() => _PageViewerState();
}

class _PageViewerState extends State<_PageViewer> {
  static const _maxZoomFactor = 6.0;
  static const _wheelZoomSensitivity = 0.0015;

  final _photoController = PhotoViewController();
  final _scaleStateController = PhotoViewScaleStateController();
  double? _baseScale;
  Offset? _dragOriginPosition;
  Offset? _dragOriginLocal;

  ImageProvider? _provider;
  int? _loadedIndex;
  int? _pendingIndex;

  @override
  void initState() {
    super.initState();
    _load(widget.index);
  }

  @override
  void dispose() {
    _photoController.dispose();
    _scaleStateController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _PageViewer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index || oldWidget.source != widget.source) {
      _load(widget.index);
    }
  }

  void _load(int index) {
    if (widget.source.pageCount == 0) {
      _pendingIndex = null;
      return;
    }
    final clamped = index.clamp(0, widget.source.pageCount - 1);
    if (_loadedIndex != null && _loadedIndex != clamped) {
      _resetZoom();
    }
    _pendingIndex = clamped;

    final cached = widget.providerCache[clamped] ?? _resolveProvider(clamped);
    if (cached != null) {
      _cacheProvider(clamped, cached);
      if (_loadedIndex != clamped || _provider != cached) {
        setState(() {
          _loadedIndex = clamped;
          _provider = cached;
        });
      }
      _prefetchAround(clamped);
      return;
    }

    // Keep the previous page on screen until the requested page is decoded,
    // so switching pages never flashes a spinner/blank frame.
    widget.source.getPageBytes(clamped).then((bytes) async {
      if (!mounted) return;
      final provider = MemoryImage(bytes);
      try {
        await precacheImage(provider, context);
      } catch (error, stackTrace) {
        AppLogger.warning('Failed to precache page $clamped', error: error);
        AppLogger.debug('$stackTrace');
      }
      if (!mounted || _pendingIndex != clamped) return;
      _cacheProvider(clamped, provider);
      setState(() {
        _loadedIndex = clamped;
        _provider = provider;
      });
      _prefetchAround(clamped);
    }).ignore();
  }

  ImageProvider? _resolveProvider(int index) {
    final streaming = widget.source.mainImageProvider(index);
    if (streaming != null) return streaming;
    final bytes = widget.source.getCachedPage(index);
    return bytes != null ? MemoryImage(bytes) : null;
  }

  void _cacheProvider(int index, ImageProvider provider) {
    widget.providerCache.remove(index);
    widget.providerCache[index] = provider;
    while (widget.providerCache.length > widget.maxCachedProviders) {
      final oldest = widget.providerCache.keys.first;
      if (oldest == _loadedIndex || oldest == _pendingIndex) break;
      widget.providerCache.remove(oldest);
    }
  }

  void _prefetchAround(int index) {
    for (final delta in const [-1, 1, -2, 2]) {
      final neighbor = index + delta;
      if (neighbor < 0 || neighbor >= widget.source.pageCount) continue;
      if (widget.providerCache.containsKey(neighbor)) continue;
      if (widget.source.getCachedPage(neighbor) != null) continue;
      widget.source.prefetch(neighbor);
    }
  }

  void _onScaleChanged(PhotoViewScaleState scale) {
    AppLogger.debug('Scale changed: $scale');
    widget.visible.value = scale == PhotoViewScaleState.initial ||
        scale == PhotoViewScaleState.zoomedOut;
  }

  /// Scales around the viewport center while keeping the zoom within
  /// [1x fitted, _maxZoomFactor x fitted] of the current page.
  void zoomBy(double factor) {
    final current = _photoController.scale;
    if (current == null || current <= 0) return;
    _baseScale ??= current;
    final base = _baseScale!;
    final next = (current * factor).clamp(base, base * _maxZoomFactor);
    if (next == current) return;
    _photoController.scale = next;
    widget.visible.value = next <= base * 1.001;
  }

  void _resetZoom() {
    _scaleStateController.setInvisibly(PhotoViewScaleState.initial);
    _photoController.reset();
    _baseScale = null;
  }

  void resetZoom() {
    _resetZoom();
    if (!widget.visible.value) widget.visible.value = true;
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (!widget.desktop || event is! PointerScrollEvent) return;
    final dy = event.scrollDelta.dy;
    if (dy == 0) return;
    final factor = math.exp(-dy * _wheelZoomSensitivity).clamp(0.6, 1.6);
    zoomBy(factor);
  }

  bool _isPrimaryMouse(PointerEvent event) =>
      widget.desktop &&
      event.kind == PointerDeviceKind.mouse &&
      event.buttons & kPrimaryMouseButton != 0;

  void _onPointerDown(PointerDownEvent event) {
    if (!_isPrimaryMouse(event)) return;
    _dragOriginPosition = _photoController.position;
    _dragOriginLocal = event.localPosition;
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (!_isPrimaryMouse(event) ||
        _dragOriginPosition == null ||
        _dragOriginLocal == null) {
      return;
    }
    _photoController.position =
        _dragOriginPosition! + (event.localPosition - _dragOriginLocal!);
  }

  void _onPointerEnd(PointerEvent event) {
    _dragOriginPosition = null;
    _dragOriginLocal = null;
  }

  @override
  Widget build(BuildContext context) {
    final image = _provider != null
        ? PhotoView(
            key: ValueKey<int>(_loadedIndex ?? widget.index),
            imageProvider: _provider,
            controller: _photoController,
            scaleStateController: _scaleStateController,
            minScale: PhotoViewComputedScale.contained,
            maxScale: PhotoViewComputedScale.contained * _maxZoomFactor,
            scaleStateChangedCallback: _onScaleChanged,
            // Desktop mouse pan/zoom/signal is handled explicitly below.
            disableGestures: widget.desktop,
          )
        : Center(child: LoadingWidget());

    final viewer = widget.desktop
        ? GestureDetector(
            onDoubleTap: resetZoom,
            child: Listener(
              onPointerSignal: _onPointerSignal,
              onPointerDown: _onPointerDown,
              onPointerMove: _onPointerMove,
              onPointerUp: _onPointerEnd,
              onPointerCancel: _onPointerEnd,
              child: image,
            ),
          )
        : image;

    return Stack(
      alignment: AlignmentGeometry.topCenter,
      children: [
        viewer,
        Positioned(
          top: 40,
          child: IgnorePointer(
            ignoring: true,
            child: ControllableAutoHideWidget(
              key: widget.overlayKey,
              delay: Duration(seconds: 3),
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.all(Radius.circular(12)),
                  color: Colors.black87,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(10.0),
                  child: Text(
                    '${(_loadedIndex ?? widget.index) + 1} / ${widget.source.pageCount}',
                    style: TextStyle(color: Colors.white, fontSize: 16),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Fixed-size thumbnail tile that caches its decoded bytes across rebuilds.
class _ThumbnailTile extends StatefulWidget {
  const _ThumbnailTile({
    required this.source,
    required this.index,
    required this.width,
    required this.height,
    required this.onTap,
  });

  final MangaPageSource source;
  final int index;
  final double width;
  final double height;
  final VoidCallback onTap;

  @override
  State<_ThumbnailTile> createState() => _ThumbnailTileState();
}

class _ThumbnailTileState extends State<_ThumbnailTile> {
  Uint8List? _bytes;

  @override
  void initState() {
    super.initState();
    _bytes = widget.source.getCachedPage(widget.index);
    if (_bytes == null) _load();
  }

  @override
  void didUpdateWidget(covariant _ThumbnailTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index || oldWidget.source != widget.source) {
      _bytes = widget.source.getCachedPage(widget.index);
      if (_bytes == null) _load();
    }
  }

  void _load() {
    widget.source.getPageBytes(widget.index).then((bytes) {
      if (!mounted) return;
      setState(() => _bytes = bytes);
    }).ignore();
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final image = _bytes != null
        ? RoundedImage(
            imageBytes: _bytes,
            width: widget.width,
            height: widget.height,
            cacheWidth: (widget.width * dpr).round(),
            cacheHeight: (widget.height * dpr).round(),
            fit: BoxFit.cover,
          )
        : Container(
            width: widget.width,
            height: widget.height,
            decoration: BoxDecoration(
              color: Colors.grey[900],
              borderRadius: BorderRadius.circular(8),
            ),
          );

    return GestureDetector(
      onTap: widget.onTap,
      child: SizedBox(
        width: widget.width,
        height: widget.height,
        child: image,
      ),
    );
  }
}

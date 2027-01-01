import 'dart:collection';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:manga_dog/utils/app_logger.dart';
import 'package:manga_dog/utils/keyboard_manager.dart';
import 'package:manga_dog/utils/page_source.dart';
import 'package:photo_view/photo_view.dart';

import '../widgets/auto_hide_widget.dart';
import '../widgets/loading_widget.dart';
import '../widgets/rounded_image.dart';

class ShowPictures extends HookConsumerWidget {
  ShowPictures({super.key, required this.source});

  final MangaPageSource source;
  final ScrollController _controller = ScrollController();

  final GlobalKey<ControllableAutoHideWidgetState> _widgetKeyPage = GlobalKey();

  /// Keeps decoded main-view providers alive even when the source's byte LRU
  /// evicts a page while thumbnail scrolling.
  final LinkedHashMap<int, ImageProvider> _viewerProviders = LinkedHashMap();
  static const _maxViewerProviders = 8;

  static const _thumbnailGap = 8.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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

      _controller.addListener(onScroll);
      _initKeyActions(source.pageCount, selectedIndex);
      return () {
        _controller.removeListener(onScroll);
        KeyboardManager().unregisterKeyEvent(LogicalKeyboardKey.arrowRight);
        KeyboardManager().unregisterKeyEvent(LogicalKeyboardKey.arrowLeft);
        _viewerProviders.clear();
        source.dispose();
      };
    }, []);

    return Scaffold(
      backgroundColor: Colors.black,
      body: Column(
        children: [
          Expanded(
            child: ValueListenableBuilder<int>(
              valueListenable: selectedIndex,
              builder: (context, index, _) => _PageViewer(
                source: source,
                index: index,
                providerCache: _viewerProviders,
                maxCachedProviders: _maxViewerProviders,
                visible: visible,
                overlayKey: _widgetKeyPage,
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
  }

  void _initKeyActions(int maxIndex, ValueNotifier<int> selectedIndex) {
    KeyboardManager().registerKeyEvent(
      key: LogicalKeyboardKey.arrowRight,
      onUp: () {
        if (selectedIndex.value < maxIndex - 1) {
          selectedIndex.value += 1;
        }
      },
    );

    KeyboardManager().registerKeyEvent(
      key: LogicalKeyboardKey.arrowLeft,
      onUp: () {
        if (selectedIndex.value > 0) {
          selectedIndex.value -= 1;
        }
      },
    );
  }
}

/// Main page viewer: owns its load lifecycle so thumbnail scrolling never
/// re-issues page loads, and keeps the previous page visible while the next
/// one decodes to avoid black-flash bouncing.
class _PageViewer extends StatefulWidget {
  const _PageViewer({
    required this.source,
    required this.index,
    required this.providerCache,
    required this.maxCachedProviders,
    required this.visible,
    required this.overlayKey,
  });

  final MangaPageSource source;
  final int index;
  final LinkedHashMap<int, ImageProvider> providerCache;
  final int maxCachedProviders;
  final ValueNotifier<bool> visible;
  final GlobalKey<ControllableAutoHideWidgetState> overlayKey;

  @override
  State<_PageViewer> createState() => _PageViewerState();
}

class _PageViewerState extends State<_PageViewer> {
  ImageProvider? _provider;
  int? _loadedIndex;
  int? _pendingIndex;

  @override
  void initState() {
    super.initState();
    _load(widget.index);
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
    widget.visible.value = (scale == PhotoViewScaleState.initial);
  }

  @override
  Widget build(BuildContext context) {
    final viewer = _provider != null
        ? PhotoView(
            key: ValueKey<int>(_loadedIndex ?? widget.index),
            imageProvider: _provider,
            scaleStateChangedCallback: _onScaleChanged,
          )
        : Center(child: LoadingWidget());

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

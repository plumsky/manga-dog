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

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final height = MediaQuery.of(context).size.height / 5;
    final width = MediaQuery.of(context).size.width / 2;

    final selectedIndex = useState(0);
    final scrollIndex = useState(0);
    final visible = useState(true);

    useEffect(() {
      void onScroll() {
        final current = source.pageCount == 0
            ? 0
            : (_controller.position.pixels * source.pageCount) ~/
                _controller.position.maxScrollExtent;
        if (current != selectedIndex.value) {
          scrollIndex.value = current;
        }
      }

      _controller.addListener(onScroll);
      _initKeyActions(source.pageCount, selectedIndex);
      return () {
        _controller.removeListener(onScroll);
        KeyboardManager().unregisterKeyEvent(LogicalKeyboardKey.arrowRight);
        KeyboardManager().unregisterKeyEvent(LogicalKeyboardKey.arrowLeft);
        source.dispose();
      };
    }, []);

    return Scaffold(
      backgroundColor: Colors.black,
      body: Column(
        children: [
          Expanded(child: _buildViewerWidget(selectedIndex, visible)),
          Visibility(
            visible: visible.value,
            maintainState: true,
            maintainAnimation: true,
            maintainSize: true,
            child: Padding(
              padding: const EdgeInsets.all(10.0),
              child: SizedBox(
                height: height,
                child: Column(
                  children: [
                    Row(
                      children: [
                        Spacer(),
                        Text(
                          '${scrollIndex.value + 1}',
                          style: TextStyle(color: Colors.white, fontSize: 12),
                        ),
                        SizedBox(width: 8),
                        Expanded(
                          child: LinearProgressIndicator(
                            value: source.pageCount > 1
                                ? scrollIndex.value / (source.pageCount - 1)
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
                    SizedBox(height: 8),
                    Expanded(
                      child: Stack(
                        alignment: AlignmentDirectional.topCenter,
                        children: [
                          _buildImagesListWidget(selectedIndex, height, width),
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

  Widget _buildPageThumbnail(
    BuildContext context,
    int index,
    double height,
  ) {
    final cacheHeight = (height * MediaQuery.devicePixelRatioOf(context))
        .round();
    final cached = source.getCachedPage(index);
    if (cached != null) {
      return RoundedImage(
        imageBytes: cached,
        height: height,
        cacheHeight: cacheHeight,
      );
    }
    return FutureBuilder(
      future: source.getPageBytes(index),
      builder: (context, data) {
        if (data.connectionState == ConnectionState.done && data.hasData) {
          return RoundedImage(
            imageBytes: data.data,
            height: height,
            cacheHeight: cacheHeight,
          );
        }
        return RoundedImage(
          height: height,
          placeholder: Center(child: LoadingWidget()),
        );
      },
    );
  }

  void _onScaleChangedEvent(
    PhotoViewScaleState scale,
    ValueNotifier<bool> visible,
  ) {
    AppLogger.debug('Scale changed: $scale');
    visible.value = (scale == PhotoViewScaleState.initial);
  }

  Widget _buildViewerWidget(
    ValueNotifier<int> selectedIndex,
    ValueNotifier<bool> visible,
  ) {
    final index = source.pageCount == 0
        ? 0
        : selectedIndex.value.clamp(0, source.pageCount - 1);
    final streamingProvider = source.mainImageProvider(index);
    final viewer = streamingProvider != null
        ? PhotoView(
            scaleStateChangedCallback: (scale) {
              _onScaleChangedEvent(scale, visible);
            },
            imageProvider: streamingProvider,
          )
        : FutureBuilder(
            future: source.getPageBytes(index),
            builder: (context, data) {
              return data.connectionState == ConnectionState.done &&
                      data.hasData
                  ? PhotoView(
                      scaleStateChangedCallback: (scale) {
                        _onScaleChangedEvent(scale, visible);
                      },
                      imageProvider: MemoryImage(data.data!),
                    )
                  : Center(child: LoadingWidget());
            },
          );

    return Stack(
      alignment: AlignmentGeometry.topCenter,
      children: [
        viewer,
        Positioned(
          top: 40,
          child: IgnorePointer(
            ignoring: true,
            child: ControllableAutoHideWidget(
              key: _widgetKeyPage,
              delay: Duration(seconds: 3),
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.all(Radius.circular(12)),
                  color: Colors.black87,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(10.0),
                  child: Text(
                    '${index + 1} / ${source.pageCount}',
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

  Widget _buildImagesListWidget(
    ValueNotifier<int> selectedIndex,
    double height,
    double width,
  ) {
    return ListView.separated(
      scrollDirection: Axis.horizontal,
      controller: _controller,
      padding: EdgeInsets.symmetric(horizontal: width),
      itemBuilder: (BuildContext context, int index) {
        return GestureDetector(
          onTap: () {
            selectedIndex.value = index;
            _widgetKeyPage.currentState?.show();
          },
          child: _buildPageThumbnail(context, index, height),
        );
      },
      separatorBuilder: (BuildContext context, int index) {
        return SizedBox(width: 8);
      },
      itemCount: source.pageCount,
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

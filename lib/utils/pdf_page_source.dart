import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'page_source.dart';
import 'pdfium_bindings.dart';

/// Resolves the bundled PDFium shared library next to the running executable.
///
/// `PDFIUM_DLL_PATH` environment variable or `--dart-define=PDFIUM_DLL_PATH`
/// can override it for custom deployments.
String resolvePdfiumDllPath() {
  final override = Platform.environment['PDFIUM_DLL_PATH'] ??
      const String.fromEnvironment('PDFIUM_DLL_PATH');
  if (override.isNotEmpty) return override;

  final exeDir = p.dirname(Platform.resolvedExecutable);
  final candidates = <String>[
    if (Platform.isWindows) ...[
      p.join(exeDir, 'pdfium.dll'),
      p.join(Directory.current.path, 'pdfium.dll'),
    ],
    if (Platform.isLinux) ...[
      p.join(exeDir, 'lib', 'libpdfium.so'),
      p.join(exeDir, 'libpdfium.so'),
      'libpdfium.so',
    ],
    if (Platform.isMacOS) ...[
      p.normalize(p.join(exeDir, '..', 'Frameworks', 'libpdfium.dylib')),
      p.join(exeDir, 'libpdfium.dylib'),
      'libpdfium.dylib',
    ],
  ];
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) return candidate;
  }
  throw FileSystemException(
    'PDFium native library not found. Place pdfium.dll / libpdfium.so / '
    'libpdfium.dylib next to the executable, or set PDFIUM_DLL_PATH.',
    exeDir,
  );
}

/// Renders PDF pages to PNG inside a background isolate.
///
/// PDFium requires FPDF_InitLibrary and all document/page operations to happen
/// on the same isolate, so the native handle never crosses an isolate boundary.
class PdfPageSource extends MangaPageSource {
  PdfPageSource(
    this.pdfPath, {
    this.dpi = 72.0,
    this.pngLevel = 3,
    this.maxCachedPages = 32,
  }) : _cacheKeyPrefix = sha256.convert(utf8.encode(pdfPath)).toString();

  final String pdfPath;
  final double dpi;
  final int pngLevel;
  final int maxCachedPages;
  final String _cacheKeyPrefix;

  int _pageCount = 0;
  bool _initialized = false;
  bool _disposed = false;
  int _nextRequestId = 0;

  final LinkedHashMap<int, Uint8List> _imageCache = LinkedHashMap();
  final Map<int, Future<Uint8List>> _pendingPages = {};
  final Map<int, Completer<Object?>> _pendingRequests = {};
  final Completer<SendPort> _workerPort = Completer<SendPort>();
  late final ReceivePort _responsePort;
  late final StreamSubscription<dynamic> _responseSubscription;
  Isolate? _isolate;

  /// Opens the PDF in the worker and returns its page count.
  Future<int> initialize() async {
    if (!File(pdfPath).existsSync()) {
      throw FileSystemException('PDF file not found', pdfPath);
    }
    final dllPath = resolvePdfiumDllPath();
    _responsePort = ReceivePort();
    _responseSubscription = _responsePort.listen(_handleWorkerMessage);

    try {
      _isolate = await Isolate.spawn(
        _pdfImageWorker,
        _responsePort.sendPort,
        onError: _responsePort.sendPort,
        onExit: _responsePort.sendPort,
      );
      _pageCount = await _request<int>('initialize', [
        pdfPath,
        dllPath,
        dpi,
        pngLevel,
      ]);
      _initialized = true;
      return _pageCount;
    } catch (_) {
      dispose();
      rethrow;
    }
  }

  /// Writes a cover PNG for ObjectBox recent-list display and returns its path.
  Future<String> writeCoverPng() async {
    final dir = await getApplicationSupportDirectory();
    final coverDir = Directory(p.join(dir.path, 'pdf_covers'));
    if (!coverDir.existsSync()) {
      await coverDir.create(recursive: true);
    }
    final coverPath = p.join(coverDir.path, '$_cacheKeyPrefix.png');
    final cover = File(coverPath);
    if (!cover.existsSync()) {
      await cover.writeAsBytes(await getPageBytes(0));
    }
    return cover.path;
  }

  @override
  int get pageCount => _pageCount;

  bool get isInitialized => _initialized;

  @override
  Uint8List? getCachedPage(int index) {
    final image = _imageCache.remove(index);
    if (image != null) {
      _imageCache[index] = image;
    }
    return image;
  }

  @override
  Future<Uint8List> getPageBytes(int index) {
    if (index < 0 || index >= _pageCount) {
      return Future.error(RangeError.value(
        index,
        null,
        'PDF page index out of range (0..$_pageCount)',
      ));
    }
    final cached = getCachedPage(index);
    if (cached != null) return Future.value(cached);

    return _pendingPages.putIfAbsent(index, () async {
      try {
        final transferable = await _request<TransferableTypedData>(
          'renderPage',
          index,
        );
        final bytes = transferable.materialize().asUint8List();
        _cachePage(index, bytes);
        return bytes;
      } finally {
        _pendingPages.remove(index);
      }
    });
  }

  void _cachePage(int index, Uint8List bytes) {
    _imageCache.remove(index);
    _imageCache[index] = bytes;
    while (_imageCache.length > maxCachedPages) {
      _imageCache.remove(_imageCache.keys.first);
    }
  }

  Future<T> _request<T>(String operation, [Object? payload]) async {
    final workerPort = await _workerPort.future;
    if (_disposed) {
      throw StateError('PDF page source was disposed');
    }
    final requestId = _nextRequestId++;
    final completer = Completer<Object?>();
    _pendingRequests[requestId] = completer;
    workerPort.send([requestId, operation, payload]);
    return await completer.future as T;
  }

  void _handleWorkerMessage(dynamic message) {
    if (message is SendPort) {
      if (!_workerPort.isCompleted) _workerPort.complete(message);
      return;
    }

    if (message is List && message.isNotEmpty && message.first is int) {
      final requestId = message.first as int;
      final completer = _pendingRequests.remove(requestId);
      if (completer == null) return;
      if (message.length >= 3 && message[1] == true) {
        completer.complete(message[2]);
      } else {
        final error = message.length > 2
            ? message[2].toString()
            : 'PDFium worker returned an invalid response';
        completer.completeError(StateError(error));
      }
      return;
    }

    if (_disposed) return;
    final error = message is List && message.isNotEmpty
        ? StateError('PDFium worker failed: ${message.first}')
        : StateError('PDFium worker exited unexpectedly');
    if (!_workerPort.isCompleted) _workerPort.completeError(error);
    for (final request in _pendingRequests.values) {
      request.completeError(error);
    }
    _pendingRequests.clear();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final request in _pendingRequests.values) {
      request.completeError(StateError('PDF page source was disposed'));
    }
    _pendingRequests.clear();
    _imageCache.clear();
    // Ask the worker to release PDFium handles before exiting; if it has not
    // connected yet, terminate immediately.
    if (_workerPort.isCompleted) {
      _workerPort.future.then(
        (port) {
          try {
            port.send(['dispose']);
          } catch (_) {}
        },
        onError: (_) {},
      );
    } else {
      _isolate?.kill(priority: Isolate.immediate);
      if (!_workerPort.isCompleted) {
        _workerPort.completeError(StateError('PDF page source was disposed'));
      }
    }
    _responsePort.close();
    unawaited(_responseSubscription.cancel());
  }
}

void _pdfImageWorker(SendPort responsePort) {
  final commandPort = ReceivePort();
  responsePort.send(commandPort.sendPort);

  PdfiumBindings? bindings;
  _PdfiumDocument? document;

  commandPort.listen((dynamic message) {
    if (message is! List || message.isEmpty) return;
    if (message.first == 'dispose') {
      document?.close();
      document = null;
      if (bindings != null) {
        bindings!.destroyLibrary();
        bindings = null;
      }
      commandPort.close();
      return;
    }
    if (message.length < 2 || message.first is! int) return;

    final requestId = message.first as int;
    try {
      final operation = message[1] as String;
      switch (operation) {
        case 'initialize':
          final args = message[2] as List;
          final docPath = args[0] as String;
          final dllPath = args[1] as String;
          final dpi = args[2] as double;
          final pngLevel = args[3] as int;
          final runtime = PdfiumBindings(ffi.DynamicLibrary.open(dllPath));
          runtime.initLibrary();
          bindings = runtime;
          document = _PdfiumDocument.open(runtime, docPath, dpi, pngLevel);
          responsePort.send([requestId, true, document!.pageCount]);
          break;
        case 'renderPage':
          final pageIndex = message[2] as int;
          if (document == null) {
            throw StateError('PDF document is not initialized');
          }
          final png = document!.renderPng(pageIndex);
          responsePort.send([
            requestId,
            true,
            TransferableTypedData.fromList([png]),
          ]);
          break;
        default:
          throw StateError('Unknown PDFium worker operation: $operation');
      }
    } catch (error, stackTrace) {
      responsePort.send([requestId, false, '$error\n$stackTrace']);
    }
  });
}

class _PdfiumDocument {
  _PdfiumDocument._(this._bindings, this._doc, this._dpi, this._pngLevel);

  final PdfiumBindings _bindings;
  final ffi.Pointer<ffi.Void> _doc;
  final double _dpi;
  final int _pngLevel;
  bool _closed = false;

  late final int pageCount = _bindings.getPageCount(_doc);

  static _PdfiumDocument open(
    PdfiumBindings bindings,
    String path,
    double dpi,
    int pngLevel,
  ) {
    final doc = bindings.loadDocument(path);
    if (doc == ffi.nullptr) {
      throw StateError(
        'Failed to open PDF ($path), FPDF_GetLastError=${bindings.getLastError()}',
      );
    }
    return _PdfiumDocument._(bindings, doc, dpi, pngLevel);
  }

  Uint8List renderPng(int index) {
    if (_closed) throw StateError('PDF document already closed');
    final b = _bindings;
    final page = b.loadPage(_doc, index);
    if (page == ffi.nullptr) {
      throw StateError('Failed to load PDF page $index');
    }
    ffi.Pointer<ffi.Void>? bitmap;
    try {
      final factor = _dpi / 72.0;
      final w = (b.getPageWidthF(page) * factor).round().clamp(1, 8192);
      final h = (b.getPageHeightF(page) * factor).round().clamp(1, 8192);
      bitmap = b.bitmapCreate(w, h, 0);
      if (bitmap == ffi.nullptr) throw StateError('FPDFBitmap_Create failed');
      b.bitmapFillRect(bitmap, 0xFFFFFFFF);
      b.renderPageBitmap(bitmap, page, w, h, 0, 0);

      final stride = b.bitmapGetStride(bitmap);
      final buffer = b.bitmapGetBuffer(bitmap);
      final rgb = Uint8List(w * h * 3);
      for (var y = 0; y < h; y++) {
        var src = y * stride;
        var dst = y * w * 3;
        for (var x = 0; x < w; x++, src += 4, dst += 3) {
          // PDFium BGRx -> RGB
          rgb[dst] = buffer[src + 2];
          rgb[dst + 1] = buffer[src + 1];
          rgb[dst + 2] = buffer[src];
        }
      }
      final image = img.Image.fromBytes(
        width: w,
        height: h,
        bytes: rgb.buffer,
        order: img.ChannelOrder.rgb,
      );
      return img.encodePng(image, level: _pngLevel);
    } finally {
      if (bitmap != null) b.bitmapDestroy(bitmap);
      b.closePage(page);
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _bindings.closeDocument(_doc);
  }
}

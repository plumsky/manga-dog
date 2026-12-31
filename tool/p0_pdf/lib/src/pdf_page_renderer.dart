import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'pdfium_bindings.dart';

class PdfRenderedPage {
  PdfRenderedPage({
    required this.width,
    required this.height,
    required this.rgbBytes,
    required this.pngBytes,
    required this.renderMs,
    required this.encodeMs,
  });

  final int width;
  final int height;
  final Uint8List rgbBytes;
  final Uint8List pngBytes;
  final int renderMs;
  final int encodeMs;
}

/// Owns the PDFium library handle. Call [dispose] once at process shutdown.
class PdfiumRuntime {
  PdfiumRuntime(this.dllPath) {
    final file = File(dllPath);
    final path = file.existsSync() && file.statSync().type == FileSystemEntityType.directory
        ? '${file.path}${Platform.pathSeparator}pdfium.dll'
        : dllPath;
    if (!File(path).existsSync()) {
      throw FileSystemException('PDFium DLL not found', path);
    }
    bindings = PdfiumBindings(ffi.DynamicLibrary.open(path));
    bindings.initLibrary();
  }

  final String dllPath;
  late final PdfiumBindings bindings;
  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    bindings.destroyLibrary();
  }
}

class PdfDocument {
  PdfDocument._(this._runtime, this._doc, this.pageCount);

  final PdfiumRuntime _runtime;
  final ffi.Pointer<ffi.Void> _doc;
  final int pageCount;
  bool _closed = false;

  static PdfDocument open(PdfiumRuntime runtime, String pdfPath,
      {String password = ''}) {
    final doc = runtime.bindings.loadDocument(pdfPath, password: password);
    if (doc == ffi.nullptr) {
      throw StateError(
          'Failed to open PDF ($pdfPath), FPDF_GetLastError=${runtime.bindings.getLastError()}');
    }
    return PdfDocument._(runtime, doc, runtime.bindings.getPageCount(doc));
  }

  (double width, double height) pageSize(int index) {
    final page = _runtime.bindings.loadPage(_doc, index);
    if (page == ffi.nullptr) {
      throw StateError('Failed to load page $index');
    }
    try {
      return (
        _runtime.bindings.getPageWidthF(page),
        _runtime.bindings.getPageHeightF(page)
      );
    } finally {
      _runtime.bindings.closePage(page);
    }
  }

  PdfRenderedPage renderPage(
    int index, {
    double scale = 1.0,
    double dpi = 72.0,
    int rotate = 0,
    int flags = 0,
    int pngLevel = 6,
  }) {
    if (_closed) throw StateError('PDF document already closed');
    final b = _runtime.bindings;
    final page = b.loadPage(_doc, index);
    if (page == ffi.nullptr) {
      throw StateError('Failed to load page $index');
    }
    ffi.Pointer<ffi.Void>? bitmap;
    try {
      final factor = scale == 1.0 ? dpi / 72.0 : scale;
      final pw = b.getPageWidthF(page);
      final ph = b.getPageHeightF(page);
      final w = (pw * factor).round().clamp(1, 8192);
      final h = (ph * factor).round().clamp(1, 8192);
      final sw = rotate % 180 == 90 ? h : w;
      final sh = rotate % 180 == 90 ? w : h;

      final t0 = DateTime.now().millisecondsSinceEpoch;
      bitmap = b.bitmapCreate(sw, sh, 0);
      if (bitmap == ffi.nullptr) throw StateError('FPDFBitmap_Create failed');
      b.bitmapFillRect(bitmap, 0xFFFFFFFF); // ARGB white
      b.renderPageBitmap(bitmap, page, sw, sh, rotate, flags);

      final stride = b.bitmapGetStride(bitmap);
      final buffer = b.bitmapGetBuffer(bitmap);
      final rgb = Uint8List(sw * sh * 3);
      for (var y = 0; y < sh; y++) {
        var src = y * stride;
        var dst = y * sw * 3;
        for (var x = 0; x < sw; x++, src += 4, dst += 3) {
          // PDFium BGRx -> RGB
          rgb[dst] = buffer[src + 2];
          rgb[dst + 1] = buffer[src + 1];
          rgb[dst + 2] = buffer[src];
        }
      }
      final t1 = DateTime.now().millisecondsSinceEpoch;

      final image = img.Image.fromBytes(
        width: sw,
        height: sh,
        bytes: rgb.buffer,
        order: img.ChannelOrder.rgb,
      );
      final png = img.encodePng(image, level: pngLevel);
      final t2 = DateTime.now().millisecondsSinceEpoch;

      return PdfRenderedPage(
        width: sw,
        height: sh,
        rgbBytes: rgb,
        pngBytes: png,
        renderMs: t1 - t0,
        encodeMs: t2 - t1,
      );
    } finally {
      if (bitmap != null) b.bitmapDestroy(bitmap);
      b.closePage(page);
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _runtime.bindings.closeDocument(_doc);
  }
}

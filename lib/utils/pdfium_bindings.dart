import 'dart:ffi' as ffi;
import 'package:ffi/ffi.dart';

/// Minimal PDFium C API bindings (fpdfview.h, chromium/8244 ABI).
///
/// Windows x64 uses a single calling convention so `__stdcall` exports are
/// callable via default lookupFunction; x86 Windows would need a stdCall thunk.
class PdfiumBindings {
  PdfiumBindings(this.lib) {
    initLibrary = lib.lookupFunction<ffi.Void Function(), void Function()>(
      'FPDF_InitLibrary',
    );
    destroyLibrary = lib.lookupFunction<ffi.Void Function(), void Function()>(
      'FPDF_DestroyLibrary',
    );
    loadDocumentNative = lib.lookupFunction<
        ffi.Pointer<ffi.Void> Function(
            ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Char>),
        ffi.Pointer<ffi.Void> Function(
            ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Char>)>(
      'FPDF_LoadDocument',
    );
    closeDocumentNative = lib.lookupFunction<
        ffi.Void Function(ffi.Pointer<ffi.Void>),
        void Function(ffi.Pointer<ffi.Void>)>('FPDF_CloseDocument');
    getLastError = lib.lookupFunction<ffi.UnsignedLong Function(), int Function()>(
      'FPDF_GetLastError',
    );
    getPageCountNative = lib.lookupFunction<
        ffi.Int32 Function(ffi.Pointer<ffi.Void>),
        int Function(ffi.Pointer<ffi.Void>)>('FPDF_GetPageCount');
    loadPageNative = lib.lookupFunction<
        ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>, ffi.Int32),
        ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>, int)>(
      'FPDF_LoadPage',
    );
    closePageNative = lib.lookupFunction<
        ffi.Void Function(ffi.Pointer<ffi.Void>),
        void Function(ffi.Pointer<ffi.Void>)>('FPDF_ClosePage');
    getPageWidthFNative = lib.lookupFunction<
        ffi.Float Function(ffi.Pointer<ffi.Void>),
        double Function(ffi.Pointer<ffi.Void>)>('FPDF_GetPageWidthF');
    getPageHeightFNative = lib.lookupFunction<
        ffi.Float Function(ffi.Pointer<ffi.Void>),
        double Function(ffi.Pointer<ffi.Void>)>('FPDF_GetPageHeightF');
    bitmapCreateNative = lib.lookupFunction<
        ffi.Pointer<ffi.Void> Function(ffi.Int32, ffi.Int32, ffi.Int32),
        ffi.Pointer<ffi.Void> Function(int, int, int)>('FPDFBitmap_Create');
    bitmapFillRectNative = lib.lookupFunction<
        ffi.Void Function(
            ffi.Pointer<ffi.Void>,
            ffi.Int32,
            ffi.Int32,
            ffi.Int32,
            ffi.Int32,
            ffi.Uint32),
        void Function(ffi.Pointer<ffi.Void>, int, int, int, int, int)>(
      'FPDFBitmap_FillRect',
    );
    renderPageBitmapNative = lib.lookupFunction<
        ffi.Void Function(
            ffi.Pointer<ffi.Void>,
            ffi.Pointer<ffi.Void>,
            ffi.Int32,
            ffi.Int32,
            ffi.Int32,
            ffi.Int32,
            ffi.Int32,
            ffi.Int32),
        void Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>, int, int, int,
            int, int, int)>('FPDF_RenderPageBitmap');
    bitmapGetBufferNative = lib.lookupFunction<
        ffi.Pointer<ffi.Uint8> Function(ffi.Pointer<ffi.Void>),
        ffi.Pointer<ffi.Uint8> Function(ffi.Pointer<ffi.Void>)>(
      'FPDFBitmap_GetBuffer',
    );
    bitmapGetStrideNative = lib.lookupFunction<
        ffi.Int32 Function(ffi.Pointer<ffi.Void>),
        int Function(ffi.Pointer<ffi.Void>)>('FPDFBitmap_GetStride');
    bitmapDestroyNative = lib.lookupFunction<
        ffi.Void Function(ffi.Pointer<ffi.Void>),
        void Function(ffi.Pointer<ffi.Void>)>('FPDFBitmap_Destroy');
  }

  final ffi.DynamicLibrary lib;
  late final void Function() initLibrary;
  late final void Function() destroyLibrary;
  late final ffi.Pointer<ffi.Void> Function(
      ffi.Pointer<ffi.Char>, ffi.Pointer<ffi.Char>) loadDocumentNative;
  late final void Function(ffi.Pointer<ffi.Void>) closeDocumentNative;
  late final int Function() getLastError;
  late final int Function(ffi.Pointer<ffi.Void>) getPageCountNative;
  late final ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>, int)
      loadPageNative;
  late final void Function(ffi.Pointer<ffi.Void>) closePageNative;
  late final double Function(ffi.Pointer<ffi.Void>) getPageWidthFNative;
  late final double Function(ffi.Pointer<ffi.Void>) getPageHeightFNative;
  late final ffi.Pointer<ffi.Void> Function(int, int, int) bitmapCreateNative;
  late final void Function(ffi.Pointer<ffi.Void>, int, int, int, int, int)
      bitmapFillRectNative;
  late final void Function(ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>, int, int,
      int, int, int, int) renderPageBitmapNative;
  late final ffi.Pointer<ffi.Uint8> Function(ffi.Pointer<ffi.Void>)
      bitmapGetBufferNative;
  late final int Function(ffi.Pointer<ffi.Void>) bitmapGetStrideNative;
  late final void Function(ffi.Pointer<ffi.Void>) bitmapDestroyNative;

  static const int fpdfAnnot = 0x01;
  static const int fpdfLcdText = 0x02;
  static const int fpdfNoNativeText = 0x08;
  static const int fpdfNoCatch = 0x4000;

  ffi.Pointer<ffi.Void> loadDocument(String path, {String password = ''}) {
    final pPath = path.toNativeUtf8();
    final pPwd = password.toNativeUtf8();
    try {
      return loadDocumentNative(pPath.cast<ffi.Char>(), pPwd.cast<ffi.Char>());
    } finally {
      calloc.free(pPath);
      calloc.free(pPwd);
    }
  }

  void closeDocument(ffi.Pointer<ffi.Void> doc) => closeDocumentNative(doc);
  int getPageCount(ffi.Pointer<ffi.Void> doc) => getPageCountNative(doc);
  ffi.Pointer<ffi.Void> loadPage(ffi.Pointer<ffi.Void> doc, int index) =>
      loadPageNative(doc, index);
  void closePage(ffi.Pointer<ffi.Void> page) => closePageNative(page);
  double getPageWidthF(ffi.Pointer<ffi.Void> page) =>
      getPageWidthFNative(page);
  double getPageHeightF(ffi.Pointer<ffi.Void> page) =>
      getPageHeightFNative(page);

  ffi.Pointer<ffi.Void> bitmapCreate(int w, int h, int alpha) =>
      bitmapCreateNative(w, h, alpha);
  void bitmapFillRect(ffi.Pointer<ffi.Void> bmp, int color) =>
      bitmapFillRectNative(bmp, 0, 0, 0, 0, color);
  void renderPageBitmap(ffi.Pointer<ffi.Void> bmp, ffi.Pointer<ffi.Void> page,
          int w, int h, int rotate, int flags) =>
      renderPageBitmapNative(bmp, page, 0, 0, w, h, rotate, flags);
  ffi.Pointer<ffi.Uint8> bitmapGetBuffer(ffi.Pointer<ffi.Void> bmp) =>
      bitmapGetBufferNative(bmp);
  int bitmapGetStride(ffi.Pointer<ffi.Void> bmp) =>
      bitmapGetStrideNative(bmp);
  void bitmapDestroy(ffi.Pointer<ffi.Void> bmp) =>
      bitmapDestroyNative(bmp);
}

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/painting.dart' show FileImage, ImageProvider;

import 'zip_image_cache_manager.dart';

/// Unified source of pages for the reader (local directory, archive or PDF).
///
/// The main viewer uses [mainImageProvider] when available (streamed file
/// access for directory sources), otherwise falls back to [getPageBytes].
/// Thumbnails and the main viewer share [getCachedPage] / [getPageBytes].
abstract class MangaPageSource {
  int get pageCount;

  /// Streaming provider for sources whose pages are plain files.
  ImageProvider? mainImageProvider(int index) => null;

  /// Returns a cached page without triggering rendering/IO, if present.
  Uint8List? getCachedPage(int index);

  /// Returns PNG/image bytes for page [index].
  Future<Uint8List> getPageBytes(int index);

  void dispose();
}

class DirectoryPageSource extends MangaPageSource {
  DirectoryPageSource(this.imagePaths);

  final List<String> imagePaths;

  @override
  int get pageCount => imagePaths.length;

  @override
  ImageProvider mainImageProvider(int index) =>
      FileImage(File(imagePaths[index]));

  @override
  Uint8List? getCachedPage(int index) => null;

  @override
  Future<Uint8List> getPageBytes(int index) =>
      File(imagePaths[index]).readAsBytes();

  @override
  void dispose() {}
}

class ArchivePageSource extends MangaPageSource {
  ArchivePageSource(ZipImageCacheManager zip)
      : _zip = zip,
        _names = zip.getImageFileNames();

  final ZipImageCacheManager _zip;
  final List<String> _names;

  @override
  int get pageCount => _names.length;

  @override
  Uint8List? getCachedPage(int index) => _zip.getCachedImage(_names[index]);

  @override
  Future<Uint8List> getPageBytes(int index) async =>
      (await _zip.getImageData(_names[index]))!;

  @override
  void dispose() => _zip.dispose();
}

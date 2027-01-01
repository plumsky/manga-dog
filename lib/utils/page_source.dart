import 'dart:collection';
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

  /// Warms the cache for [index] in the background without showing a spinner.
  void prefetch(int index) {
    getPageBytes(index).ignore();
  }

  void dispose();
}

class DirectoryPageSource extends MangaPageSource {
  DirectoryPageSource(this.imagePaths, {this.maxCachedPages = 24});

  final List<String> imagePaths;
  final int maxCachedPages;

  final LinkedHashMap<int, Uint8List> _imageCache = LinkedHashMap();
  final LinkedHashMap<int, ImageProvider> _providerCache = LinkedHashMap();

  @override
  int get pageCount => imagePaths.length;

  @override
  ImageProvider mainImageProvider(int index) {
    final cached = _providerCache.remove(index);
    if (cached != null) {
      _providerCache[index] = cached;
      return cached;
    }
    final provider = FileImage(File(imagePaths[index]));
    _providerCache[index] = provider;
    while (_providerCache.length > maxCachedPages) {
      _providerCache.remove(_providerCache.keys.first);
    }
    return provider;
  }

  @override
  Uint8List? getCachedPage(int index) {
    final bytes = _imageCache.remove(index);
    if (bytes != null) {
      _imageCache[index] = bytes;
    }
    return bytes;
  }

  @override
  Future<Uint8List> getPageBytes(int index) async {
    final cached = getCachedPage(index);
    if (cached != null) return cached;
    final bytes = await File(imagePaths[index]).readAsBytes();
    _imageCache.remove(index);
    _imageCache[index] = bytes;
    while (_imageCache.length > maxCachedPages) {
      _imageCache.remove(_imageCache.keys.first);
    }
    return bytes;
  }

  @override
  void dispose() {
    _imageCache.clear();
    _providerCache.clear();
  }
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

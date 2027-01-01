import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app_logger.dart';

class ZipImageCacheManager {
  static const defaultMaxCachedImages = 32;

  final String zipPath;
  final int maxCachedImages;
  final LinkedHashMap<String, Uint8List> _imageCache = LinkedHashMap();
  final Map<String, Future<Uint8List>> _pendingImages = {};
  final Map<int, Completer<Object?>> _pendingRequests = {};
  final Completer<SendPort> _workerPort = Completer<SendPort>();
  late final ReceivePort _responsePort;
  late final StreamSubscription<dynamic> _responseSubscription;
  late List<String> _imageFileNames;
  Isolate? _isolate;
  int _nextRequestId = 0;
  bool _disposed = false;

  ZipImageCacheManager(this.zipPath, {this.maxCachedImages = defaultMaxCachedImages});

  Future<void> initialize() async {
    final bytes = await File(zipPath).readAsBytes();
    _responsePort = ReceivePort();
    _responseSubscription = _responsePort.listen(_handleWorkerMessage);

    try {
      _isolate = await Isolate.spawn(
        _zipImageWorker,
        _responsePort.sendPort,
        onError: _responsePort.sendPort,
        onExit: _responsePort.sendPort,
      );
      _imageFileNames = await _request<List<String>>(
        'initialize',
        TransferableTypedData.fromList([bytes]),
      );
    } catch (_) {
      dispose();
      rethrow;
    }
  }

  Future<Uint8List?> getImageData(String fileName) {
    final cachedImage = _getCachedImage(fileName);
    if (cachedImage != null) {
      return Future.value(cachedImage);
    }

    return _pendingImages.putIfAbsent(fileName, () async {
      try {
        final transferableData = await _request<TransferableTypedData>(
          'getImageData',
          fileName,
        );
        final imageData = transferableData.materialize().asUint8List();
        _cacheImage(fileName, imageData);
        return imageData;
      } finally {
        _pendingImages.remove(fileName);
      }
    });
  }

  List<String> getImageFileNames() => _imageFileNames;

  /// Persists [pageName]'s image as a cover thumbnail on disk so that the home
  /// screen's recent-read list can load it with FileImage.
  Future<String?> writeCoverPng(String pageName) async {
    try {
      final bytes = await getImageData(pageName);
      if (bytes == null || bytes.isEmpty) return null;

      final dir = await getApplicationSupportDirectory();
      final coverDir = Directory(p.join(dir.path, 'zip_covers'));
      if (!coverDir.existsSync()) {
        await coverDir.create(recursive: true);
      }
      final key = sha256.convert(utf8.encode(zipPath)).toString();
      final coverPath = p.join(coverDir.path, '$key.png');
      final cover = File(coverPath);
      if (!cover.existsSync()) {
        await cover.writeAsBytes(bytes);
      }
      return cover.path;
    } catch (error, stackTrace) {
      AppLogger.error(
        'Failed to write ZIP cover for $zipPath',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  Uint8List? getCachedImage(String path) => _getCachedImage(path);

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final request in _pendingRequests.values) {
      request.completeError(StateError('ZIP image manager was disposed'));
    }
    _pendingRequests.clear();
    _isolate?.kill(priority: Isolate.immediate);
    _responsePort.close();
    unawaited(_responseSubscription.cancel());
  }

  Uint8List? _getCachedImage(String path) {
    final image = _imageCache.remove(path);
    if (image != null) {
      _imageCache[path] = image;
    }
    return image;
  }

  void _cacheImage(String path, Uint8List image) {
    _imageCache.remove(path);
    _imageCache[path] = image;
    if (_imageCache.length > maxCachedImages) {
      _imageCache.remove(_imageCache.keys.first);
    }
  }

  Future<T> _request<T>(String operation, [Object? payload]) async {
    final workerPort = await _workerPort.future;
    if (_disposed) {
      throw StateError('ZIP image manager was disposed');
    }

    final requestId = _nextRequestId++;
    final completer = Completer<Object?>();
    _pendingRequests[requestId] = completer;
    workerPort.send([requestId, operation, payload]);
    return await completer.future as T;
  }

  void _handleWorkerMessage(dynamic message) {
    if (message is SendPort) {
      if (!_workerPort.isCompleted) {
        _workerPort.complete(message);
      }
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
            : 'ZIP image worker returned an invalid response';
        completer.completeError(StateError(error));
      }
      return;
    }

    if (_disposed) return;
    final error = message is List && message.isNotEmpty
        ? StateError('ZIP image worker failed: ${message.first}')
        : StateError('ZIP image worker exited unexpectedly');
    if (!_workerPort.isCompleted) {
      _workerPort.completeError(error);
    }
    for (final request in _pendingRequests.values) {
      request.completeError(error);
    }
    _pendingRequests.clear();
  }
}

void _zipImageWorker(SendPort responsePort) {
  final commandPort = ReceivePort();
  responsePort.send(commandPort.sendPort);

  Map<String, ArchiveFile> files = {};
  commandPort.listen((dynamic message) {
    if (message is! List || message.length < 2 || message.first is! int) {
      return;
    }

    final requestId = message.first as int;
    try {
      final operation = message[1] as String;
      switch (operation) {
        case 'initialize':
          final bytes = (message[2] as TransferableTypedData)
              .materialize()
              .asUint8List();
          final archive = ZipDecoder().decodeBytes(bytes);
          files = {
            for (final file in archive.files)
              if (!file.isDirectory) file.name: file,
          };
          final imageFileNames = files.keys.where(_isImageFile).toList();
          responsePort.send([requestId, true, imageFileNames]);
          break;
        case 'getImageData':
          final fileName = message[2] as String;
          final file = files[fileName];
          if (file == null) {
            throw StateError('File not found in zip: $fileName');
          }

          final output = OutputMemoryStream(size: file.size);
          file.decompress(output);
          final imageData = output.getBytes();
          responsePort.send([
            requestId,
            true,
            TransferableTypedData.fromList([imageData]),
          ]);
          break;
        default:
          throw StateError('Unknown ZIP image worker operation: $operation');
      }
    } catch (error, stackTrace) {
      responsePort.send([requestId, false, '$error\n$stackTrace']);
    }
  });
}

bool _isImageFile(String fileName) {
  final lowerName = fileName.toLowerCase();
  return lowerName.endsWith('.png') ||
      lowerName.endsWith('.jpg') ||
      lowerName.endsWith('.jpeg') ||
      lowerName.endsWith('.gif') ||
      lowerName.endsWith('.bmp') ||
      lowerName.endsWith('.webp');
}

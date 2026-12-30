import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:manga_dog/utils/zip_image_cache_manager.dart';

void main() {
  test(
    'reads ZIP image data in a worker and caches concurrent requests',
    () async {
      final directory = await Directory.systemTemp.createTemp();
      addTearDown(() => directory.delete(recursive: true));

      final zipBytes = ZipEncoder().encodeBytes(
        Archive()
          ..addFile(ArchiveFile.bytes('pages/cover.PNG', [1, 2, 3]))
          ..addFile(ArchiveFile.bytes('notes.txt', [4, 5, 6])),
      );
      final zipFile = File(
        '${directory.path}${Platform.pathSeparator}pages.zip',
      );
      await zipFile.writeAsBytes(zipBytes);

      final manager = ZipImageCacheManager(zipFile.path);
      addTearDown(manager.dispose);
      await manager.initialize();

      expect(manager.getImageFileNames(), ['pages/cover.PNG']);

      final images = await Future.wait([
        manager.getImageData('pages/cover.PNG'),
        manager.getImageData('pages/cover.PNG'),
      ]);

      expect(images[0], [1, 2, 3]);
      expect(images[1], same(images[0]));
      expect(manager.getCachedImage('pages/cover.PNG'), same(images[0]));
    },
  );
}

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:manga_dog/utils/app_logger.dart';
import 'package:manga_dog/utils/files_sort_helper.dart';
import 'package:manga_dog/utils/page_source.dart';
import 'package:manga_dog/utils/pdf_page_source.dart';
import 'package:manga_dog/utils/reader_shortcuts.dart';
import 'package:manga_dog/utils/zip_image_cache_manager.dart';
import 'package:manga_dog/widgets/loading_widget.dart';
import 'package:manga_dog/widgets/reflected_widget.dart';

import '../generated/l10n.dart';
import '../providers/objectbox_database.dart';
import '../utils/file_system_utils.dart';
import '../widgets/rounded_image.dart';
import 'settings_pages.dart';
import 'show_pictures.dart';

class HomePages extends ConsumerWidget {
  const HomePages({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final databaseAsync = ref.watch(objectBoxDatabaseProvider);

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: Text('Manga dog', style: TextStyle(color: Colors.white)),
        backgroundColor: Colors.transparent,
        centerTitle: true,
        actions: [
          if (isDesktopPlatform(defaultTargetPlatform))
            IconButton(
              icon: const Icon(Icons.settings, color: Colors.white),
              tooltip: '快捷键设置',
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const SettingsPages(),
                  ),
                );
              },
            ),
        ],
      ),
      body: Column(
        children: [
          _buildTopActions(context, ref),
          SizedBox(height: 20),
          Expanded(
            child: databaseAsync.when(
              loading: () =>
                  Center(child: LoadingWidget(width: 300, height: 300)),
              error: (error, stack) => Center(
                child: Text(
                  'init data failed: $error',
                  style: TextStyle(color: Colors.red),
                ),
              ),
              data: (_) => _buildRecentAndLibrarySection(context, ref),
            ),
          ),
        ],
      ),
    );
  }

  Row _buildTopActions(BuildContext context, WidgetRef ref) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceAround,
      children: [
        Spacer(),
        Expanded(
          child: TextField(
            style: TextStyle(color: Colors.white),
            decoration: InputDecoration(
              labelText: S.current.what_to_do,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.all(Radius.circular(20)),
              ),
            ),
            onSubmitted: (value) async {
              final type = await FileSystemUtils.getPathType(value);
              if (!context.mounted) {
                return;
              }
              switch (type) {
                case FileSystemEntityType.directory:
                  _openPathToRead(context, ref, path: value);
                  break;
                case FileSystemEntityType.file:
                  _openFileToRead(context, ref, filePath: value);
                  break;
                default:
                  AppLogger.warning('Invalid path: $value');
                  break;
              }
            },
          ),
        ),
        IconButton(
          onPressed: () {
            _openFileToRead(context, ref);
          },
          icon: Icon(Icons.file_open, color: Colors.white),
        ),
        IconButton(
          onPressed: () {
            _openPathToRead(context, ref);
          },
          icon: Icon(Icons.drive_file_move_rounded, color: Colors.white),
        ),
        Spacer(),
      ],
    );
  }

  Widget _buildRecentAndLibrarySection(BuildContext context, WidgetRef ref) {
    final recentMangasAsync = ref.watch(recentManagerProvider);
    final statsAsync = ref.watch(databaseStatsProvider);

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(8.0),
            child: statsAsync.when(
              loading: () => Text(
                '⏰ ${S.current.recent_read} (...)',
                style: TextStyle(color: Colors.white),
              ),
              error: (error, stack) => Text(
                '⏰ ${S.current.recent_read} (error)',
                style: TextStyle(color: Colors.white),
              ),
              data: (stats) => Text(
                '⏰ ${S.current.recent_read} (${stats.mangaCount})',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ),
          SizedBox(height: 20),
          recentMangasAsync.when(
            data: (recentMangas) => SizedBox(
              height: 120,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemBuilder: (context, index) {
                  final manga = recentMangas[index];
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () =>
                        _openRecentManga(context, ref, manga.folderPath),
                    child: ReflectedWidget(
                      child: RoundedImage(
                        imageFile: File(manga.coverPath ?? ''),
                        width: 100 * 0.7,
                        height: 100 * 0.7,
                      ),
                    ),
                  );
                },
                separatorBuilder: (context, index) => SizedBox(width: 10),
                itemCount: recentMangas.length,
              ),
            ),
            error: (error, stack) =>
                Text('error', style: TextStyle(color: Colors.red)),
            loading: () => Center(child: LoadingWidget()),
          ),
        ],
      ),
    );
  }

  Future<void> _openRecentManga(
    BuildContext context,
    WidgetRef ref,
    String? path,
  ) async {
    if (path == null || path.isEmpty) {
      AppLogger.warning('Recent manga has no source path');
      return;
    }

    if (await Directory(path).exists()) {
      if (context.mounted) {
        await _openPathToRead(context, ref, path: path);
      }
      return;
    }

    if (await File(path).exists()) {
      if (context.mounted) {
        await _openFileToRead(context, ref, filePath: path);
      }
      return;
    }

    AppLogger.warning('Recent manga path does not exist: $path');
  }

  /// Picks an archive or PDF (or uses [filePath]) and routes by extension.
  Future<void> _openFileToRead(
    BuildContext context,
    WidgetRef ref, {
    String? filePath,
  }) async {
    String? resultPath = filePath;
    if (resultPath == null) {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: [
          'zip',
          'tgz',
          'tbz',
          'tar',
          'gz',
          'gzip',
          'bz2',
          'bzip2',
          'pdf',
        ],
      );
      resultPath = result?.paths.first;
    }
    if (resultPath == null || resultPath.isEmpty) {
      AppLogger.warning('File picking canceled');
      return;
    }
    if (!context.mounted) {
      return;
    }

    if (p.extension(resultPath).toLowerCase() == '.pdf') {
      await _openPdfToRead(context, ref, filePath: resultPath);
    } else {
      await _openArchiveToRead(context, ref, filePath: resultPath);
    }
  }

  Future<void> _openPdfToRead(
    BuildContext context,
    WidgetRef ref, {
    required String filePath,
  }) async {
    final source = PdfPageSource(filePath);
    try {
      final pageCount = await source.initialize();
      if (pageCount <= 0) {
        throw StateError('PDF contains no pages');
      }
      final coverPath = await source.writeCoverPng();
      final db = await ref.read(objectBoxDatabaseProvider.future);
      await db.addOrUpdateMangaByPath(
        path: filePath,
        title: p.basenameWithoutExtension(filePath),
        totalPages: pageCount,
        coverPath: coverPath,
      );
      _refreshRecentReads(ref);

      if (!context.mounted) {
        source.dispose();
        return;
      }
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => ShowPictures(source: source),
        ),
      );
    } catch (error, stackTrace) {
      source.dispose();
      AppLogger.error(
        'Failed to open PDF: $filePath',
        error: error,
        stackTrace: stackTrace,
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to open PDF: $error')),
        );
      }
    }
  }

  Future<void> _openArchiveToRead(
    BuildContext context,
    WidgetRef ref, {
    required String filePath,
  }) async {
    final zip = ZipImageCacheManager(filePath);
    await zip.initialize();
    final imagePaths = zip.getImageFileNames();
    final sortedFs = FilesSortHelper.sortFilesByName(imagePaths);

    final db = await ref.read(objectBoxDatabaseProvider.future);
    final title = p.basenameWithoutExtension(filePath);
    final coverPath = sortedFs.isEmpty
        ? ''
        : await zip.writeCoverPng(sortedFs.first);
    await db.addOrUpdateMangaByPath(
      path: filePath,
      title: title,
      totalPages: sortedFs.length,
      coverPath: coverPath,
    );
    _refreshRecentReads(ref);

    if (!context.mounted) {
      zip.dispose();
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ShowPictures(source: ArchivePageSource(zip)),
      ),
    );
  }

  Future<void> _openPathToRead(
    BuildContext context,
    WidgetRef ref, {
    String? path,
  }) async {
    final result = path ?? await FilePicker.platform.getDirectoryPath();
    if (result == null) {
      // User canceled the picker
      AppLogger.warning('Path picking canceled');
      return;
    }

    final files = await FileSystemUtils.getFilesInDirectory(result);
    final sortedFs = FilesSortHelper.sortFiles(
      files.whereType<File>().toList(),
    );

    final title = result.split(Platform.pathSeparator).last;
    final db = await ref.read(objectBoxDatabaseProvider.future);
    await db.addOrUpdateMangaByPath(
      path: result,
      title: title,
      totalPages: sortedFs.length,
      coverPath: sortedFs.isNotEmpty ? sortedFs.first.path : '',
    );
    _refreshRecentReads(ref);

    if (!context.mounted) {
      return;
    }

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => ShowPictures(
          source: DirectoryPageSource(sortedFs.map((e) => e.path).toList()),
        ),
      ),
    );
  }

  /// Invalidates cached recent-read providers after a manga is opened so that
  /// returning from the reader shows the newly recorded entry and updated count.
  void _refreshRecentReads(WidgetRef ref) {
    ref.invalidate(recentManagerProvider);
    ref.invalidate(databaseStatsProvider);
  }
}

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:p0_pdf/src/pdf_page_renderer.dart';

void main(List<String> args) {
  final opt = _parseArgs(args);
  final root = 'D:/projects/manga-dog';
  final pdfPath = opt['pdf'] ?? '$root/build/p0_pdf/manga_4p.pdf';
  final dllPath = opt['dll'] ?? '$root/build/p0_pdf/pdfium/pdfium.dll';
  final outDir = opt['out'] ?? '$root/build/p0_pdf/results/default';
  final dpi = double.parse(opt['dpi'] ?? '72');
  final scale = opt.containsKey('scale') ? double.parse(opt['scale']!) : 1.0;
  final flags = int.parse(opt['flags'] ?? '0');
  final pngLevel = int.parse(opt['png-level'] ?? '6');
  final compareDir = opt['compare-dir'];
  final limit = int.tryParse(opt['limit'] ?? '');
  final cacheSize = int.tryParse(opt['cache'] ?? '');
  Directory(outDir).createSync(recursive: true);

  final tDll0 = DateTime.now().millisecondsSinceEpoch;
  final runtime = PdfiumRuntime(dllPath);
  final tDll1 = DateTime.now().millisecondsSinceEpoch;

  final tOpen0 = DateTime.now().millisecondsSinceEpoch;
  final doc = PdfDocument.open(runtime, pdfPath);
  final tOpen1 = DateTime.now().millisecondsSinceEpoch;

  print('=== PDFium P0 benchmark ===');
  print('pdf        : $pdfPath (${File(pdfPath).lengthSync()} bytes)');
  print('dll        : $dllPath (${File(dllPath).lengthSync()} bytes)');
  print('params     : dpi=$dpi scale=$scale flags=$flags pngLevel=$pngLevel');
  print('init       : ${tDll1 - tDll0} ms (DLL open + FPDF_InitLibrary)');
  print('open       : ${tOpen1 - tOpen0} ms (FPDF_LoadDocument)');
  print('pageCount  : ${doc.pageCount}');
  print('rss start  : ${ProcessInfo.currentRss ~/ 1024} KiB');
  final (pw, ph) = doc.pageSize(0);
  print('page0 size : ${pw.toStringAsFixed(1)} x ${ph.toStringAsFixed(1)} pt');

  final count = limit == null
      ? doc.pageCount
      : min(limit, doc.pageCount);
  final renderMs = <int>[];
  final encodeMs = <int>[];
  final pngSizes = <int>[];
  var peakRss = ProcessInfo.currentRss;
  final mobileAvg = <double>[];
  final mobileMax = <int>[];

  final refFiles = compareDir == null
      ? <File>[]
      : Directory(compareDir)
          .listSync()
          .whereType<File>()
          .where((f) => f.path.toLowerCase().endsWith('.png'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

  final cache = <int, Uint8List>{};
  for (var i = 0; i < count; i++) {
    final page = doc.renderPage(i, dpi: dpi, scale: scale, flags: flags,
        pngLevel: pngLevel);
    renderMs.add(page.renderMs);
    encodeMs.add(page.encodeMs);
    pngSizes.add(page.pngBytes.length);
    File('$outDir/page_${i.toString().padLeft(3, '0')}.png')
        .writeAsBytesSync(page.pngBytes);
    peakRss = max(peakRss, ProcessInfo.currentRss);

    var quality = '';
    if (i < refFiles.length) {
      final ref = img.decodePng(refFiles[i].readAsBytesSync())!;
      final mae = _compare(ref, page.rgbBytes, page.width, page.height,
          mobileAvg, mobileMax);
      quality = ' MAE=${mae.toStringAsFixed(3)}';
    }

    print('page $i (${i + 1}/$count): ${page.width}x${page.height} '
        'render=${page.renderMs}ms encode=${page.encodeMs}ms '
        'png=${(page.pngBytes.length / 1024).toStringAsFixed(1)}KiB '
        'rss=${ProcessInfo.currentRss ~/ 1024}KiB$quality');

    if (cacheSize != null && cacheSize > 0) {
      cache[i] = page.pngBytes;
      while (cache.length > cacheSize) cache.remove(cache.keys.first);
    }
  }

  print('--- summary ---');
  print('avg render : ${_avg(renderMs).toStringAsFixed(1)} ms');
  print('avg encode : ${_avg(encodeMs).toStringAsFixed(1)} ms');
  print('avg total  : ${(_avg(renderMs) + _avg(encodeMs)).toStringAsFixed(1)} ms/page');
  print('min/max ren: ${renderMs.reduce(min)} / ${renderMs.reduce(max)} ms');
  print('total png  : ${(pngSizes.reduce((a, b) => a + b) / 1024).toStringAsFixed(1)} KiB');
  print('peak rss   : ${peakRss ~/ 1024} KiB');
  if (mobileAvg.isNotEmpty) {
    print('pixel diff : MAE=${_avg(mobileAvg).toStringAsFixed(3)} '
        'max=${mobileMax.reduce(max)} (vs golden PNG)');
  }

  doc.close();
  runtime.dispose();
}

double _avg(Iterable<num> values) =>
    values.isEmpty ? 0 : values.fold<num>(0, (a, b) => a + b) / values.length;

double _compare(img.Image ref, Uint8List rgb, int w, int h,
    List<double> avgOut, List<int> maxOut) {
  if (ref.width != w || ref.height != h) return -1;
  final refRgb = (ref.convert(format: img.Format.uint8, numChannels: 3).data!
          as img.ImageDataUint8)
      .data;
  var total = 0.0;
  var maxDiff = 0;
  final count = w * h * 3;
  for (var i = 0; i < count && i < refRgb.length; i++) {
    final d = (refRgb[i] - rgb[i]).abs();
    total += d;
    if (d > maxDiff) maxDiff = d;
  }
  final mae = total / count;
  avgOut.add(mae);
  maxOut.add(maxDiff);
  return mae;
}

Map<String, String> _parseArgs(List<String> args) {
  final map = <String, String>{};
  for (var i = 0; i < args.length; i++) {
    if (args[i].startsWith('--')) {
      final key = args[i].substring(2);
      if (i + 1 < args.length && !args[i + 1].startsWith('--')) {
        map[key] = args[++i];
      } else {
        map[key] = 'true';
      }
    }
  }
  return map;
}

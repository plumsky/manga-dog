import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math';

import 'package:image/image.dart' as img;
import 'package:p0_ocr/src/onnx/recognition_model.dart';

Future<void> main(List<String> args) async {
  ffiPreload(args);
  final models = args[0];
  final imagePath = args[1];
  final x0 = int.parse(args[2]);
  final y0 = int.parse(args[3]);
  final x1 = int.parse(args[4]);
  final y1 = int.parse(args[5]);
  final outDir = args[6];

  final rec = RecognitionModel();
  await rec.load('$models/ch_PP-OCRv5_rec_mobile.onnx',
      await File('$models/ppocrv5_dict.txt').readAsLines());

  final src = img.decodeImage(await File(imagePath).readAsBytes())!;
  final crop = img.copyCrop(src, x: x0, y: y0, width: x1 - x0, height: y1 - y0);
  img.encodePngFile('$outDir/debug_vertical_crop.png', crop);

  final h = crop.height;
  final w = crop.width;
  final ink = List<int>.filled(h, 0);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final p = crop.getPixel(x, y);
      final lum = 0.299 * p.r.toDouble() + 0.587 * p.g.toDouble() + 0.114 * p.b.toDouble();
      if (lum < 150) ink[y]++;
    }
  }
  stdout.writeln('crop=${w}x${h} inkMax=${ink.reduce(max)}');
  stdout.writeln('profile: ${ink.join(',')}');

  // 打印不同阈值下的段
  for (final minInk in [1, 2, 3]) {
    final segments = <List<int>>[];
    var start = -1;
    for (var y = 0; y <= h; y++) {
      final active = y < h && ink[y] >= minInk;
      if (active && start < 0) start = y;
      if (!active && start >= 0) {
        if (y - start >= 8) segments.add([start, y]);
        start = -1;
      }
    }
    stdout.writeln('minInk=$minInk segments=${segments.length}: $segments');
    if (minInk != 2) continue;
    for (var i = 0; i < segments.length; i++) {
      final (y0, y1) = (segments[i][0], segments[i][1]);
      final sub = img.copyCrop(crop, x: 0, y: y0, width: w, height: y1 - y0);
      img.encodePngFile('$outDir/debug_char_$i.png', sub);
      final (t, c) = rec.recognize(sub, paddingRatio: 0.12);
      stdout.writeln('  char[$i] y=$y0..$y1 -> "$t" conf=${c.toStringAsFixed(3)}');
    }
    // 整块直接识别（对照）
    final (t0, c0) = rec.recognize(crop);
    stdout.writeln('whole direct: "$t0" conf=${c0.toStringAsFixed(3)}');
    // 顺时针旋转 90° 后识别（对照）
    for (final angle in [90, -90]) {
      final rot = img.copyRotate(crop, angle: angle);
      final (tr, cr) = rec.recognize(rot);
      stdout.writeln('rot $angle: "$tr" conf=${cr.toStringAsFixed(3)}');
    }
  }
  rec.dispose();
}

void ffiPreload(List<String> args) {
  final p = Platform.environment['ORT_DLL_PATH'];
  if (p != null && p.isNotEmpty) {
    ffi.DynamicLibrary.open(p);
  }
}

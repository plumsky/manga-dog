import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

/// 统计每个识别裁剪框的规则网点周期得分，用于设计自适应去网点触发阈值。
double _ac5(List<double> series) {
  final mean = series.reduce((a, b) => a + b) / series.length;
  var num = 0.0, den = 0.0;
  for (final v in series) {
    den += (v - mean) * (v - mean);
  }
  for (var i = 0; i + 5 < series.length; i++) {
    num += (series[i] - mean) * (series[i + 5] - mean);
  }
  return den == 0 ? 0 : num / den;
}

void main(List<String> args) {
  final dir = args.isNotEmpty
      ? args[0]
      : 'D:/projects/manga-dog/build/p0_ocr/results/ds_none/crops';
  final files = Directory(dir)
      .listSync()
      .whereType<File>()
      .where((f) => p.extension(f.path) == '.png')
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  stdout.writeln('crop                           size        dark   gray   acRow5 acCol5  score');
  for (final f in files) {
    final im = img.decodeImage(f.readAsBytesSync())!;
    final w = im.width, h = im.height;
    final lum = Float32List(w * h);
    var dark = 0, gray = 0;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final c = im.getPixel(x, y);
        final v = 0.299 * c.r.toDouble() +
            0.587 * c.g.toDouble() +
            0.114 * c.b.toDouble();
        lum[y * w + x] = v;
        if (v < 48) dark++;
        if (v >= 55 && v <= 95) gray++;
      }
    }
    final rowSeries = List<double>.generate(h, (y) {
      var s = 0;
      for (var x = 0; x < w; x++) {
        if (lum[y * w + x] < 48) s++;
      }
      return s / w;
    });
    final colSeries = List<double>.generate(w, (x) {
      var s = 0;
      for (var y = 0; y < h; y++) {
        if (lum[y * w + x] < 48) s++;
      }
      return s / h;
    });
    final ar = _ac5(rowSeries);
    final ac = _ac5(colSeries);
    final score = (ar + ac) / 2;
    stdout.writeln(
        '${p.basenameWithoutExtension(f.path).padRight(28)} '
        '${"$w x $h".padRight(11)} '
        '${(dark / (w * h)).toStringAsFixed(3)}  '
        '${(gray / (w * h)).toStringAsFixed(3)}  '
        '${ar.toStringAsFixed(3)}  ${ac.toStringAsFixed(3)}  '
        '${score.toStringAsFixed(3)}');
  }
}

import 'dart:io';
import 'dart:math';

import 'package:image/image.dart' as img;

/// 分析网点遮挡气泡的灰度/周期/连通域特征，为去网点参数提供依据。
void main(List<String> args) {
  final path = args.isNotEmpty
      ? args[0]
      : 'D:/projects/manga-dog/build/p0_ocr/manga_golden/pages/04_tone.png';
  final src = img.decodeImage(File(path).readAsBytesSync())!;
  // 04_tone text1 气泡（含密集网点与「雲が厚いね。」）
  final crop = img.copyCrop(src, x: 526, y: 129, width: 201, height: 157);
  final w = crop.width;
  final h = crop.height;
  final lum = List.generate(
    h,
    (y) => List.generate(
      w,
      (x) {
        final c = crop.getPixel(x, y);
        return 0.299 * c.r.toDouble() + 0.587 * c.g.toDouble() + 0.114 * c.b.toDouble();
      },
    ),
  );

  // 灰度直方图
  final bins = List<int>.filled(20, 0);
  for (final row in lum) {
    for (final v in row) {
      bins[min(19, (v / 5).floor())]++;
    }
  }
  final thresh = args.length > 1 ? double.parse(args[1]) : 48;
  stdout.writeln('SIZE $w x $h THRESH $thresh');
  stdout.writeln('HIST5 ${bins.join(',')}');

  // 扫描文字所在水平带（气泡中心）的像素，避免椭圆边框干扰
  final y0 = 45, y1 = 110, x0 = 20, x1 = 185;
  final band = List.generate(
    y1 - y0,
    (i) => lum[y0 + i].sublist(x0, x1),
  );
  final bh = band.length;
  final bw = band[0].length;

  // 二值化（阈值 128）后统计每行/每列黑像素比例，观察网点周期
  final dark = List.generate(
    bh,
    (y) => List.generate(bw, (x) => band[y][x] < thresh ? 1 : 0),
  );
  stdout.writeln(
      'DARK_RATIO ${(dark.expand((e) => e).reduce((a, b) => a + b) / (bh * bw)).toStringAsFixed(3)}');

  // 行/列自相关，找周期峰值
  for (final axis in ['row', 'col']) {
    final series = <double>[];
    if (axis == 'row') {
      for (var y = 0; y < bh; y++) {
        series.add(dark[y].reduce((a, b) => a + b) / bw);
      }
    } else {
      for (var x = 0; x < bw; x++) {
        var s = 0;
        for (var y = 0; y < bh; y++) s += dark[y][x];
        series.add(s / bh);
      }
    }
    final mean = series.reduce((a, b) => a + b) / series.length;
    final centered = series.map((v) => v - mean).toList();
    final denom = centered.map((v) => v * v).reduce((a, b) => a + b);
    final ac = <String>[];
    for (var lag = 1; lag <= 16; lag++) {
      var num = 0.0;
      for (var i = 0; i + lag < centered.length; i++) {
        num += centered[i] * centered[i + lag];
      }
      ac.add('$lag:${denom == 0 ? 0 : (num / denom).toStringAsFixed(2)}');
    }
    stdout.writeln('AUTOCORR_$axis ${ac.join(' ')}');
  }

  // 连通域面积分布（4 邻域，阈值 128）
  final visited = List.generate(bh, (_) => List<bool>.filled(bw, false));
  final areas = <int>[];
  for (var y = 0; y < bh; y++) {
    for (var x = 0; x < bw; x++) {
      if (dark[y][x] == 0 || visited[y][x]) continue;
      var area = 0;
      final queue = <List<int>>[[x, y]];
      visited[y][x] = true;
      while (queue.isNotEmpty) {
        final p = queue.removeLast();
        area++;
        for (final d in [
          [1, 0],
          [-1, 0],
          [0, 1],
          [0, -1],
        ]) {
          final nx = p[0] + d[0], ny = p[1] + d[1];
          if (nx >= 0 && nx < bw && ny >= 0 && ny < bh &&
              dark[ny][nx] == 1 && !visited[ny][nx]) {
            visited[ny][nx] = true;
            queue.add([nx, ny]);
          }
        }
      }
      areas.add(area);
    }
  }
  areas.sort();
  final buckets = <int>[0, 0, 0, 0, 0, 0];
  for (final a in areas) {
    if (a <= 3) buckets[0]++;
    else if (a <= 8) buckets[1]++;
    else if (a <= 20) buckets[2]++;
    else if (a <= 50) buckets[3]++;
    else if (a <= 200) buckets[4]++;
    else buckets[5]++;
  }
  stdout.writeln('CC_COUNT ${areas.length}');
  stdout.writeln('CC_BUCKETS <=3,<=8,<=20,<=50,<=200,>200 = ${buckets.join(',')}');
  stdout.writeln('CC_TOP ${areas.reversed.take(20).join(',')}');
}

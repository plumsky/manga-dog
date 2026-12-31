import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// 漫画网点（halftone）去噪预处理。
///
/// 04_tone 的量化特征：网点为规则 5px 周期点阵，单点连通域面积 4~8px，
/// 文字笔画面积通常 > 30px。去网点应在原始分辨率的裁剪框上执行，
/// 若先缩放到识别模型的 48px 高，5px 点阵会产生混叠而无法分离。
class Descreen {
  /// 自动估计规则网点周期（lag 3..9 中行/列自相关均值最大的 lag），
  /// 返回 (score, darkRatio, period)。
  /// 04_tone 网点框测得 score≈0.69 / dark≈0.31 / period=5，
  /// 干净气泡框 score<=0.32 / dark<=0.23。
  static (double score, double darkRatio, int period) screentoneMetrics(
    img.Image src, {
    double binarize = 48,
  }) {
    final w = src.width;
    final h = src.height;
    if (w < 12 || h < 12) return (0, 0, 5);
    final lum = Float32List(w * h);
    var dark = 0;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final c = src.getPixel(x, y);
        final v = 0.299 * c.r.toDouble() +
            0.587 * c.g.toDouble() +
            0.114 * c.b.toDouble();
        lum[y * w + x] = v;
        if (v < binarize) dark++;
      }
    }
    final row = List<double>.generate(h, (y) {
      var s = 0;
      for (var x = 0; x < w; x++) {
        if (lum[y * w + x] < binarize) s++;
      }
      return s / w;
    });
    final col = List<double>.generate(w, (x) {
      var s = 0;
      for (var y = 0; y < h; y++) {
        if (lum[y * w + x] < binarize) s++;
      }
      return s / h;
    });
    var bestScore = 0.0;
    var bestLag = 5;
    for (var lag = 3; lag <= 9; lag++) {
      final s = (_acAtLag(row, lag) + _acAtLag(col, lag)) / 2;
      if (s > bestScore) {
        bestScore = s;
        bestLag = lag;
      }
    }
    return (bestScore, dark / (w * h), bestLag);
  }

  static double _acAtLag(List<double> series, int lag) {
    final mean = series.reduce((a, b) => a + b) / series.length;
    var num = 0.0;
    var den = 0.0;
    for (final v in series) {
      den += (v - mean) * (v - mean);
    }
    for (var i = 0; i + lag < series.length; i++) {
      num += (series[i] - mean) * (series[i + lag] - mean);
    }
    return den == 0 ? 0 : num / den;
  }

  /// 自适应去网点：仅当框内存在规则网点时执行 [filter]（'auto2d' 按估计周期自动选核），
  /// 避免对干净页细笔画造成损伤。
  static (img.Image image, bool triggered, double score, double dark) autoApply(
    img.Image src, {
    String filter = 'auto2d',
    double scoreThreshold = 0.60,
    double darkThreshold = 0.25,
    double binarize = 48,
    int minArea = 12,
  }) {
    final (score, dark, period) = screentoneMetrics(src, binarize: binarize);
    final triggered = score >= scoreThreshold && dark >= darkThreshold;
    if (!triggered) return (src, false, score, dark);
    final actualFilter = filter == 'auto2d'
        ? 'median2d${(period.isOdd ? period : period + 1).clamp(3, 7)}'
        : filter;
    return (
      apply(src, actualFilter, binarize: binarize, minArea: minArea),
      true,
      score,
      dark
    );
  }

  /// 支持的策略：
  /// - none: 不做处理
  /// - median1d5: 水平 + 垂直 5 点中值（匹配 5px 网点周期）
  /// - median2d5: 5x5 二维中值
  /// - cc: 二值化后删除面积 <= [minArea] 的连通域
  /// - median1d5_cc: 先 1D 中值，再做小连通域清理
  /// - median1d5_soft: 1D 中值，仅将孤立小点置白、保留其余灰度
  /// - local_bg: 局部背景估计归一化（抑制慢变灰度）后 1D 中值
  static img.Image apply(
    img.Image src,
    String mode, {
    double binarize = 48,
    int minArea = 12,
  }) {
    if (mode == 'none' || mode.isEmpty) return src;

    final w = src.width;
    final h = src.height;
    final lum = Float32List(w * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final c = src.getPixel(x, y);
        lum[y * w + x] = 0.299 * c.r.toDouble() +
            0.587 * c.g.toDouble() +
            0.114 * c.b.toDouble();
      }
    }

    Float32List out = lum;
    if (mode.contains('median1d')) {
      var k = int.tryParse(RegExp(r'median1d(\d+)').firstMatch(mode)?[1] ?? '') ?? 5;
      if (k.isEven) k++;
      k = k.clamp(3, 7);
      out = _median1d(out, w, h, k);
      out = _median1dTranspose(out, w, h, k);
    } else if (mode.contains('median2d')) {
      var k = int.tryParse(RegExp(r'median2d(\d+)').firstMatch(mode)?[1] ?? '') ?? 5;
      if (k.isEven) k++;
      k = k.clamp(3, 7);
      out = _median2d(lum, w, h, k);
    } else if (mode == 'local_bg') {
      out = _localBgNormalize(lum, w, h, 15);
      out = _median1d(out, w, h, 5);
      out = _median1dTranspose(out, w, h, 5);
    }

    if (mode.endsWith('_cc')) {
      out = _removeSmallComponents(out, w, h, binarize, minArea);
    } else if (mode.endsWith('_soft')) {
      out = _softRemoveSmallComponents(out, w, h, binarize, minArea);
    } else if (mode == 'cc') {
      out = _removeSmallComponents(lum, w, h, binarize, minArea);
    }

    final dst = img.Image(width: w, height: h, numChannels: 3);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final v = out[y * w + x].round().clamp(0, 255);
        dst.setPixel(x, y, img.ColorRgb8(v, v, v));
      }
    }
    return dst;
  }

  /// 水平方向 1D 中值滤波，边界复制。
  static Float32List _median1d(Float32List src, int w, int h, int k) {
    final half = k ~/ 2;
    final out = Float32List(w * h);
    final win = List<double>.filled(k, 0);
    for (var y = 0; y < h; y++) {
      final base = y * w;
      for (var x = 0; x < w; x++) {
        for (var i = 0; i < k; i++) {
          final xx = (x - half + i).clamp(0, w - 1);
          win[i] = src[base + xx];
        }
        win.sort();
        out[base + x] = win[half];
      }
    }
    return out;
  }

  /// 垂直方向 1D 中值滤波（按列扫描，无需转置数据）。
  static Float32List _median1dTranspose(Float32List src, int w, int h, int k) {
    final half = k ~/ 2;
    final out = Float32List(w * h);
    final win = List<double>.filled(k, 0);
    for (var x = 0; x < w; x++) {
      for (var y = 0; y < h; y++) {
        for (var i = 0; i < k; i++) {
          final yy = (y - half + i).clamp(0, h - 1);
          win[i] = src[yy * w + x];
        }
        win.sort();
        out[y * w + x] = win[half];
      }
    }
    return out;
  }

  /// 二维方形中值滤波。
  static Float32List _median2d(Float32List src, int w, int h, int k) {
    final half = k ~/ 2;
    final count = k * k;
    final out = Float32List(w * h);
    final win = List<double>.filled(count, 0);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        var n = 0;
        for (var dy = -half; dy <= half; dy++) {
          final yy = (y + dy).clamp(0, h - 1);
          for (var dx = -half; dx <= half; dx++) {
            final xx = (x + dx).clamp(0, w - 1);
            win[n++] = src[yy * w + xx];
          }
        }
        win.sort();
        out[y * w + x] = win[count ~/ 2];
      }
    }
    return out;
  }

  /// 用盒式均值估计局部背景，做 lum/bg 归一化（亮背景 -> 255，暗笔画 -> 0）。
  static Float32List _localBgNormalize(
      Float32List src, int w, int h, int radius) {
    // 积分图加速盒式均值
    final integral = Float64List((w + 1) * (h + 1));
    for (var y = 0; y < h; y++) {
      var rowSum = 0.0;
      for (var x = 0; x < w; x++) {
        rowSum += src[y * w + x];
        integral[(y + 1) * (w + 1) + x + 1] =
            integral[y * (w + 1) + x + 1] + rowSum;
      }
    }
    double boxMean(int x0, int y0, int x1, int y1) {
      x0 = x0.clamp(0, w - 1);
      y0 = y0.clamp(0, h - 1);
      x1 = x1.clamp(0, w - 1);
      y1 = y1.clamp(0, h - 1);
      final s = integral[(y1 + 1) * (w + 1) + x1 + 1] -
          integral[y0 * (w + 1) + x1 + 1] -
          integral[(y1 + 1) * (w + 1) + x0] +
          integral[y0 * (w + 1) + x0];
      return s / ((x1 - x0 + 1) * (y1 - y0 + 1));
    }

    final out = Float32List(w * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final bg = max(30.0, boxMean(x - radius, y - radius, x + radius, y + radius));
        out[y * w + x] = (src[y * w + x] / bg * 180).clamp(0, 255);
      }
    }
    return out;
  }

  /// 二值化后删除小连通域（设为白 255），返回二值图。
  static Float32List _removeSmallComponents(
      Float32List src, int w, int h, double thresh, int minArea) {
    final dark = Uint8List(w * h);
    for (var i = 0; i < w * h; i++) {
      dark[i] = src[i] < thresh ? 1 : 0;
    }
    final visited = Uint8List(w * h);
    final stack = <int>[];
    for (var i = 0; i < w * h; i++) {
      if (dark[i] == 0 || visited[i] == 1) continue;
      stack.clear();
      stack.add(i);
      visited[i] = 1;
      final component = <int>[];
      while (stack.isNotEmpty) {
        final p = stack.removeLast();
        component.add(p);
        final x = p % w;
        final y = p ~/ w;
        if (x > 0 && dark[p - 1] == 1 && visited[p - 1] == 0) {
          visited[p - 1] = 1;
          stack.add(p - 1);
        }
        if (x + 1 < w && dark[p + 1] == 1 && visited[p + 1] == 0) {
          visited[p + 1] = 1;
          stack.add(p + 1);
        }
        if (y > 0 && dark[p - w] == 1 && visited[p - w] == 0) {
          visited[p - w] = 1;
          stack.add(p - w);
        }
        if (y + 1 < h && dark[p + w] == 1 && visited[p + w] == 0) {
          visited[p + w] = 1;
          stack.add(p + w);
        }
      }
      if (component.length <= minArea) {
        for (final p in component) {
          dark[p] = 0;
        }
      }
    }
    final out = Float32List(w * h);
    for (var i = 0; i < w * h; i++) {
      out[i] = dark[i] == 1 ? 0 : 255;
    }
    return out;
  }

  /// 软清理：仅把小连通域置白，其余保留灰度（避免二值化造成的笔画硬化）。
  static Float32List _softRemoveSmallComponents(
      Float32List src, int w, int h, double thresh, int minArea) {
    final dark = Uint8List(w * h);
    for (var i = 0; i < w * h; i++) {
      dark[i] = src[i] < thresh ? 1 : 0;
    }
    final visited = Uint8List(w * h);
    final stack = <int>[];
    final out = Float32List.fromList(src);
    for (var i = 0; i < w * h; i++) {
      if (dark[i] == 0 || visited[i] == 1) continue;
      stack.clear();
      stack.add(i);
      visited[i] = 1;
      final component = <int>[];
      while (stack.isNotEmpty) {
        final p = stack.removeLast();
        component.add(p);
        final x = p % w;
        final y = p ~/ w;
        if (x > 0 && dark[p - 1] == 1 && visited[p - 1] == 0) {
          visited[p - 1] = 1;
          stack.add(p - 1);
        }
        if (x + 1 < w && dark[p + 1] == 1 && visited[p + 1] == 0) {
          visited[p + 1] = 1;
          stack.add(p + 1);
        }
        if (y > 0 && dark[p - w] == 1 && visited[p - w] == 0) {
          visited[p - w] = 1;
          stack.add(p - w);
        }
        if (y + 1 < h && dark[p + w] == 1 && visited[p + w] == 0) {
          visited[p + w] = 1;
          stack.add(p + w);
        }
      }
      if (component.length <= minArea) {
        for (final p in component) {
          out[p] = 255;
        }
      }
    }
    return out;
  }
}

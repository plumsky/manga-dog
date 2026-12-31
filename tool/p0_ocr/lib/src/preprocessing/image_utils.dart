import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// 图像处理工具：基于 image 包实现解码、缩放、归一化、通道重排、裁剪
class ImageUtils {
  ImageUtils._();

  /// 将 [Uint8List] 解码为 [img.Image]
  static img.Image? decode(Uint8List bytes) => img.decodeImage(bytes);

  /// 检测预处理：缩放到边长为 32 的倍数，保持比例，输出 CHW Float32
  static PreprocessedImage preprocessDetection(
    img.Image src, {
    int limitSideLen = 736,
    String limitType = 'min',
    List<double> mean = const [0.5, 0.5, 0.5],
    List<double> std = const [0.5, 0.5, 0.5],
    bool allowResize = true,
  }) {
    final h = src.height;
    final w = src.width;

    double ratio;
    if (limitType == 'max') {
      final maxSide = max(h, w);
      ratio = maxSide > limitSideLen ? limitSideLen / maxSide : 1.0;
    } else {
      final minSide = min(h, w);
      ratio = minSide < limitSideLen ? limitSideLen / minSide : 1.0;
    }

    var resizeH = (h * ratio).round();
    var resizeW = (w * ratio).round();

    resizeH = max(32, (resizeH / 32).round() * 32);
    resizeW = max(32, (resizeW / 32).round() * 32);

    final resized = allowResize && (resizeW != w || resizeH != h)
        ? img.copyResize(
            src,
            width: resizeW,
            height: resizeH,
            interpolation: img.Interpolation.cubic,
          )
        : src;

    final normalized = _normalizeAndPermute(resized, mean, std);
    return PreprocessedImage(
      data: normalized,
      width: resizeW,
      height: resizeH,
      originalWidth: w,
      originalHeight: h,
    );
  }

  /// 识别预处理：将文本区域缩放为高 48，宽动态（不超过 [imgW]），输出 CHW Float32
  ///
  /// [imgW] 为最大宽度。由于 PP-OCRv5 识别模型支持动态输入宽度，
  /// 这里按文本行实际宽高比计算宽度，避免长文本行被强行压到 320 而丢失字形。
  ///
  /// [paddingRatio] 控制识别前在文本四周添加的背景边距（相对于源图高/宽的比例）。
  /// 小尺寸文本行（如 80×30）直接贴合边缘缩放到 48 高时，模型容易丢失边缘笔画；
  /// 增加少量背景边距后，字符不再紧贴 tensor 边界，CTC 解码更稳定。
  static PreprocessedImage preprocessRecognition(
    img.Image src, {
    int imgH = 48,
    int imgW = 2048,
    List<double> mean = const [0.5, 0.5, 0.5],
    List<double> std = const [0.5, 0.5, 0.5],
    double paddingRatio = 0.06,
  }) {
    final h = src.height;
    final w = src.width;

    // 对文本行做少量背景填充，避免字符紧贴边缘。
    final padH = (h * paddingRatio).ceil();
    final padW = (w * paddingRatio).ceil();
    final paddedSrc = padH == 0 && padW == 0
        ? src
        : _padImage(src, padW, padH, mean);

    final ratio = paddedSrc.width / paddedSrc.height.toDouble();

    // 识别模型支持动态宽度，按实际宽高比缩放，但不超过最大宽度。
    var resizedW = min(imgW, (imgH * ratio).ceil());
    resizedW = max(1, resizedW);

    final resized = img.copyResize(
      paddedSrc,
      width: resizedW,
      height: imgH,
      interpolation: img.Interpolation.cubic,
    );

    final normalized = _normalizeAndPermute(resized, mean, std);

    return PreprocessedImage(
      data: normalized,
      width: resizedW,
      height: imgH,
      originalWidth: w,
      originalHeight: h,
      effectiveWidth: resizedW,
    );
  }

  /// 对 [src] 四周填充 [padW]/[padH] 个背景像素，填充色为 [mean] 对应的灰度。
  static img.Image _padImage(
    img.Image src,
    int padW,
    int padH,
    List<double> mean,
  ) {
    final w = src.width;
    final h = src.height;
    final padded = img.Image(
      width: w + 2 * padW,
      height: h + 2 * padH,
      numChannels: 3,
    );
    final fillColor = img.ColorRgb8(
      (mean[0] * 255).round(),
      (mean[1] * 255).round(),
      (mean[2] * 255).round(),
    );
    img.fill(padded, color: fillColor);

    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        padded.setPixel(x + padW, y + padH, src.getPixel(x, y));
      }
    }
    return padded;
  }

  /// 对 [img.Image] 做归一化并转为 CHW Float32
  static Float32List _normalizeAndPermute(
    img.Image image,
    List<double> mean,
    List<double> std,
  ) {
    final w = image.width;
    final h = image.height;
    final data = Float32List(3 * h * w);

    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final pixel = image.getPixel(x, y);
        final r = pixel.r / 255.0;
        final g = pixel.g / 255.0;
        final b = pixel.b / 255.0;

        data[(0 * h + y) * w + x] = ((r - mean[0]) / std[0]).toDouble();
        data[(1 * h + y) * w + x] = ((g - mean[1]) / std[1]).toDouble();
        data[(2 * h + y) * w + x] = ((b - mean[2]) / std[2]).toDouble();
      }
    }
    return data;
  }

  /// 透视裁剪：将四边形 [box]（顺时针四个点）矫正为矩形
  static img.Image cropPerspective(
    img.Image src,
    List<Point> box, {
    int targetHeight = 48,
  }) {
    final ordered = _orderPoints(box);
    final topLeft = ordered[0];
    final topRight = ordered[1];
    final bottomRight = ordered[2];
    final bottomLeft = ordered[3];

    final widthA = _distance(bottomRight, bottomLeft);
    final widthB = _distance(topRight, topLeft);
    var outW = max(widthA, widthB).round();

    final heightA = _distance(topRight, bottomRight);
    final heightB = _distance(topLeft, bottomLeft);
    var outH = max(heightA, heightB).round();

    if (outH == 0) outH = 1;
    if (outW == 0) outW = 1;

    // 识别网络要求高度固定，按高度等比缩放宽度
    final scale = targetHeight / outH;
    outH = targetHeight;
    outW = max(1, (outW * scale).round());

    final dst = [
      Point(0, 0),
      Point(outW.toDouble(), 0),
      Point(outW.toDouble(), outH.toDouble()),
      Point(0, outH.toDouble()),
    ];

    return _warpPerspective(src, ordered, dst, outW, outH);
  }

  static List<Point> _orderPoints(List<Point> pts) {
    final sortedX = List<Point>.from(pts)..sort((a, b) => a.x.compareTo(b.x));
    final leftMost = sortedX.sublist(0, 2);
    final rightMost = sortedX.sublist(2, 4);

    leftMost.sort((a, b) => a.y.compareTo(b.y));
    final tl = leftMost[0];
    final bl = leftMost[1];

    rightMost.sort((a, b) => a.y.compareTo(b.y));
    final tr = rightMost[0];
    final br = rightMost[1];

    return [tl, tr, br, bl];
  }

  static double _distance(Point a, Point b) {
    final dx = a.x - b.x;
    final dy = a.y - b.y;
    return sqrt(dx * dx + dy * dy);
  }

  /// 将四边形 [box] 以中心为基准向外扩展，并限制在图像边界内。
  ///
  /// 检测框通常紧贴文本边缘，对于小尺寸文本，1~2 像素的框误差会截断笔画；
  /// 在裁剪透视校正前预留少量边距，可提升识别准确率。
  ///
  /// [ratio] 为外扩比例，[maxPixels] 为外扩像素上限。
  /// 当 [maxPixels] 非空时，实际外扩量取 `比例外扩` 与 `maxPixels` 的较小值，
  /// 避免大图上 5% 比例外扩引入过多相邻文字或背景噪声。
  static List<Point> expandBox(
    List<Point> box,
    double ratio,
    int imageWidth,
    int imageHeight, {
    double? maxPixels,
  }) {
    double cx = 0;
    double cy = 0;
    for (final p in box) {
      cx += p.x;
      cy += p.y;
    }
    cx /= box.length;
    cy /= box.length;

    // 估算框高度，用于在 maxPixels 模式下计算高度相关的上限。
    final heightEstimate = _estimateBoxHeight(box);

    double effectiveRatio = ratio;
    if (maxPixels != null && heightEstimate > 0) {
      final ratioFromMaxPixels = maxPixels / heightEstimate;
      effectiveRatio = min(ratio, ratioFromMaxPixels);
    }

    final maxX = imageWidth.toDouble();
    final maxY = imageHeight.toDouble();
    return box.map((p) {
      final dx = p.x - cx;
      final dy = p.y - cy;
      return Point(
        (cx + dx * (1 + effectiveRatio)).clamp(0, maxX),
        (cy + dy * (1 + effectiveRatio)).clamp(0, maxY),
      );
    }).toList();
  }

  /// 估算四边形 [box] 的短边长度，作为文本行高度参考。
  static double _estimateBoxHeight(List<Point> box) {
    if (box.length != 4) return 0;
    final h1 = _distance(box[0], box[3]);
    final h2 = _distance(box[1], box[2]);
    return min(h1, h2);
  }

  /// 简单透视变换：基于双线性插值
  static img.Image _warpPerspective(
    img.Image src,
    List<Point> srcPts,
    List<Point> dstPts,
    int outW,
    int outH,
  ) {
    // 计算单应性矩阵 H，使得 dst -> src
    final h = _solveHomography(dstPts, srcPts);
    final dst = img.Image(width: outW, height: outH);

    for (int y = 0; y < outH; y++) {
      for (int x = 0; x < outW; x++) {
        // 使用 H 将输出坐标映射回输入坐标
        final denom = h[6] * x + h[7] * y + h[8];
        final srcX = (h[0] * x + h[1] * y + h[2]) / denom;
        final srcY = (h[3] * x + h[4] * y + h[5]) / denom;

        if (srcX >= 0 &&
            srcX < src.width - 1 &&
            srcY >= 0 &&
            srcY < src.height - 1) {
          final pixel = src.getPixelInterpolate(srcX, srcY);
          dst.setPixel(x, y, pixel);
        }
      }
    }
    return dst;
  }

  /// 解 3x3 单应性矩阵（基于 4 对点）
  static List<double> _solveHomography(List<Point> src, List<Point> dst) {
    // 使用 DLT 求解 Ax = 0
    final a = Float64List(8 * 9);
    for (int i = 0; i < 4; i++) {
      final sx = src[i].x;
      final sy = src[i].y;
      final dx = dst[i].x;
      final dy = dst[i].y;
      final row = i * 2;
      a[row * 9 + 0] = sx;
      a[row * 9 + 1] = sy;
      a[row * 9 + 2] = 1;
      a[row * 9 + 6] = -dx * sx;
      a[row * 9 + 7] = -dx * sy;
      a[row * 9 + 8] = -dx;

      a[(row + 1) * 9 + 3] = sx;
      a[(row + 1) * 9 + 4] = sy;
      a[(row + 1) * 9 + 5] = 1;
      a[(row + 1) * 9 + 6] = -dy * sx;
      a[(row + 1) * 9 + 7] = -dy * sy;
      a[(row + 1) * 9 + 8] = -dy;
    }

    // 使用高斯消元求解 8x9 矩阵的零空间
    final h = _nullSpace8x9(a);
    return h;
  }

  static List<double> _nullSpace8x9(Float64List a) {
    // 对 8x9 矩阵做高斯消元到行阶梯，回代得到零空间向量
    for (int col = 0, row = 0; col < 8 && row < 8; col++, row++) {
      // 找主元
      int pivot = row;
      double maxVal = a[row * 9 + col].abs();
      for (int r = row + 1; r < 8; r++) {
        final v = a[r * 9 + col].abs();
        if (v > maxVal) {
          maxVal = v;
          pivot = r;
        }
      }
      if (maxVal < 1e-12) continue;

      // 交换
      if (pivot != row) {
        for (int c = 0; c < 9; c++) {
          final tmp = a[row * 9 + c];
          a[row * 9 + c] = a[pivot * 9 + c];
          a[pivot * 9 + c] = tmp;
        }
      }

      // 归一化并消元
      final pivotVal = a[row * 9 + col];
      for (int c = col; c < 9; c++) {
        a[row * 9 + c] /= pivotVal;
      }
      for (int r = 0; r < 8; r++) {
        if (r == row) continue;
        final factor = a[r * 9 + col];
        if (factor.abs() < 1e-12) continue;
        for (int c = col; c < 9; c++) {
          a[r * 9 + c] -= factor * a[row * 9 + c];
        }
      }
    }

    // 假设前 8 列已化为单位阵（或尽可能），零空间由最后一列决定
    final h = List<double>.filled(9, 0.0);
    for (int r = 0; r < 8; r++) {
      h[r] = -a[r * 9 + 8];
    }
    h[8] = 1.0;
    return h;
  }
}

/// 简单的二维点封装
class Point {
  final double x;
  final double y;

  const Point(this.x, this.y);
}

class PreprocessedImage {
  final Float32List data;
  final int width;
  final int height;
  final int originalWidth;
  final int originalHeight;
  final int? effectiveWidth;

  const PreprocessedImage({
    required this.data,
    required this.width,
    required this.height,
    required this.originalWidth,
    required this.originalHeight,
    this.effectiveWidth,
  });
}

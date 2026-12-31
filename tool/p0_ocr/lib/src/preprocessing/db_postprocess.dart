import 'dart:math';
import 'dart:typed_data';

import 'package:clipper2/clipper2.dart' as clipper;
import 'package:image/image.dart' as img;

import 'image_utils.dart';

/// DBNet 检测后处理（纯 Dart 实现）
class DBPostProcess {
  final double thresh;
  final double boxThresh;
  final int maxCandidates;
  final double unclipRatio;
  final bool useDilation;

  DBPostProcess({
    this.thresh = 0.3,
    this.boxThresh = 0.5,
    this.maxCandidates = 1000,
    this.unclipRatio = 1.6,
    this.useDilation = true,
  });

  /// [pred] 形状为 [1, 1, H, W] 的预测概率图
  /// 返回原图坐标系下的四边形框列表与分数
  (List<List<Point>>, List<double>) process(
    Float32List pred,
    int predH,
    int predW,
    int originalH,
    int originalW,
  ) {
    // 1. 二值化
    var bitmap = List<List<int>>.generate(
      predH,
      (y) => List<int>.generate(
        predW,
        (x) => pred[y * predW + x] >= thresh ? 1 : 0,
      ),
    );

    // 2. 可选膨胀
    if (useDilation) {
      bitmap = _dilate(bitmap);
    }

    // 3. 查找轮廓
    final contours = _findContours(bitmap);

    // 4. 遍历轮廓，生成框
    final boxes = <List<Point>>[];
    final scores = <double>[];
    const minSize = 3.0;
    final count = min(contours.length, maxCandidates);

    for (int i = 0; i < count; i++) {
      final contour = contours[i];
      if (contour.length < 4) continue;

      final (points, sside) = _getMiniBoxes(contour);
      if (sside < minSize) continue;

      final score = _boxScore(pred, predH, predW, points);
      if (score < boxThresh) continue;

      final unclipped = _unclip(points);
      final (box, boxSside) = _getMiniBoxes(unclipped);
      if (boxSside < minSize + 2) continue;

      // 缩放到原图尺寸
      final scaled = <Point>[];
      for (final p in box) {
        final sx = (p.x / predW * originalW).round().clamp(0, originalW - 1);
        final sy = (p.y / predH * originalH).round().clamp(0, originalH - 1);
        scaled.add(Point(sx.toDouble(), sy.toDouble()));
      }

      final rectW = _distance(scaled[0], scaled[1]);
      final rectH = _distance(scaled[0], scaled[3]);
      if (rectW <= 3 || rectH <= 3) continue;

      boxes.add(scaled);
      scores.add(score);
    }

    return _sortBoxes(boxes, scores);
  }

  /// 简单 2x2 膨胀
  List<List<int>> _dilate(List<List<int>> src) {
    final h = src.length;
    final w = src[0].length;
    final dst = List<List<int>>.generate(
      h,
      (y) => List<int>.generate(w, (x) => 0),
    );
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        if (src[y][x] == 1) {
          for (int dy = -1; dy <= 1; dy++) {
            for (int dx = -1; dx <= 1; dx++) {
              final ny = y + dy;
              final nx = x + dx;
              if (ny >= 0 && ny < h && nx >= 0 && nx < w) {
                dst[ny][nx] = 1;
              }
            }
          }
        }
      }
    }
    return dst;
  }

  /// 基于 4-连通区域的外边界跟踪
  List<List<Point>> _findContours(List<List<int>> bitmap) {
    final h = bitmap.length;
    final w = bitmap[0].length;
    final visited = List<List<bool>>.generate(
      h,
      (y) => List<bool>.generate(w, (x) => false),
    );

    final contours = <List<Point>>[];
    final directions = [
      const Point(1, 0),
      const Point(0, 1),
      const Point(-1, 0),
      const Point(0, -1),
    ];

    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        if (bitmap[y][x] == 0 || visited[y][x]) continue;

        // BFS 收集连通区域
        final region = <Point>[];
        final queue = <(int, int)>[(x, y)];
        visited[y][x] = true;

        while (queue.isNotEmpty) {
          final (cx, cy) = queue.removeAt(0);
          region.add(Point(cx.toDouble(), cy.toDouble()));

          for (final d in directions) {
            final nx = cx + d.x.toInt();
            final ny = cy + d.y.toInt();
            if (nx >= 0 &&
                nx < w &&
                ny >= 0 &&
                ny < h &&
                bitmap[ny][nx] == 1 &&
                !visited[ny][nx]) {
              visited[ny][nx] = true;
              queue.add((nx, ny));
            }
          }
        }

        if (region.length >= 4) {
          contours.add(_traceBoundary(bitmap, region));
        }
      }
    }

    return contours;
  }

  /// 从连通区域中提取外边界（Moore-Neighbor 跟踪）
  List<Point> _traceBoundary(List<List<int>> bitmap, List<Point> region) {
    final h = bitmap.length;
    final w = bitmap[0].length;
    final regionSet = <(int, int)>{};
    for (final p in region) {
      regionSet.add((p.x.toInt(), p.y.toInt()));
    }

    // 找最左上角的边界点
    var start = region.first;
    for (final p in region) {
      if (p.y < start.y || (p.y == start.y && p.x < start.x)) {
        start = p;
      }
    }

    final boundary = <Point>[start];
    final directions = [
      const Point(1, 0),
      const Point(1, 1),
      const Point(0, 1),
      const Point(-1, 1),
      const Point(-1, 0),
      const Point(-1, -1),
      const Point(0, -1),
      const Point(1, -1),
    ];

    var current = start;
    var prevDir = 7;
    final maxIter = region.length * 8;

    for (int iter = 0; iter < maxIter; iter++) {
      var found = false;
      for (int i = 0; i < 8; i++) {
        final dirIdx = (prevDir + 1 + i) % 8;
        final d = directions[dirIdx];
        final nx = (current.x + d.x).toInt();
        final ny = (current.y + d.y).toInt();

        if (nx >= 0 && nx < w && ny >= 0 && ny < h && bitmap[ny][nx] == 1) {
          final next = Point(nx.toDouble(), ny.toDouble());
          if (next.x == start.x && next.y == start.y && boundary.length > 2) {
            return boundary;
          }
          boundary.add(next);
          current = next;
          prevDir = (dirIdx + 4) % 8;
          found = true;
          break;
        }
      }
      if (!found) break;
    }

    return boundary;
  }

  (List<Point>, double) _getMiniBoxes(List<Point> contour) {
    final rect = _minAreaRect(contour);
    final box = _boxPoints(rect);
    final ordered = _orderPoints(box);
    return (ordered, min(rect.size.width, rect.size.height));
  }

  /// 使用旋转卡壳求最小面积外接矩形
  _RotatedRect _minAreaRect(List<Point> points) {
    final hull = _convexHull(points);
    if (hull.length < 3) {
      // 退化情况，返回 AABB
      final xs = points.map((p) => p.x);
      final ys = points.map((p) => p.y);
      final cx = (xs.reduce(min) + xs.reduce(max)) / 2;
      final cy = (ys.reduce(min) + ys.reduce(max)) / 2;
      final w = xs.reduce(max) - xs.reduce(min);
      final h = ys.reduce(max) - ys.reduce(min);
      return _RotatedRect(center: Point(cx, cy), size: _Size(w, h), angle: 0);
    }

    double minArea = double.infinity;
    var bestRect = _RotatedRect(
      center: Point(0, 0),
      size: _Size(0, 0),
      angle: 0,
    );

    final n = hull.length;
    for (int i = 0; i < n; i++) {
      final p1 = hull[i];
      final p2 = hull[(i + 1) % n];
      final edgeAngle = atan2(p2.y - p1.y, p2.x - p1.x);

      // 将所有点旋转到与 x 轴对齐
      final cosA = cos(-edgeAngle);
      final sinA = sin(-edgeAngle);

      double minX = double.infinity, maxX = -double.infinity;
      double minY = double.infinity, maxY = -double.infinity;

      for (final p in points) {
        final rx = (p.x - p1.x) * cosA - (p.y - p1.y) * sinA;
        final ry = (p.x - p1.x) * sinA + (p.y - p1.y) * cosA;
        minX = min(minX, rx);
        maxX = max(maxX, rx);
        minY = min(minY, ry);
        maxY = max(maxY, ry);
      }

      final width = maxX - minX;
      final height = maxY - minY;
      final area = width * height;

      if (area < minArea) {
        minArea = area;
        final centerX =
            p1.x +
            (minX + maxX) / 2 * cos(edgeAngle) -
            (minY + maxY) / 2 * sin(edgeAngle);
        final centerY =
            p1.y +
            (minX + maxX) / 2 * sin(edgeAngle) +
            (minY + maxY) / 2 * cos(edgeAngle);
        bestRect = _RotatedRect(
          center: Point(centerX, centerY),
          size: _Size(width, height),
          angle: edgeAngle * 180 / pi,
        );
      }
    }

    return bestRect;
  }

  List<Point> _convexHull(List<Point> points) {
    if (points.length <= 3) return List<Point>.from(points);

    final sorted = List<Point>.from(points)
      ..sort((a, b) => a.x == b.x ? a.y.compareTo(b.y) : a.x.compareTo(b.x));

    List<Point> buildHull(List<Point> pts) {
      final hull = <Point>[];
      for (final p in pts) {
        while (hull.length >= 2 &&
            _cross(
                  hull[hull.length - 1] - hull[hull.length - 2],
                  p - hull[hull.length - 1],
                ) <=
                0) {
          hull.removeLast();
        }
        hull.add(p);
      }
      return hull;
    }

    final lower = buildHull(sorted);
    final upper = buildHull(List<Point>.from(sorted.reversed));

    // 移除重复的端点
    upper.removeAt(0);
    upper.removeLast();
    return [...lower, ...upper];
  }

  double _cross(Point a, Point b) => a.x * b.y - a.y * b.x;

  List<Point> _boxPoints(_RotatedRect rect) {
    final cx = rect.center.x;
    final cy = rect.center.y;
    final w = rect.size.width / 2;
    final h = rect.size.height / 2;
    final angleRad = rect.angle * pi / 180;
    final cosA = cos(angleRad);
    final sinA = sin(angleRad);

    final corners = [Point(-w, -h), Point(w, -h), Point(w, h), Point(-w, h)];

    return corners.map((p) {
      final rx = p.x * cosA - p.y * sinA + cx;
      final ry = p.x * sinA + p.y * cosA + cy;
      return Point(rx, ry);
    }).toList();
  }

  List<Point> _orderPoints(List<Point> pts) {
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

  /// 对四边形进行外扩（使用 clipper2 多边形偏移）
  List<Point> _unclip(List<Point> box) {
    final path = box
        .map((p) => clipper.Point64(p.x.round(), p.y.round()))
        .toList();

    final area = _polygonArea(box);
    final length = _polygonLength(box);
    final distance = (area * unclipRatio / length);

    final co = clipper.ClipperOffset();
    co.addPath(
      path,
      joinType: clipper.JoinType.round,
      endType: clipper.EndType.polygon,
    );
    final solution = co.execute(delta: distance);

    if (solution.isEmpty) return box;

    // 取面积最大的结果
    var bestPath = solution.first;
    double bestArea = _polygonAreaPath(bestPath);
    for (final p in solution.skip(1)) {
      final a = _polygonAreaPath(p);
      if (a > bestArea) {
        bestArea = a;
        bestPath = p;
      }
    }

    return bestPath.map((p) => Point(p.x.toDouble(), p.y.toDouble())).toList();
  }

  double _polygonArea(List<Point> pts) {
    double area = 0;
    final n = pts.length;
    for (int i = 0; i < n; i++) {
      final j = (i + 1) % n;
      area += pts[i].x * pts[j].y - pts[j].x * pts[i].y;
    }
    return area.abs() / 2.0;
  }

  double _polygonAreaPath(clipper.Path64 path) {
    double area = 0;
    final n = path.length;
    for (int i = 0; i < n; i++) {
      final j = (i + 1) % n;
      area += path[i].x * path[j].y - path[j].x * path[i].y;
    }
    return area.abs() / 2.0;
  }

  double _polygonLength(List<Point> pts) {
    double len = 0;
    for (int i = 0; i < pts.length; i++) {
      final j = (i + 1) % pts.length;
      len += _distance(pts[i], pts[j]);
    }
    return len;
  }

  double _boxScore(Float32List pred, int predH, int predW, List<Point> box) {
    final maskW =
        (box.map((p) => p.x).reduce(max) - box.map((p) => p.x).reduce(min))
            .round() +
        1;
    final maskH =
        (box.map((p) => p.y).reduce(max) - box.map((p) => p.y).reduce(min))
            .round() +
        1;
    final xmin = box.map((p) => p.x).reduce(min);
    final ymin = box.map((p) => p.y).reduce(min);

    if (maskW <= 0 || maskH <= 0) return 0;

    // 使用 image 包填充多边形
    final mask = img.Image(width: maskW, height: maskH);
    final shiftedBox = box
        .map((p) => img.Point(p.x - xmin, p.y - ymin))
        .toList();
    img.fillPolygon(
      mask,
      vertices: shiftedBox,
      color: img.ColorRgb8(255, 255, 255),
    );

    double total = 0;
    int count = 0;
    for (int y = 0; y < maskH; y++) {
      for (int x = 0; x < maskW; x++) {
        final pixel = mask.getPixel(x, y);
        if (pixel.r > 128) {
          final py = (ymin + y).toInt();
          final px = (xmin + x).toInt();
          if (px >= 0 && px < predW && py >= 0 && py < predH) {
            total += pred[py * predW + px];
            count++;
          }
        }
      }
    }

    return count > 0 ? total / count : 0;
  }

  double _distance(Point a, Point b) {
    final dx = a.x - b.x;
    final dy = a.y - b.y;
    return sqrt(dx * dx + dy * dy);
  }

  (List<List<Point>>, List<double>) _sortBoxes(
    List<List<Point>> boxes,
    List<double> scores,
  ) {
    if (boxes.isEmpty) return (boxes, scores);

    final indices = List<int>.generate(boxes.length, (i) => i);
    indices.sort((a, b) {
      final boxA = boxes[a];
      final boxB = boxes[b];
      final yA = boxA[0].y;
      final yB = boxB[0].y;
      if ((yA - yB).abs() > 10) return yA.compareTo(yB);
      return boxA[0].x.compareTo(boxB[0].x);
    });

    return (
      indices.map((i) => boxes[i]).toList(),
      indices.map((i) => scores[i]).toList(),
    );
  }
}

class _RotatedRect {
  final Point center;
  final _Size size;
  final double angle;

  _RotatedRect({required this.center, required this.size, required this.angle});
}

class _Size {
  final double width;
  final double height;

  _Size(this.width, this.height);
}

extension _PointOps on Point {
  Point operator -(Point other) => Point(x - other.x, y - other.y);
}

import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math';

import 'package:image/image.dart' as img;
import 'package:onnxruntime_v2/src/ort_env.dart';
import 'package:path/path.dart' as p;
import 'package:p0_ocr/src/onnx/detection_model.dart';
import 'package:p0_ocr/src/onnx/rec_pool.dart';
import 'package:p0_ocr/src/onnx/recognition_model.dart';
import 'package:p0_ocr/src/preprocessing/descreen.dart';
import 'package:p0_ocr/src/preprocessing/image_utils.dart';

class Box {
  final List<Point> points;
  final String text;
  final double confidence;
  final double detectScore;
  final int recognitionMs;
  final bool rotatedForRecognition;

  Box({
    required this.points,
    required this.text,
    required this.confidence,
    required this.detectScore,
    required this.recognitionMs,
    required this.rotatedForRecognition,
  });

  double get minX => points.map((p) => p.x).reduce(min).toDouble();
  double get maxX => points.map((p) => p.x).reduce(max).toDouble();
  double get minY => points.map((p) => p.y).reduce(min).toDouble();
  double get maxY => points.map((p) => p.y).reduce(max).toDouble();

  List<double> get bbox => [minX, minY, maxX, maxY];

  Map<String, dynamic> toJson() => {
        'bbox': bbox.map((v) => v.round()).toList(),
        'text': text,
        'confidence': double.parse(confidence.toStringAsFixed(4)),
        'detectScore': double.parse(detectScore.toStringAsFixed(4)),
        'recognitionMs': recognitionMs,
        'rotatedForRecognition': rotatedForRecognition,
      };
}

class _PreparedBox {
  final List<Point> expanded;
  final double detScore;
  final bool isVertical;
  final img.Image crop;

  const _PreparedBox({
    required this.expanded,
    required this.detScore,
    required this.isVertical,
    required this.crop,
  });
}

class GoldRegion {
  final String id;
  final String label;
  final List<double> bbox;
  final String text;

  GoldRegion(this.id, this.label, this.bbox, this.text);
}

Future<void> main(List<String> args) async {
  final opts = _parseArgs(args);
  final ortDll = opts['ort-dll'];
  if (ortDll != null) {
    // Windows 上按模块基名复用已加载的 DLL，预先按绝对路径加载可覆盖
    // onnxruntime_v2 默认 DynamicLibrary.open('onnxruntime.dll') 的搜索顺序。
    ffi.DynamicLibrary.open(ortDll);
  }
  final spin = opts['spin'] != 'false';
  if (!spin) {
    final threading = OrtThreadingOptions()..setGlobalSpinControl(false);
    OrtEnv.instance.init(options: threading);
    threading.release();
  }
  stderr.writeln('ORT ${OrtEnv.version} spin=$spin');
  final modelsDir = opts['models']!;
  final samplesDir = opts['samples']!;
  final strategy = opts['strategy'] ?? 'baseline';
  final dict = await File('$modelsDir/ppocrv5_dict.txt').readAsLines();
  final detPath = '$modelsDir/ch_PP-OCRv5_det_mobile.onnx';
  final recPath = '$modelsDir/ch_PP-OCRv5_rec_mobile.onnx';

  final detThresh = double.tryParse(opts['det-thresh'] ?? '0.3') ?? 0.3;
  final boxThresh = double.tryParse(opts['box-thresh'] ?? '0.5') ?? 0.5;
  final verticalSplit = opts['vertical-split'] == 'true';
  final descreenMode = opts['descreen'] ?? 'none';
  final binarize = double.tryParse(opts['binarize'] ?? '48') ?? 48;
  final minArea = int.tryParse(opts['min-area'] ?? '12') ?? 12;
  final scoreThresh = double.tryParse(opts['score-thresh'] ?? '0.60') ?? 0.60;
  final darkThresh = double.tryParse(opts['dark-thresh'] ?? '0.25') ?? 0.25;

  final swLoad = Stopwatch()..start();
  final limitSide = int.tryParse(opts['limit-side'] ?? '736') ?? 736;
  final intra = int.tryParse(opts['intra'] ?? '0') ?? 0;
  final recWorkers = int.tryParse(opts['rec-workers'] ?? '1') ?? 1;
  final recIntra = int.tryParse(opts['rec-intra'] ?? '$intra') ?? intra;
  final det = DetectionModel(
    thresh: detThresh,
    boxThresh: boxThresh,
    limitSideLen: limitSide,
    intraOpThreads: intra,
  );
  await det.load(detPath);
  det.warmup();
  RecognitionModel? rec;
  RecognitionPool? pool;
  if (recWorkers > 1) {
    pool = RecognitionPool(
      workers: recWorkers,
      ortDll: ortDll,
      recPath: recPath,
      dict: dict,
      intraOpThreads: recIntra,
      spinControl: spin,
    );
    await pool.init();
  } else {
    rec = RecognitionModel(intraOpThreads: recIntra);
    await rec.load(recPath, dict);
  }
  swLoad.stop();

  stderr.writeln(
    'ORT ${OrtEnv.version} providers=${OrtEnv.instance.availableProviders()}',
  );
  stderr.writeln(
    'Model load: ${swLoad.elapsedMilliseconds}ms (det=${File(detPath).lengthSync()}B rec=${File(recPath).lengthSync()}B dict=${dict.length} '
    'intra=$intra recIntra=$recIntra recWorkers=$recWorkers poolInit=${pool?.initMs ?? 0}ms)',
  );

  final goldByPage = <String, List<GoldRegion>>{};
  final goldenFile = opts['golden'];
  if (goldenFile != null && File(goldenFile).existsSync()) {
    for (final line in File(goldenFile).readAsLinesSync()) {
      final j = jsonDecode(line) as Map<String, dynamic>;
      final id = j['page_id'] as String;
      final regions = <GoldRegion>[];
      for (final r in j['regions'] as List) {
        final m = r as Map<String, dynamic>;
        final text = (m['text'] ?? '') as String;
        if (text.isEmpty) continue;
        regions.add(
          GoldRegion(
            m['id'] as String,
            m['label'] as String,
            (m['bbox'] as List).map((v) => (v as num).toDouble()).toList(),
            text,
          ),
        );
      }
      goldByPage[id] = regions;
    }
  }

  final outDir = opts['out-dir'] ?? 'build/p0_ocr/results';
  Directory('$outDir/$strategy').createSync(recursive: true);

  final files = Directory(samplesDir)
      .listSync()
      .whereType<File>()
      .where((f) => ['.png', '.jpg', '.jpeg', '.webp'].contains(p.extension(f.path).toLowerCase()))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  final report = <String, dynamic>{
    'strategy': strategy,
    'ortVersion': OrtEnv.version,
    'modelLoadMs': swLoad.elapsedMilliseconds,
    'intraOpThreads': intra,
    'recIntraThreads': recIntra,
    'recWorkers': recWorkers,
    'spinControl': spin,
    'poolInitMs': pool?.initMs ?? 0,
    'limitSide': limitSide,
    'detThresh': detThresh,
    'boxThresh': boxThresh,
    'descreen': descreenMode,
    'binarize': binarize,
    'minArea': minArea,
    'images': [],
  };

  for (final file in files) {
    final swTotal = Stopwatch()..start();
    final bytes = await file.readAsBytes();
    final source = img.decodeImage(bytes);
    if (source == null) {
      stderr.writeln('SKIP decode failed: ${file.path}');
      continue;
    }
    final swDecode = swTotal.elapsedMilliseconds;

    // 根据策略决定是否旋转整页后检测
    final pageAngle = strategy == 'rotate90'
        ? 90
        : strategy == 'rotate270'
            ? -90
            : 0;
    final workImage = pageAngle == 0
        ? source
        : img.copyRotate(source, angle: pageAngle);

    final swDet = Stopwatch()..start();
    final (detectedPoints, detScores) = det.detect(workImage);
    swDet.stop();

    final swCrop = Stopwatch()..start();
    var swDescreenMs = 0;
    var descreenTriggered = 0;
    final descreenScores = <double>[];
    final prepared = <_PreparedBox>[];
    for (var i = 0; i < detectedPoints.length; i++) {
      final pts = detectedPoints[i];
      final rawXs = pts.map((e) => e.x).toList();
      final rawYs = pts.map((e) => e.y).toList();
      final rawBw = rawXs.reduce(max) - rawXs.reduce(min);
      final rawBh = rawYs.reduce(max) - rawYs.reduce(min);
      final rawVertical = verticalSplit && rawBh > rawBw * 1.4 && rawBh > 40;
      final expanded = ImageUtils.expandBox(
        pts,
        rawVertical ? 0.0 : 0.05,
        workImage.width,
        workImage.height,
        maxPixels: rawVertical ? 0 : 10,
      );
      final exs = expanded.map((e) => e.x).toList();
      final eys = expanded.map((e) => e.y).toList();
      final bw = exs.reduce(max) - exs.reduce(min);
      final bh = eys.reduce(max) - eys.reduce(min);
      final isVertical = verticalSplit && bh > bw * 1.4 && bh > 40;
      // 竖排框必须保持原始纵横比，不能先用 cropPerspective 缩放到 48 高，
      // 否则字列会被横向压扁；旋转 -90° 后由识别模型统一缩放。
      final cropped = ImageUtils.cropPerspective(
        workImage,
        expanded,
        targetHeight: isVertical ? max(48, bh.round()) : 48,
      );
      final rotatedCrop = isVertical ? img.copyRotate(cropped, angle: -90) : cropped;
      final dsSw = Stopwatch()..start();
      late final img.Image readyCrop;
      if (descreenMode == 'none') {
        readyCrop = rotatedCrop;
      } else if (descreenMode.startsWith('auto_')) {
        final (processed, hit, score, _) = Descreen.autoApply(
          rotatedCrop,
          filter: descreenMode.substring(5),
          scoreThreshold: scoreThresh,
          darkThreshold: darkThresh,
          binarize: binarize,
          minArea: minArea,
        );
        readyCrop = processed;
        if (hit) descreenTriggered++;
        descreenScores.add(double.parse(score.toStringAsFixed(3)));
      } else {
        readyCrop = Descreen.apply(
          rotatedCrop,
          descreenMode,
          binarize: binarize,
          minArea: minArea,
        );
      }
      dsSw.stop();
      swDescreenMs += dsSw.elapsedMilliseconds;
      if (opts['dump-crops'] == 'true') {
        img.encodePngFile(
          '$outDir/$strategy/crops/${p.basenameWithoutExtension(file.path)}_$i.png',
          readyCrop,
        );
      }
      prepared.add(
        _PreparedBox(
          expanded: expanded,
          detScore: detScores[i],
          isVertical: isVertical,
          crop: readyCrop,
        ),
      );
    }
    swCrop.stop();

    final swRec = Stopwatch()..start();
    late final List<(String, double, int)> recOutputs;
    if (pool != null) {
      final tasks = prepared
          .map((b) => RecTask.fromImage(b.crop))
          .toList();
      final results = await pool.recognizeAll(tasks);
      recOutputs = results
          .map((r) => (r.text, r.confidence, r.elapsedMs))
          .toList();
    } else {
      recOutputs = [];
      for (final b in prepared) {
        final rSw = Stopwatch()..start();
        final (text, conf) = rec!.recognize(b.crop);
        rSw.stop();
        recOutputs.add((text, conf, rSw.elapsedMilliseconds));
      }
    }
    swRec.stop();
    swTotal.stop();

    final boxes = <Box>[];
    for (var i = 0; i < prepared.length; i++) {
      final b = prepared[i];
      final (text, conf, recMs) = recOutputs[i];
      final mapped = pageAngle == 0
          ? b.expanded.map((pt) => Point(pt.x.toDouble(), pt.y.toDouble())).toList()
          : b.expanded
              .map((pt) => _mapPointBack(
                  pt, source.width, source.height, pageAngle))
              .toList();
      boxes.add(
        Box(
          points: mapped,
          text: text,
          confidence: conf,
          detectScore: b.detScore,
          recognitionMs: recMs,
          rotatedForRecognition: b.isVertical,
        ),
      );
    }

    final pageId = p.basenameWithoutExtension(file.path);
    final gold = goldByPage[pageId] ?? <GoldRegion>[];
    final metrics = _evaluate(boxes, gold);

    // 输出可视化图
    final vis = img.Image.from(source);
    for (final b in boxes) {
      final c = img.ColorRgb8(255, 0, 0);
      for (var i = 0; i < b.points.length; i++) {
        final p1 = b.points[i];
        final p2 = b.points[(i + 1) % b.points.length];
        img.drawLine(vis,
            x1: p1.x.round(),
            y1: p1.y.round(),
            x2: p2.x.round(),
            y2: p2.y.round(),
            color: c, thickness: 2);
      }
    }
    img.encodePngFile('$outDir/$strategy/${pageId}_vis.png', vis);

    final entry = {
      'page': pageId,
      'size': [source.width, source.height],
      'decodeMs': swDecode,
      'cropMs': swCrop.elapsedMilliseconds,
      'descreenMs': swDescreenMs,
      'descreenTriggered': descreenTriggered,
      'descreenScores': descreenScores,
      'detectMs': swDet.elapsedMilliseconds,
      'recRecognizeMs': swRec.elapsedMilliseconds,
      'totalMs': swTotal.elapsedMilliseconds,
      'boxCount': boxes.length,
      'boxes': boxes.map((b) => b.toJson()).toList(),
      'goldCount': gold.length,
      'metrics': metrics,
    };
    (report['images'] as List).add(entry);

    stdout.writeln(
      '[$pageId] ${source.width}x${source.height} boxes=${boxes.length} '
      'total=${swTotal.elapsedMilliseconds}ms (det=${swDet.elapsedMilliseconds} crop=${swCrop.elapsedMilliseconds} rec=${swRec.elapsedMilliseconds}) '
      'recall=${metrics['recall']} cer=${metrics['cer']}',
    );
    for (final b in boxes) {
      stdout.writeln('  ${b.bbox.map((v) => v.round()).join(",")} '
          'd=${b.detectScore.toStringAsFixed(2)} c=${b.confidence.toStringAsFixed(2)} '
          '"${b.text}"');
    }
  }

  // 汇总
  var totalGold = 0;
  var matched = 0;
  var totalChars = 0;
  var edits = 0;
  var totalMs = 0;
  var totalDetMs = 0;
  var totalCropMs = 0;
  var totalRecMs = 0;
  final images = report['images'] as List;
  for (final e in images) {
    totalGold += e['goldCount'] as int;
    final m = e['metrics'] as Map<String, dynamic>;
    matched += m['matched'] as int;
    totalChars += m['goldChars'] as int;
    edits += m['edits'] as int;
    totalMs += e['totalMs'] as int;
    totalDetMs += e['detectMs'] as int;
    totalCropMs += e['cropMs'] as int;
    totalRecMs += e['recRecognizeMs'] as int;
  }
  final n = images.isEmpty ? 1 : images.length;
  report['summary'] = {
    'goldRegions': totalGold,
    'matchedRegions': matched,
    'recall': totalGold == 0 ? 0 : double.parse((matched / totalGold).toStringAsFixed(4)),
    'goldChars': totalChars,
    'edits': edits,
    'cer': totalChars == 0 ? 0 : double.parse((edits / totalChars).toStringAsFixed(4)),
    'avgTotalMs': images.isEmpty ? 0 : (totalMs / n).round(),
    'avgDetMs': (totalDetMs / n).round(),
    'avgCropMs': (totalCropMs / n).round(),
    'avgRecMs': (totalRecMs / n).round(),
  };
  File('$outDir/$strategy/report.json').writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(report),
  );
  stdout.writeln('SUMMARY ${jsonEncode(report['summary'])}');
  det.dispose();
  rec?.dispose();
  pool?.dispose();
}

Point _mapPointBack(Point pt, int srcW, int srcH, int angle) {
  // image.copyRotate(angle:90) 为顺时针 90°: 原 (x,y) -> 新 (H-1-y, x)
  // 逆变换: 原 x = p.y, 原 y = srcH - 1 - p.x
  if (angle == 90) return Point(pt.y, srcH - 1 - pt.x);
  // angle:-90 (270) 逆时针: 原 (x,y) -> 新 (y, W-1-x)
  // 逆变换: 原 x = srcW - 1 - p.y, 原 y = p.x
  return Point(srcW - 1 - pt.y, pt.x);
}

Map<String, dynamic> _evaluate(List<Box> boxes, List<GoldRegion> gold) {
  var matched = 0;
  var goldChars = 0;
  var edits = 0;
  final used = <int>{};
  final details = <Map<String, dynamic>>[];
  for (final g in gold) {
    final gText = g.text.replaceAll(' ', '');
    goldChars += gText.length;
    // 真值是气泡框，OCR 输出是文字行框；用「文字框中心落在气泡内」或足够 IoU 匹配
    final cx = (g.bbox[0] + g.bbox[2]) / 2;
    final cy = (g.bbox[1] + g.bbox[3]) / 2;
    var bestScore = 0.0;
    var bestIdx = -1;
    for (var i = 0; i < boxes.length; i++) {
      if (used.contains(i)) continue;
      final b = boxes[i].bbox;
      final bx = (b[0] + b[2]) / 2;
      final by = (b[1] + b[3]) / 2;
      final inside = (bx >= g.bbox[0] && bx <= g.bbox[2] && by >= g.bbox[1] && by <= g.bbox[3]) ||
          (cx >= b[0] && cx <= b[2] && cy >= b[1] && cy <= b[3]);
      final iou = _iou(g.bbox, b);
      final score = inside ? 1.0 + iou : iou;
      if (score > bestScore) {
        bestScore = score;
        bestIdx = i;
      }
    }
    if (bestIdx >= 0 && bestScore >= 0.15) {
      used.add(bestIdx);
      matched++;
      final pred = boxes[bestIdx].text.replaceAll(' ', '');
      final e = _levenshtein(gText, pred);
      edits += e;
      details.add({
        'id': g.id,
        'gold': g.text,
        'pred': boxes[bestIdx].text,
        'confidence': boxes[bestIdx].confidence,
        'edits': e,
      });
    } else {
      details.add({'id': g.id, 'gold': g.text, 'pred': null, 'edits': gText.length});
    }
  }
  return {
    'matched': matched,
    'recall': gold.isEmpty ? 0 : double.parse((matched / gold.length).toStringAsFixed(4)),
    'goldChars': goldChars,
    'edits': edits,
    'cer': goldChars == 0 ? 0 : double.parse((edits / goldChars).toStringAsFixed(4)),
    'details': details,
  };
}

double _iou(List<double> a, List<double> b) {
  final ix = max(0.0, min(a[2], b[2]) - max(a[0], b[0]));
  final iy = max(0.0, min(a[3], b[3]) - max(a[1], b[1]));
  final inter = ix * iy;
  final areaA = max(0.0, a[2] - a[0]) * max(0.0, a[3] - a[1]);
  final areaB = max(0.0, b[2] - b[0]) * max(0.0, b[3] - b[1]);
  final union = areaA + areaB - inter;
  return union <= 0 ? 0 : inter / union;
}

int _levenshtein(String a, String b) {
  final s1 = a.split('');
  final s2 = b.split('');
  var prev = List<int>.generate(s2.length + 1, (i) => i);
  for (var i = 1; i <= s1.length; i++) {
    final curr = <int>[i];
    for (var j = 1; j <= s2.length; j++) {
      final cost = s1[i - 1] == s2[j - 1] ? 0 : 1;
      curr.add(min(min(curr[j - 1] + 1, prev[j] + 1), prev[j - 1] + cost));
    }
    prev = curr;
  }
  return prev.last;
}

Map<String, String> _parseArgs(List<String> args) {
  final m = <String, String>{};
  for (var i = 0; i < args.length; i += 2) {
    if (args[i].startsWith('--') && i + 1 < args.length) {
      m[args[i].substring(2)] = args[i + 1];
    }
  }
  return m;
}

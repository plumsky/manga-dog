import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:onnxruntime_v2/src/ort_value.dart';

import 'minimal_session.dart';
import '../preprocessing/db_postprocess.dart';
import '../preprocessing/image_utils.dart';

/// 文本检测模型封装
class DetectionModel {
  late MinimalOrtSession _session;
  final DBPostProcess _postProcess;

  final int limitSideLen;
  final int intraOpThreads;

  DetectionModel({
    double thresh = 0.3,
    double boxThresh = 0.5,
    double unclipRatio = 1.6,
    bool useDilation = true,
    this.limitSideLen = 736,
    this.intraOpThreads = 0,
  }) : _postProcess = DBPostProcess(
         thresh: thresh,
         boxThresh: boxThresh,
         unclipRatio: unclipRatio,
         useDilation: useDilation,
       );

  Future<void> load(String modelPath) async {
    final modelBytes = await File(modelPath).readAsBytes();
    _session = MinimalOrtSession.fromBuffer(
      modelBytes,
      intraOpThreads: intraOpThreads,
    );
  }

  /// 对 [image] 执行检测，返回原图坐标系下的文本框。
  ///
  /// 对于小尺寸图像（最短边 < 100），会自适应降低 limit_side_len，
  /// 避免检测模型被过度放大到 736 而产生大量噪声框。
  (List<List<Point>>, List<double>) detect(img.Image image) {
    final minSide = image.width < image.height ? image.width : image.height;
    final targetSide = _computeLimitSideLen(minSide);

    // 单次缩放到 32 对齐的目标尺寸，避免原实现「先缩后放」的两次 cubic 插值。
    // 目标尺寸与原实现最终送入 ORT 的尺寸完全一致，保持检测语义不变。
    img.Image work = image;
    double scaleBack = 1.0;
    if (targetSide > 0 && minSide > targetSide) {
      final scale = targetSide / minSide;
      final targetW = max(32, ((image.width * scale) / 32).round() * 32);
      final targetH = max(32, ((image.height * scale) / 32).round() * 32);
      work = img.copyResize(
        image,
        width: targetW,
        height: targetH,
        interpolation: img.Interpolation.cubic,
      );
      scaleBack = image.width / work.width;
    }

    final preprocessed = ImageUtils.preprocessDetection(
      work,
      limitSideLen: targetSide,
      allowResize: scaleBack == 1.0,
    );

    final inputTensor = OrtValueTensor.createTensorWithDataList(
      [preprocessed.data],
      [1, 3, preprocessed.height, preprocessed.width],
    );

    final outputs = _session.run({'x': inputTensor});
    inputTensor.release();

    final outputTensor = outputs[0] as OrtValueTensor;
    final outputData = (outputTensor.value as List<List<List<List<double>>>>);
    final batch = outputData[0];
    final channel = batch[0];

    final predH = channel.length;
    final predW = channel[0].length;
    final pred = Float32List(predH * predW);
    for (int y = 0; y < predH; y++) {
      for (int x = 0; x < predW; x++) {
        pred[y * predW + x] = channel[y][x].toDouble();
      }
    }
    outputTensor.release();

    final (boxes, scores) = _postProcess.process(
      pred,
      predH,
      predW,
      preprocessed.originalHeight,
      preprocessed.originalWidth,
    );
    if (scaleBack == 1.0) return (boxes, scores);
    final mapped = boxes
        .map((box) => box.map((pt) => Point(pt.x * scaleBack, pt.y * scaleBack)).toList())
        .toList();
    return (mapped, scores);
  }

  /// 根据图像最短边计算合适的检测预处理目标边长。
  ///
  /// 小图过度放大到 [limitSideLen] 会让检测模型产生大量虚假框，
  /// 因此小图使用 4 倍放大并限制在 [128, limitSideLen] 范围内。
  int _computeLimitSideLen(int minSide) {
    if (minSide >= 100) return limitSideLen;
    // 4 倍放大，对齐到 32 的倍数，且至少 128、最多 limitSideLen
    final scaled = (minSide * 4 / 32).ceil() * 32;
    return scaled.clamp(128, limitSideLen);
  }

  /// 用一张空白小图预热 ORT 执行图，把首次推理的初始化开销移出逐页耗时。
  void warmup() {
    detect(img.Image(width: 128, height: 128));
  }

  void dispose() {
    _session.dispose();
  }
}

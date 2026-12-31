import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:onnxruntime_v2/src/ort_value.dart';

import 'minimal_session.dart';
import '../preprocessing/ctc_decode.dart';
import '../preprocessing/image_utils.dart';

/// 文本识别模型封装
class RecognitionModel {
  late MinimalOrtSession _session;
  late CTCLabelDecode _decoder;

  final int imgH;
  final int imgW;
  final List<double> mean;
  final List<double> std;
  final int intraOpThreads;

  RecognitionModel({
    this.imgH = 48,
    this.imgW = 2048,
    this.mean = const [0.5, 0.5, 0.5],
    this.std = const [0.5, 0.5, 0.5],
    this.intraOpThreads = 0,
  });

  Future<void> load(String modelPath, List<String> characterDict) async {
    final modelBytes = await File(modelPath).readAsBytes();
    _session = MinimalOrtSession.fromBuffer(
      modelBytes,
      intraOpThreads: intraOpThreads,
    );

    // CTC blank 放在索引 0，空格放在末尾
    final chars = <String>['blank', ...characterDict, ' '];
    _decoder = CTCLabelDecode(chars, blankIndex: 0);
  }

  /// 对单张裁剪后的文本图像执行识别
  (String, double) recognize(
    img.Image image, {
    double paddingRatio = 0.06,
  }) {
    final preprocessed = ImageUtils.preprocessRecognition(
      image,
      imgH: imgH,
      imgW: imgW,
      mean: mean,
      std: std,
      paddingRatio: paddingRatio,
    );

    final inputTensor = OrtValueTensor.createTensorWithDataList(
      [preprocessed.data],
      [1, 3, imgH, preprocessed.width],
    );

    final outputs = _session.run({'x': inputTensor});
    inputTensor.release();

    final outputTensor = outputs[0] as OrtValueTensor;
    final outputData = outputTensor.value as List<List<List<double>>>;
    // shape: [1, T, num_classes]
    final timeSteps = outputData[0].length;
    final numClasses = outputData[0][0].length;

    final preds = Float32List(timeSteps * numClasses);
    for (int t = 0; t < timeSteps; t++) {
      for (int c = 0; c < numClasses; c++) {
        preds[t * numClasses + c] = outputData[0][t][c].toDouble();
      }
    }
    outputTensor.release();

    return _decoder.decode(preds, timeSteps, numClasses);
  }

  /// 用一张空白小图预热 ORT 执行图，把首次推理的初始化开销移出逐页耗时。
  void warmup() {
    final dummy = img.Image(width: 48, height: 48);
    for (var y = 0; y < 48; y++) {
      for (var x = 0; x < 48; x++) {
        dummy.setPixel(x, y, img.ColorRgb8(255, 255, 255));
      }
    }
    recognize(dummy);
  }

  void dispose() {
    _session.dispose();
  }
}

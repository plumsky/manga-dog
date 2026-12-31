import 'dart:typed_data';

/// CTC 解码：去除 blank 与重复字符
class CTCLabelDecode {
  final List<String> characterList;
  final int blankIndex;

  CTCLabelDecode(this.characterList, {this.blankIndex = 0});

  /// [preds] 形状为 [T, num_classes] 的 Float32List
  /// 返回 (text, confidence)
  (String, double) decode(Float32List preds, int timeSteps, int numClasses) {
    final indices = List<int>.generate(timeSteps, (t) {
      var maxIdx = 0;
      var maxVal = preds[t * numClasses];
      for (int c = 1; c < numClasses; c++) {
        final v = preds[t * numClasses + c];
        if (v > maxVal) {
          maxVal = v;
          maxIdx = c;
        }
      }
      return maxIdx;
    });

    final probs = List<double>.generate(timeSteps, (t) {
      final idx = indices[t];
      return preds[t * numClasses + idx];
    });

    final selected = <int>[];
    final selectedProbs = <double>[];
    for (int i = 0; i < timeSteps; i++) {
      final idx = indices[i];
      if (idx == blankIndex) continue;
      if (i > 0 && idx == indices[i - 1]) continue;
      selected.add(idx);
      selectedProbs.add(probs[i]);
    }

    final text = selected.map((i) => characterList[i]).join();
    final confidence = selectedProbs.isEmpty
        ? 0.0
        : selectedProbs.reduce((a, b) => a + b) / selectedProbs.length;

    return (text, confidence);
  }
}

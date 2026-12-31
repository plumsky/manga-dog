import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:onnxruntime_v2/src/ort_env.dart';

import 'recognition_model.dart';

/// 图片任务：由主 isolate 完成裁剪/旋转并转为原始 RGB 字节，
/// 避免跨 isolate 的 PNG 编解码开销。
class RecTask {
  final Uint8List rgb;
  final int width;
  final int height;
  final double paddingRatio;

  const RecTask(this.rgb, this.width, this.height, this.paddingRatio);

  static RecTask fromImage(img.Image image, {double paddingRatio = 0.06}) {
    final ready = image.convert(
      format: img.Format.uint8,
      numChannels: 3,
    );
    return RecTask(
      ready.toUint8List(),
      ready.width,
      ready.height,
      paddingRatio,
    );
  }

  img.Image toImage() => img.Image.fromBytes(
        width: width,
        height: height,
        numChannels: 3,
        order: img.ChannelOrder.rgb,
        bytes: rgb.buffer,
        bytesOffset: rgb.offsetInBytes,
      );
}

class RecResult {
  final String text;
  final double confidence;
  final int elapsedMs;

  const RecResult(this.text, this.confidence, this.elapsedMs);
}

/// 固定大小的识别 worker isolate 池。
///
/// ORT 的 Run 是同步 C 调用，同一 Dart isolate 内 Future.wait 无法并行；
/// 每个 worker 持有独立的 RecognitionModel/ORT session，才能真正并发推理。
class RecognitionPool {
  final int workers;
  final String? ortDll;
  final String recPath;
  final List<String> dict;
  final int intraOpThreads;
  final bool spinControl;

  final List<SendPort> _cmdPorts = [];
  final List<ReceivePort> _readyPorts = [];
  ReceivePort? _responsePort;
  final Map<int, Completer<RecResult>> _pending = {};
  int _nextTaskId = 0;
  int _nextWorker = 0;
  int _initMs = 0;

  RecognitionPool({
    required this.workers,
    required this.ortDll,
    required this.recPath,
    required this.dict,
    this.intraOpThreads = 1,
    this.spinControl = true,
  });

  int get initMs => _initMs;

  Future<void> init() async {
    if (workers <= 1) return;
    final sw = Stopwatch()..start();
    _responsePort = ReceivePort();
    _responsePort!.listen((message) {
      final m = message as Map<String, dynamic>;
      final completer = _pending.remove(m['id'] as int);
      if (completer == null) return;
      if (m['ok'] == true) {
        completer.complete(
          RecResult(
            m['text'] as String,
            (m['confidence'] as num).toDouble(),
            m['ms'] as int,
          ),
        );
      } else {
        completer.completeError(m['error'].toString());
      }
    });

    for (var i = 0; i < workers; i++) {
      final ready = ReceivePort();
      _readyPorts.add(ready);
      await Isolate.spawn<_WorkerInit>(
        _workerEntry,
        _WorkerInit(
          responsePort: _responsePort!.sendPort,
          readyPort: ready.sendPort,
          ortDll: ortDll,
          recPath: recPath,
          dict: dict,
          intraOpThreads: intraOpThreads,
          spinControl: spinControl,
        ),
        debugName: 'ocr_rec_$i',
      );
      final msg = await ready.first as Map<String, dynamic>;
      if (msg['ok'] != true) {
        throw StateError('Rec worker $i failed: ${msg['error']}');
      }
      _cmdPorts.add(msg['cmdPort'] as SendPort);
      ready.close();
    }
    sw.stop();
    _initMs = sw.elapsedMilliseconds;
  }

  /// 并发识别一批已裁剪/旋转的文本图像，返回结果按输入顺序排列。
  Future<List<RecResult>> recognizeAll(List<RecTask> crops) async {
    if (crops.isEmpty) return <RecResult>[];
    if (workers <= 1) {
      final model = RecognitionModel(intraOpThreads: intraOpThreads);
      await model.load(recPath, dict);
      model.warmup();
      final results = <RecResult>[];
      for (final crop in crops) {
        final sw = Stopwatch()..start();
        final (text, conf) = model.recognize(
          crop.toImage(),
          paddingRatio: crop.paddingRatio,
        );
        sw.stop();
        results.add(RecResult(text, conf, sw.elapsedMilliseconds));
      }
      model.dispose();
      return results;
    }

    final futures = <Future<RecResult>>[];
    for (final crop in crops) {
      final id = _nextTaskId++;
      final port = _cmdPorts[_nextWorker % _cmdPorts.length];
      _nextWorker++;
      final completer = Completer<RecResult>();
      _pending[id] = completer;
      port.send({
        'id': id,
        'rgb': crop.rgb,
        'width': crop.width,
        'height': crop.height,
        'padding': crop.paddingRatio,
      });
      futures.add(completer.future);
    }
    return Future.wait(futures);
  }

  void dispose() {
    for (final port in _cmdPorts) {
      port.send({'close': true});
    }
    _responsePort?.close();
    _pending.clear();
  }
}

class _WorkerInit {
  final SendPort responsePort;
  final SendPort readyPort;
  final String? ortDll;
  final String recPath;
  final List<String> dict;
  final int intraOpThreads;
  final bool spinControl;

  const _WorkerInit({
    required this.responsePort,
    required this.readyPort,
    required this.ortDll,
    required this.recPath,
    required this.dict,
    required this.intraOpThreads,
    required this.spinControl,
  });
}

void _workerEntry(_WorkerInit init) async {
  try {
    if (init.ortDll != null) {
      ffi.DynamicLibrary.open(init.ortDll!);
    }
    if (!init.spinControl) {
      final opts = OrtThreadingOptions()..setGlobalSpinControl(false);
      OrtEnv.instance.init(options: opts);
      opts.release();
    }
    final model = RecognitionModel(intraOpThreads: init.intraOpThreads);
    await model.load(init.recPath, init.dict);
    model.warmup();
    final cmdPort = ReceivePort();
    cmdPort.listen((message) {
      final m = message as Map<String, dynamic>;
      if (m['close'] == true) {
        model.dispose();
        cmdPort.close();
        return;
      }
      final sw = Stopwatch()..start();
      try {
        final task = RecTask(
          m['rgb'] as Uint8List,
          m['width'] as int,
          m['height'] as int,
          (m['padding'] as num).toDouble(),
        );
        final (text, conf) = model.recognize(
          task.toImage(),
          paddingRatio: task.paddingRatio,
        );
        sw.stop();
        init.responsePort.send({
          'id': m['id'],
          'ok': true,
          'text': text,
          'confidence': conf,
          'ms': sw.elapsedMilliseconds,
        });
      } catch (e) {
        sw.stop();
        init.responsePort.send({
          'id': m['id'],
          'ok': false,
          'error': e.toString(),
        });
      }
    });
    init.readyPort.send({'ok': true, 'cmdPort': cmdPort.sendPort});
  } catch (e, st) {
    init.readyPort.send({'ok': false, 'error': '$e\n$st'});
  }
}

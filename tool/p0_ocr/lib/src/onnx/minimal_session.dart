import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:onnxruntime_v2/src/bindings/onnxruntime_bindings_generated.dart'
    as bg;
import 'package:onnxruntime_v2/src/ort_env.dart';
import 'package:onnxruntime_v2/src/ort_status.dart';
import 'package:onnxruntime_v2/src/ort_value.dart';

/// 仅使用 ORT C API 的最小会话封装，避免 onnxruntime_v2 的 OrtSession
/// 传递引入 package:flutter/services.dart，从而可在纯 Dart CLI 中运行推理。
class MinimalOrtSession {
  late final ffi.Pointer<bg.OrtSession> _ptr;
  late final List<String> inputNames;
  late final List<String> outputNames;

  MinimalOrtSession.fromBuffer(
    Uint8List modelBytes, {
    int intraOpThreads = 0,
    int interOpThreads = 0,
  }) {
    _ptr = _createFromBuffer(
      modelBytes,
      intraOpThreads: intraOpThreads,
      interOpThreads: interOpThreads,
    );
    inputNames = _getNames(_ptr, true);
    outputNames = _getNames(_ptr, false);
  }

  static ffi.Pointer<bg.OrtApi> get _api => OrtEnv.instance.ortApiPtr;

  static ffi.Pointer<bg.OrtSession> _createFromBuffer(
    Uint8List bytes, {
    int intraOpThreads = 0,
    int interOpThreads = 0,
  }) {
    final out = calloc<ffi.Pointer<bg.OrtSession>>();
    final data = calloc<ffi.Uint8>(bytes.length);
    data.asTypedList(bytes.length).setRange(0, bytes.length, bytes);

    ffi.Pointer<bg.OrtSessionOptions> options = ffi.Pointer.fromAddress(0);
    if (intraOpThreads > 0 || interOpThreads > 0) {
      final optPtr = calloc<ffi.Pointer<bg.OrtSessionOptions>>();
      OrtStatus.checkOrtStatus(
        _api.ref.CreateSessionOptions.asFunction<
            bg.OrtStatusPtr Function(ffi.Pointer<ffi.Pointer<bg.OrtSessionOptions>>)>()(
          optPtr,
        ),
      );
      options = optPtr.value;
      calloc.free(optPtr);
      if (intraOpThreads > 0) {
        OrtStatus.checkOrtStatus(
          _api.ref.SetIntraOpNumThreads.asFunction<
              bg.OrtStatusPtr Function(ffi.Pointer<bg.OrtSessionOptions>, int)>()(
            options,
            intraOpThreads,
          ),
        );
      }
      if (interOpThreads > 0) {
        OrtStatus.checkOrtStatus(
          _api.ref.SetInterOpNumThreads.asFunction<
              bg.OrtStatusPtr Function(ffi.Pointer<bg.OrtSessionOptions>, int)>()(
            options,
            interOpThreads,
          ),
        );
      }
    }

    final status = _api.ref.CreateSessionFromArray.asFunction<
        bg.OrtStatusPtr Function(
          ffi.Pointer<bg.OrtEnv>,
          ffi.Pointer<ffi.Void>,
          int,
          ffi.Pointer<bg.OrtSessionOptions>,
          ffi.Pointer<ffi.Pointer<bg.OrtSession>>,
        )>()(
      OrtEnv.instance.ptr,
      data.cast(),
      bytes.length,
      options,
      out,
    );
    calloc.free(data);
    if (options != ffi.Pointer.fromAddress(0)) {
      _api.ref.ReleaseSessionOptions
          .asFunction<void Function(ffi.Pointer<bg.OrtSessionOptions>)>()(options);
    }
    OrtStatus.checkOrtStatus(status);
    final ptr = out.value;
    calloc.free(out);
    return ptr;
  }

  static List<String> _getNames(ffi.Pointer<bg.OrtSession> session, bool input) {
    final countPtr = calloc<ffi.Size>();
    final countStatus = (input
            ? _api.ref.SessionGetInputCount
            : _api.ref.SessionGetOutputCount)
        .asFunction<bg.OrtStatusPtr Function(ffi.Pointer<bg.OrtSession>, ffi.Pointer<ffi.Size>)>()(
      session,
      countPtr,
    );
    OrtStatus.checkOrtStatus(countStatus);
    final count = countPtr.value;
    calloc.free(countPtr);

    final names = <String>[];
    final fn = input ? _api.ref.SessionGetInputName : _api.ref.SessionGetOutputName;
    for (var i = 0; i < count; i++) {
      final namePtrPtr = calloc<ffi.Pointer<ffi.Char>>();
      final status = fn.asFunction<
          bg.OrtStatusPtr Function(
            ffi.Pointer<bg.OrtSession>,
            int,
            ffi.Pointer<bg.OrtAllocator>,
            ffi.Pointer<ffi.Pointer<ffi.Char>>,
          )>()(session, i, OrtAllocator.instance.ptr, namePtrPtr);
      OrtStatus.checkOrtStatus(status);
      names.add(namePtrPtr.value.cast<Utf8>().toDartString());
      final freeStatus = _api.ref.AllocatorFree.asFunction<
          bg.OrtStatusPtr Function(ffi.Pointer<bg.OrtAllocator>, ffi.Pointer<ffi.Void>)>()(
        OrtAllocator.instance.ptr,
        namePtrPtr.value.cast(),
      );
      OrtStatus.checkOrtStatus(freeStatus);
      calloc.free(namePtrPtr);
    }
    return names;
  }

  List<OrtValue> run(Map<String, OrtValue> inputs) {
    final inputCount = inputs.length;
    final inputNamesPtr = calloc<ffi.Pointer<ffi.Char>>(inputCount);
    final inputValuesPtr = calloc<ffi.Pointer<bg.OrtValue>>(inputCount);
    var i = 0;
    for (final entry in inputs.entries) {
      inputNamesPtr[i] = entry.key.toNativeUtf8().cast<ffi.Char>();
      inputValuesPtr[i] = entry.value.ptr;
      i++;
    }

    final outputCount = outputNames.length;
    final outputNamesPtr = calloc<ffi.Pointer<ffi.Char>>(outputCount);
    final outputValuesPtr = calloc<ffi.Pointer<bg.OrtValue>>(outputCount);
    for (var j = 0; j < outputCount; j++) {
      outputNamesPtr[j] = outputNames[j].toNativeUtf8().cast<ffi.Char>();
    }

    final status = _api.ref.Run.asFunction<
        bg.OrtStatusPtr Function(
          ffi.Pointer<bg.OrtSession>,
          ffi.Pointer<bg.OrtRunOptions>,
          ffi.Pointer<ffi.Pointer<ffi.Char>>,
          ffi.Pointer<ffi.Pointer<bg.OrtValue>>,
          int,
          ffi.Pointer<ffi.Pointer<ffi.Char>>,
          int,
          ffi.Pointer<ffi.Pointer<bg.OrtValue>>,
        )>()(
      _ptr,
      ffi.Pointer.fromAddress(0), // run_options = nullptr
      inputNamesPtr,
      inputValuesPtr,
      inputCount,
      outputNamesPtr,
      outputCount,
      outputValuesPtr,
    );

    final results = <OrtValue>[];
    if (status == ffi.Pointer.fromAddress(0)) {
      for (var j = 0; j < outputCount; j++) {
        results.add(OrtValueTensor.fromAddress(outputValuesPtr[j].address));
      }
    }
    for (var j = 0; j < inputCount; j++) {
      calloc.free(inputNamesPtr[j]);
    }
    for (var j = 0; j < outputCount; j++) {
      calloc.free(outputNamesPtr[j]);
    }
    calloc.free(inputNamesPtr);
    calloc.free(inputValuesPtr);
    calloc.free(outputNamesPtr);
    calloc.free(outputValuesPtr);
    OrtStatus.checkOrtStatus(status);
    return results;
  }

  void dispose() {
    _api.ref.ReleaseSession
        .asFunction<void Function(ffi.Pointer<bg.OrtSession>)>()(_ptr);
  }
}

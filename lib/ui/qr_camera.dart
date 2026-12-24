import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:zxing2/qrcode.dart';

/// The text of the QR code in a camera frame's brightness plane, or null.
/// [rowStride] is the bytes from one row to the next, which can exceed [width].
/// A code reads the same however the phone is turned.
String? qrInFrame(Uint8List plane, int width, int height, int rowStride) {
  var bytes = plane;
  if (rowStride != width) {
    bytes = Uint8List(width * height);
    for (var y = 0; y < height; y++) {
      bytes.setRange(y * width, (y + 1) * width, plane, y * rowStride);
    }
  }
  try {
    return QRCodeReader().decode(BinaryBitmap(HybridBinarizer(_Brightness(width, height, bytes)))).text;
  } on ReaderException {
    return null; // No code, or not all of it, in this frame.
  }
}

class _Brightness extends LuminanceSource {
  _Brightness(super.width, super.height, this.bytes);
  final Uint8List bytes;

  @override
  Int8List getRow(int y, Int8List? row) => Int8List.fromList(Int8List.view(bytes.buffer, bytes.offsetInBytes + y * width, width));

  @override
  Int8List getMatrix() => Int8List.view(bytes.buffer, bytes.offsetInBytes, width * height);
}

/// The back camera's picture, read for QR codes with ZXing (Android).
class QrCamera extends StatefulWidget {
  const QrCamera({super.key, required this.onCode, required this.unavailable});

  /// Called for every code seen; true when it was the one wanted.
  final bool Function(String code) onCode;

  /// Shown when there is no camera, or no permission to use it.
  final Widget unavailable;

  @override
  State<QrCamera> createState() => _QrCameraState();
}

class _QrCameraState extends State<QrCamera> {
  CameraController? _camera;
  late final AppLifecycleListener _lifecycle;
  bool _failed = false, _reading = false, _done = false, _paused = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      // The camera is let go while another app is in front. Asking for the
      // permission also counts as inactive, before there is a camera to stop.
      onInactive: () {
        final camera = _camera;
        if (camera == null || !camera.value.isInitialized) return;
        _paused = true;
        setState(() => _camera = null);
        unawaited(camera.dispose());
      },
      onResume: () {
        if (!_paused || _done) return;
        _paused = false;
        unawaited(_start());
      },
    );
    unawaited(_start());
  }

  Future<void> _start() async {
    CameraController? camera;
    try {
      final all = await availableCameras();
      if (!mounted) return;
      final back = all.where((c) => c.lensDirection == CameraLensDirection.back).firstOrNull ?? all.first;
      camera = CameraController(back, ResolutionPreset.high, enableAudio: false, imageFormatGroup: ImageFormatGroup.yuv420);
      _camera = camera;
      await camera.initialize();
      if (!mounted || _camera != camera) return;
      await camera.startImageStream(_frame);
      setState(() {});
    } catch (error) {
      debugPrint('Camera unavailable: $error');
      if (!mounted || (camera != null && _camera != camera)) return;
      _camera = null;
      unawaited(camera?.dispose());
      setState(() => _failed = true);
    }
  }

  /// One frame at a time, off the main isolate; the rest are dropped.
  Future<void> _frame(CameraImage image) async {
    if (_reading || _done) return;
    _reading = true;
    try {
      final plane = image.planes.first;
      final code = await _read(Uint8List.fromList(plane.bytes), image.width, image.height, plane.bytesPerRow);
      if (mounted && !_done && code != null) _done = widget.onCode(code);
    } finally {
      _reading = false;
    }
  }

  // Its own function, so only the frame is sent to the other isolate.
  static Future<String?> _read(Uint8List bytes, int width, int height, int rowStride) =>
      Isolate.run(() => qrInFrame(bytes, width, height, rowStride));

  @override
  void dispose() {
    _lifecycle.dispose();
    final camera = _camera;
    _camera = null;
    unawaited(camera?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return widget.unavailable;
    final camera = _camera;
    if (camera == null || !camera.value.isInitialized) return const Center(child: CircularProgressIndicator());
    return Center(child: CameraPreview(camera));
  }
}

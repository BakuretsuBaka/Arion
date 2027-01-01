import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../l10n/tr.dart';
import '../services/jam.dart';
import '../services/song_code.dart';
import 'qr_camera.dart';

/// Encodes the same invite shown to guests who type or paste their code.
class JamQrCode extends StatelessWidget {
  const JamQrCode({super.key, required this.code, this.label});

  /// For screen readers, when it isn't a Jam's.
  final String? label;

  final String code;

  @override
  Widget build(BuildContext context) => QrImageView(
    data: code,
    size: 176,
    padding: const EdgeInsets.all(26),
    backgroundColor: Colors.white,
    semanticsLabel: label ?? tr('Jam QR code'),
  );
}

/// Returns a code to the join form. The guest still chooses when to join.
/// With [songs], reads Arion codes instead.
class JamQrScanner extends StatefulWidget {
  const JamQrScanner({super.key, this.songs = false, this.pairing = false});

  /// Reads the code that pairs two devices, which looks like a Jam's.
  final bool pairing;

  final bool songs;

  static bool get supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  @override
  State<JamQrScanner> createState() => _JamQrScannerState();
}

class _JamQrScannerState extends State<JamQrScanner> {
  bool _returned = false;

  /// Takes a Jam code back to the join form; anything else is ignored.
  bool _offer(String? raw) {
    if (!mounted || _returned || ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    final code = raw?.trim();
    if (code == null || (widget.songs ? SongCode.decode(code) == null : decodeJamCode(code) == null)) return false;
    _returned = true;
    Navigator.of(context).pop(code);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final unavailable = Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          widget.songs
              ? tr('Camera unavailable. You can paste the code’s link into Search instead.')
              : widget.pairing
              ? tr('Camera unavailable. You can still enter the code.')
              : tr('Camera unavailable. You can still enter the Jam code.'),
          textAlign: TextAlign.center,
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(title: Text(widget.songs ? tr('Scan an Arion code') : tr('Scan QR code'))),
      body: Column(
        children: [
          Expanded(
            child: defaultTargetPlatform == TargetPlatform.android
                ? QrCamera(onCode: _offer, unavailable: unavailable)
                : _AppleScanner(onCode: _offer, unavailable: unavailable),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(widget.songs
                  ? tr('Point your camera at an Arion code.')
                  : widget.pairing
                  ? tr('Point your camera at the code on your other device.')
                  : tr('Point your camera at the host’s Jam QR code.')),
            ),
          ),
        ],
      ),
    );
  }
}

/// macOS reads the code with Apple's own Vision.
class _AppleScanner extends StatefulWidget {
  const _AppleScanner({required this.onCode, required this.unavailable});

  final bool Function(String? code) onCode;
  final Widget unavailable;

  @override
  State<_AppleScanner> createState() => _AppleScannerState();
}

class _AppleScannerState extends State<_AppleScanner> {
  final _camera = MobileScannerController(formats: [BarcodeFormat.qrCode]);
  late final AppLifecycleListener _lifecycle;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onInactive: () {
        if (_camera.value.hasCameraPermission) unawaited(_camera.stop());
      },
      onResume: () {
        final camera = _camera.value;
        if (!_done && camera.hasCameraPermission && !camera.isStarting) {
          unawaited(_camera.start());
        }
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    unawaited(_camera.dispose());
    super.dispose();
  }

  void _detect(BarcodeCapture capture) {
    if (_done) return;
    for (final barcode in capture.barcodes) {
      if (barcode.format != BarcodeFormat.qrCode || !widget.onCode(barcode.rawValue)) {
        continue;
      }
      _done = true;
      unawaited(_camera.stop());
      return;
    }
  }

  @override
  Widget build(BuildContext context) => MobileScanner(
    controller: _camera,
    onDetect: _detect,
    errorBuilder: (context, error) => widget.unavailable,
  );
}

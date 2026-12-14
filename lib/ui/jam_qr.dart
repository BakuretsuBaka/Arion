import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../l10n/tr.dart';
import '../services/jam.dart';

/// Encodes the same invite shown to guests who type or paste their code.
class JamQrCode extends StatelessWidget {
  const JamQrCode({super.key, required this.code});

  final String code;

  @override
  Widget build(BuildContext context) => QrImageView(
    data: code,
    size: 176,
    padding: const EdgeInsets.all(26),
    backgroundColor: Colors.white,
    semanticsLabel: tr('Jam QR code'),
  );
}

/// Returns a code to the join form. The guest still chooses when to join.
class JamQrScanner extends StatefulWidget {
  const JamQrScanner({super.key});

  static bool get supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.macOS);

  @override
  State<JamQrScanner> createState() => _JamQrScannerState();
}

class _JamQrScannerState extends State<JamQrScanner> {
  final _camera = MobileScannerController(formats: [BarcodeFormat.qrCode]);
  late final AppLifecycleListener _lifecycle;
  bool _returned = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onInactive: () {
        if (_camera.value.hasCameraPermission) unawaited(_camera.stop());
      },
      onResume: () {
        final camera = _camera.value;
        if (!_returned && camera.hasCameraPermission && !camera.isStarting) {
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
    if (!mounted || _returned || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    for (final barcode in capture.barcodes) {
      final code = barcode.rawValue?.trim();
      if (barcode.format != BarcodeFormat.qrCode ||
          code == null ||
          decodeJamCode(code) == null) {
        continue;
      }
      _returned = true;
      unawaited(_camera.stop());
      Navigator.of(context).pop(code);
      return;
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr('Scan QR code'))),
    body: Column(
      children: [
        Expanded(
          child: MobileScanner(
            controller: _camera,
            onDetect: _detect,
            errorBuilder: (context, error) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  tr('Camera unavailable. You can still enter the Jam code.'),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(tr('Point your camera at the host’s Jam QR code.')),
          ),
        ),
      ],
    ),
  );
}

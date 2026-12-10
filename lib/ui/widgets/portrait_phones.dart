import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Keeps phones upright. Tablets (and an unfolded foldable) still turn.
class PortraitPhones extends StatefulWidget {
  const PortraitPhones({super.key, required this.child, this.enabled});
  final Widget child;

  /// Overrides "this is a phone or tablet", for tests.
  final bool? enabled;

  @override
  State<PortraitPhones> createState() => _PortraitPhonesState();
}

class _PortraitPhonesState extends State<PortraitPhones> {
  bool? _locked;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!(widget.enabled ?? (Platform.isAndroid || Platform.isIOS))) return;
    // The shorter side doesn't change when the device turns.
    final side = MediaQuery.sizeOf(context).shortestSide;
    // Not measured yet.
    if (side == 0) return;
    final phone = side < 600;
    if (phone == _locked) return;
    _locked = phone;
    SystemChrome.setPreferredOrientations(phone ? const [DeviceOrientation.portraitUp] : const []);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

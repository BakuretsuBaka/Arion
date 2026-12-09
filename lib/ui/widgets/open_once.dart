import 'package:flutter/material.dart';

/// True when the page on top is already [page]. Every page has the player bar,
/// so clicking the song's artist again would otherwise stack a copy of the page
/// you are looking at, and each copy has to be closed on its own.
bool isOnTop(NavigatorState navigator, String page) {
  var onTop = false;
  // popUntil that stops at once: the only way to ask for the top route.
  navigator.popUntil((route) {
    onTop = route.settings.name == page;
    return true;
  });
  return onTop;
}

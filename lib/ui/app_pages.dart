import 'package:flutter/material.dart';

/// Icons and names of the app's pages (ids as in SettingsService.pages).
const pageInfo = <String, (IconData, IconData, String)>{
  'home': (Icons.home_outlined, Icons.home_rounded, 'Home'),
  'discover': (Icons.explore_outlined, Icons.explore_rounded, 'Discover'),
  'search': (Icons.search_rounded, Icons.manage_search_rounded, 'Search'),
  'radio': (Icons.radio_outlined, Icons.radio_rounded, 'Radio'),
  'library': (Icons.library_music_outlined, Icons.library_music_rounded, 'Your Library'),
};

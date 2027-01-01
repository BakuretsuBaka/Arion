import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/track.dart';
import '../../l10n/tr.dart';
import '../../services/user_library.dart';
import 'track_actions.dart';
import 'tab_shell.dart';

/// The songs of a list picked with ⌘/Ctrl-click and Shift-click, like Spotify
/// on a computer. Right-click or drag them together.
class Selection extends ChangeNotifier {
  List<Track> _tracks = const [];
  List<Track> get tracks => _tracks;
  set tracks(List<Track> value) {
    _tracks = value;
    _chosen = null;
  }

  Playlist? playlist;
  final _ids = <String>{};
  String? _anchor;

  /// The press that landed on a song row, so it isn't taken for one elsewhere.
  int? _rowPointer;

  bool get isEmpty => _ids.isEmpty;
  bool contains(Track t) => _ids.contains(t.id);

  /// The picked songs, in the list's order.
  List<Track> get chosen => _chosen ??= () {
    final seen = <String>{};
    return List<Track>.unmodifiable([for (final t in tracks) if (_ids.contains(t.id) && seen.add(t.id)) t]);
  }();

  /// Kept until the list or what is picked changes: every picked row asks.
  List<Track>? _chosen;

  @override
  void notifyListeners() {
    _chosen = null;
    super.notifyListeners();
  }

  /// False for a plain click, which plays the song as usual.
  bool click(Track t, {required bool toggle, required bool range}) {
    if (range) {
      var from = tracks.indexWhere((x) => x.id == _anchor);
      final to = tracks.indexWhere((x) => x.id == t.id);
      if (from < 0 || to < 0) {
        _ids.add(t.id);
        _anchor = t.id;
      } else {
        if (!toggle) _ids.clear();
        if (from > to) {
          _ids.addAll([for (var i = to; i <= from; i++) tracks[i].id]);
        } else {
          _ids.addAll([for (var i = from; i <= to; i++) tracks[i].id]);
        }
      }
    } else if (toggle) {
      if (!_ids.remove(t.id)) _ids.add(t.id);
      _anchor = t.id;
    } else {
      _anchor = t.id;
      clear();
      return false;
    }
    notifyListeners();
    return true;
  }

  void selectAll() {
    _ids.addAll([for (final t in tracks) t.id]);
    notifyListeners();
  }

  void clear() {
    if (_ids.isEmpty) return;
    _ids.clear();
    notifyListeners();
  }
}

/// Lets the song rows under it be picked. [tracks] is the list in the order
/// shown (for Shift-click).
class SongSelection extends StatefulWidget {
  const SongSelection({super.key, required this.tracks, this.playlist, required this.child});
  final List<Track> tracks;
  final Playlist? playlist;
  final Widget child;

  static Selection? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Selected>()?.notifier;

  @override
  State<SongSelection> createState() => _SongSelectionState();
}

class _Selected extends InheritedNotifier<Selection> {
  const _Selected({required Selection selection, required super.child}) : super(notifier: selection);
}

class _SongSelectionState extends State<SongSelection> {
  final _selection = Selection();

  /// Where a mouse button went down, to tell a click from a drag (of the
  /// scroll bar, say).
  (int, Offset)? _press;

  /// Like a file manager: a click anywhere but on a song lets go of them,
  /// also on the sidebar or the player bar. Not one in a menu or dialog over
  /// the page. (A row hears of its press before this does.)
  void _onPointer(PointerEvent e) {
    if (e is PointerDownEvent) {
      final keys = HardwareKeyboard.instance;
      _press = !_selection.isEmpty && e.kind == PointerDeviceKind.mouse && e.buttons == kPrimaryButton &&
              !keys.isMetaPressed && !keys.isControlPressed && !keys.isShiftPressed &&
              onTop(context)
          ? (e.pointer, e.position)
          : null;
    } else if (e is PointerUpEvent) {
      final press = _press;
      _press = null;
      if (press == null || press.$1 != e.pointer || _selection._rowPointer == e.pointer) return;
      if ((e.position - press.$2).distance <= 8) _selection.clear();
    }
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    _selection.dispose();
    super.dispose();
  }

  /// Escape lets go of the songs, ⌘/Ctrl+A takes them all. Only once some are
  /// picked, so neither key is taken from anything else.
  bool _onKey(KeyEvent e) {
    if (e is! KeyDownEvent || _selection.isEmpty || !onTop(context)) return false;
    final keys = HardwareKeyboard.instance;
    if (e.logicalKey == LogicalKeyboardKey.escape) {
      _selection.clear();
      return true;
    }
    final typing = FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() != null;
    if (!typing && e.logicalKey == LogicalKeyboardKey.keyA && (keys.isMetaPressed || keys.isControlPressed)) {
      _selection.selectAll();
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    _selection
      ..tracks = widget.tracks
      ..playlist = widget.playlist;
    return _Selected(selection: _selection, child: widget.child);
  }
}

/// Marks a song row: a click on it is not a click elsewhere.
class SelectableRow extends StatelessWidget {
  const SelectableRow({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final selection = SongSelection.maybeOf(context);
    return Listener(onPointerDown: (e) => selection?._rowPointer = e.pointer, child: child);
  }
}

/// Dragging songs with the mouse shows your playlists to drop them on. Touch
/// keeps scrolling and swiping.
class SongDrag extends Draggable<List<Track>> {
  SongDrag({super.key, required List<Track> songs, required String label, required BuildContext context, required super.child})
      : super(
          data: songs,
          dragAnchorStrategy: pointerDragAnchorStrategy,
          feedback: _Dragged(label),
          onDragStarted: () => _DropList.show(context),
          // Not onDragEnd: that is skipped when the row has scrolled away.
          onDragCompleted: _DropList.hide,
          onDraggableCanceled: (_, _) => _DropList.hide(),
        );

  @override
  MultiDragGestureRecognizer createRecognizer(GestureMultiDragStartCallback onStart) => _MouseDrag()..onStart = onStart;
}

/// Starts only after a real movement, so a click that slips a pixel or two
/// still plays the song.
class _MouseDrag extends MultiDragGestureRecognizer {
  _MouseDrag()
      : super(
          debugOwner: null,
          supportedDevices: const {PointerDeviceKind.mouse},
          allowedButtonsFilter: (buttons) => buttons == kPrimaryButton,
        );

  @override
  MultiDragPointerState createNewPointerState(PointerDownEvent event) =>
      _MouseDragState(event.position, event.kind, gestureSettings);

  @override
  String get debugDescription => 'song drag';
}

class _MouseDragState extends MultiDragPointerState {
  _MouseDragState(super.initialPosition, super.kind, super.gestureSettings);

  @override
  void checkForResolutionAfterMove() {
    if (pendingDelta!.distance > 8) resolve(GestureDisposition.accepted);
  }

  @override
  void accepted(GestureMultiDragStartCallback starter) => starter(initialPosition);
}

class _Dragged extends StatelessWidget {
  const _Dragged(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.primary,
      elevation: 4,
      borderRadius: BorderRadius.circular(6),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 260),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: scheme.onPrimary, fontSize: 13)),
        ),
      ),
    );
  }
}

/// Liked Songs and your playlists, at the right edge while songs are dragged.
class _DropList {
  static OverlayEntry? _entry;

  static void show(BuildContext context) {
    hide();
    final user = context.read<UserLibrary>();
    final messenger = ScaffoldMessenger.of(context);
    void say(String text) {
      if (!messenger.mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text), behavior: SnackBarBehavior.floating));
    }
    Widget target(IconData icon, String name, void Function(List<Track>) add) => DragTarget<List<Track>>(
          onAcceptWithDetails: (d) => add(d.data),
          builder: (context, over, _) => ListTile(
            dense: true,
            tileColor: over.isEmpty ? null : Theme.of(context).colorScheme.primary.withValues(alpha: .25),
            leading: Icon(icon, size: 20),
            title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        );
    final entry = OverlayEntry(
      builder: (context) => Positioned(
        right: 12,
        top: 72,
        bottom: 112,
        width: 240,
        child: Align(
          alignment: Alignment.topRight,
          child: Material(
            color: Theme.of(context).colorScheme.surfaceContainerHigh,
            elevation: 8,
            borderRadius: BorderRadius.circular(8),
            clipBehavior: Clip.antiAlias,
            child: ListView(shrinkWrap: true, padding: const EdgeInsets.symmetric(vertical: 4), children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Text(tr('Add to playlist'), style: const TextStyle(fontWeight: FontWeight.w700)),
              ),
              target(Icons.favorite_rounded, tr('Liked Songs'), (songs) {
                final music = [for (final t in songs) if (!t.isPodcast) t];
                if (music.isEmpty) return;
                user.likeAll(music);
                say(tr('Added to Liked Songs'));
              }),
              for (final pl in user.orderedPlaylists)
                target(Icons.queue_music_rounded, pl.name, (songs) async => say(await addSongsTo(user, pl, songs))),
            ]),
          ),
        ),
      ),
    );
    _entry = entry;
    Overlay.of(context, rootOverlay: true).insert(entry);
  }

  static void hide() {
    _entry?.remove();
    _entry?.dispose();
    _entry = null;
  }
}

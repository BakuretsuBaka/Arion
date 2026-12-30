import 'package:flutter/material.dart';

import '../l10n/tr.dart';
import '../services/archive_upload.dart';

/// Where to upload, and for archive.org what its item says ([details]).
typedef UploadChoice = ({bool archive, ArchiveDetails? details, bool lyrics});

/// Asks before uploading. With both [catboxText] and [draft] there is a choice
/// of where to.
class UploadDialog extends StatefulWidget {
  const UploadDialog({super.key, required this.title, this.notes = const [], this.catboxName = 'catbox.moe', this.catboxText, this.draft, this.archive = false, this.offerLyrics = false});

  final String title;
  final List<String> notes;
  final String catboxName;
  final String? catboxText;
  final ArchiveDetails? draft;

  /// Which is picked at first, when both are there.
  final bool archive;

  /// Whether lyrics can go to archive.org too; they do unless unticked.
  final bool offerLyrics;

  @override
  State<UploadDialog> createState() => _UploadDialogState();
}

class _UploadDialogState extends State<UploadDialog> {
  late bool _archive = widget.draft != null && (widget.archive || widget.catboxText == null);
  late final _title = TextEditingController(text: widget.draft?.title);
  late final _address = TextEditingController(text: widget.draft?.identifier);
  late final _description = TextEditingController(text: widget.draft?.description);
  late final _tags = TextEditingController(text: widget.draft?.tags.join(', '));
  late final _creator = TextEditingController(text: widget.draft?.creator);
  late final _date = TextEditingController(text: widget.draft?.date);

  bool _lyrics = true;

  /// The address follows the title until it is typed over.
  bool _ownAddress = false;

  @override
  void dispose() {
    for (final c in [_title, _address, _description, _tags, _creator, _date]) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _ready => !_archive || _title.text.trim().isNotEmpty && ArchiveUpload.validIdentifier(_address.text.trim());

  void _done() => Navigator.pop<UploadChoice>(context, (
    archive: _archive,
    lyrics: _archive && widget.offerLyrics && _lyrics,
    details: !_archive
        ? null
        : ArchiveDetails(
            title: _title.text.trim(),
            identifier: _address.text.trim(),
            description: _description.text.trim(),
            tags: [
              for (final tag in _tags.text.split(','))
                if (tag.trim().isNotEmpty) tag.trim(),
            ],
            creator: _creator.text.trim(),
            date: _date.text.trim(),
          ),
  ));

  Widget _field(TextEditingController controller, String label, {int lines = 1, void Function(String)? onChanged, String? prefix, String? error}) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: TextField(
      controller: controller,
      minLines: 1,
      maxLines: lines,
      onChanged: onChanged,
      decoration: InputDecoration(labelText: label, prefixText: prefix, errorText: error, border: const OutlineInputBorder(), isDense: true),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final note = TextStyle(color: scheme.onSurfaceVariant, fontSize: 13);
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (widget.catboxText != null && widget.draft != null) ...[
              SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: false, label: Text(widget.catboxName)),
                  const ButtonSegment(value: true, label: Text('archive.org')),
                ],
                selected: {_archive},
                onSelectionChanged: (v) => setState(() => _archive = v.first),
              ),
              const SizedBox(height: 16),
            ],
            for (final text in widget.notes) Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(text)),
            if (!_archive)
              Text(widget.catboxText!)
            else ...[
              Text(tr('This makes a public page in archive.org’s Community audio that anyone can find. It shows your archive.org email address. Arion can’t delete it again. Only upload music you are allowed to share.')),
              _field(_title, tr('Title'), onChanged: (v) => setState(() {
                if (!_ownAddress) _address.text = ArchiveUpload.identifierFor(v.trim());
              })),
              _field(_address, tr('Page address'), prefix: 'archive.org/details/', onChanged: (_) => setState(() => _ownAddress = true),
                  error: ArchiveUpload.validIdentifier(_address.text.trim()) ? null : tr('At least 5 letters, digits, dots, dashes or underscores')),
              _field(_creator, tr('Creator')),
              _field(_description, tr('Description'), lines: 5),
              _field(_tags, tr('Tags, separated by commas'), lines: 3),
              _field(_date, tr('Date')),
              if (widget.offerLyrics)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(tr('Add lyrics')),
                  value: _lyrics,
                  onChanged: (v) => setState(() => _lyrics = v ?? true),
                ),
              const SizedBox(height: 8),
              Text(tr('A new page can take a few minutes to show everything.'), style: note),
            ],
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
        FilledButton(onPressed: _ready ? _done : null, child: Text(tr('Upload'))),
      ],
    );
  }
}

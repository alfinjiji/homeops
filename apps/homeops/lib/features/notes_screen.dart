import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/models.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

class NotesScreen extends StatefulWidget {
  final ApiClient api;
  const NotesScreen({super.key, required this.api});

  @override
  State<NotesScreen> createState() => _NotesScreenState();
}

class _NotesScreenState extends State<NotesScreen> {
  late Future<List<Note>> _future;
  String _search = '';

  @override
  void initState() {
    super.initState();
    _future = widget.api.getNotes();
  }

  final _searchCtrl = TextEditingController();

  void _reload() {
    setState(() {
      _future = widget.api.getNotes(search: _search);
    });
  }

  void _runSearch(String value) {
    _search = value;
    _reload();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final wide = context.isWide;
    return Scaffold(
      body: Column(
        children: [
          PageHeaderBar(
            child: Column(
              children: [
                PageHeader(
                  title: 'Notes',
                  subtitle: 'Shared with your household · pinned first.',
                  actions: [
                    if (wide)
                      FilledButton.icon(
                        onPressed: () => _editDialog(null),
                        icon: const Icon(Icons.add, size: 18),
                        label: const Text('New note'),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _searchCtrl,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search),
                    hintText: 'Search notes, then press Enter',
                    suffixIcon: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _searchCtrl,
                      builder: (_, value, _) => value.text.isEmpty
                          ? const SizedBox.shrink()
                          : IconButton(
                              icon: const Icon(Icons.close),
                              tooltip: 'Clear search',
                              onPressed: () {
                                _searchCtrl.clear();
                                _runSearch('');
                              },
                            ),
                    ),
                  ),
                  onSubmitted: _runSearch,
                ),
              ],
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () async {
                _reload();
                await _future;
              },
              child: AsyncBody<List<Note>>(
                future: _future,
                isEmpty: (n) => n.isEmpty,
                empty: _search.isEmpty
                    ? EmptyState(
                        icon: Icons.note_alt_outlined,
                        title: 'No notes yet',
                        message: 'Write down the stuff everyone forgets — contacts, instructions, ideas.',
                        actionLabel: 'Write a note',
                        onAction: () => _editDialog(null),
                      )
                    : const EmptyState(
                        icon: Icons.search_off,
                        title: 'No matches',
                        message: 'No notes match your search.',
                      ),
                onRetry: _reload,
                builder: (context, notes) => PageList(
                  children: [
                    const SizedBox(height: 4),
                    // Columns with natural card heights, so short notes do
                    // not leave voids and long ones are not clipped.
                    LayoutBuilder(
                      builder: (context, c) {
                        final cols = c.maxWidth >= 840
                            ? 3
                            : (c.maxWidth >= 540 ? 2 : 1);
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (var col = 0; col < cols; col++) ...[
                              if (col > 0) const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    for (
                                      var i = col;
                                      i < notes.length;
                                      i += cols
                                    )
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: 12,
                                        ),
                                        child: _noteCard(notes[i]),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
      floatingActionButton: wide
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _editDialog(null),
              icon: const Icon(Icons.add),
              label: const Text('New note'),
            ),
    );
  }

  Widget _noteCard(Note n) {
    return Card(
      child: InkWell(
        onTap: () => _editDialog(n),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      n.title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (n.pinned)
                    Icon(
                      Icons.push_pin,
                      size: 18,
                      color: context.colors.info,
                      semanticLabel: 'Pinned',
                    ),
                ],
              ),
              if (n.body.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  n.body,
                  style: const TextStyle(height: 1.4),
                  maxLines: 8,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
              if (n.tags.isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final t in n.tags)
                      StatusPill(label: t, color: context.colors.muted),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              Text(
                'Updated ${formatDate(n.updatedAt)}',
                style: context.caption.copyWith(fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _editDialog(Note? existing) async {
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final bodyCtrl = TextEditingController(text: existing?.body ?? '');
    final tagsCtrl = TextEditingController(
      text: (existing?.tags ?? []).join(', '),
    );
    var pinned = existing?.pinned ?? false;
    bool busy = false;
    String? dialogError;

    List<String> parseTags() => tagsCtrl.text
        .split(',')
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList();

    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: Text(existing == null ? 'New note' : 'Edit note'),
          content: DialogBody(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(top: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: titleCtrl,
                    decoration: const InputDecoration(labelText: 'Title'),
                    autofocus: existing == null,
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: bodyCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Body',
                      alignLabelWithHint: true,
                      hintText: 'Write something…',
                    ),
                    minLines: 3,
                    maxLines: 8,
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: tagsCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Tags',
                      hintText: 'comma, separated',
                    ),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Pin to top'),
                    value: pinned,
                    onChanged: busy ? null : (v) => setLocal(() => pinned = v),
                  ),
                  if (dialogError != null) ...[
                    const SizedBox(height: 8),
                    InlineError(dialogError!),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            if (existing != null)
              TextButton(
                onPressed: busy
                    ? null
                    : () async {
                        final sure = await confirmDialog(
                          context,
                          title: 'Archive this note?',
                          message:
                              '“${existing.title}” will be removed from the notes list.',
                          actionLabel: 'Archive',
                          destructive: true,
                        );
                        if (!sure || !context.mounted) return;
                        setLocal(() {
                          busy = true;
                          dialogError = null;
                        });
                        try {
                          await widget.api.archiveNote(existing.id);
                          if (context.mounted) Navigator.pop(context, true);
                        } catch (e) {
                          setLocal(() {
                            busy = false;
                            dialogError = friendlyError(e);
                          });
                        }
                      },
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.error,
                ),
                child: const Text('Archive'),
              ),
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      if (titleCtrl.text.trim().isEmpty) {
                        setLocal(() => dialogError = 'Title is required');
                        return;
                      }
                      setLocal(() {
                        busy = true;
                        dialogError = null;
                      });
                      try {
                        final payload = <String, Object?>{
                          'title': titleCtrl.text.trim(),
                          'body': bodyCtrl.text,
                          'tags': parseTags(),
                          'pinned': pinned,
                        };
                        if (existing == null) {
                          await widget.api.createNote(payload);
                        } else {
                          await widget.api.patchNote(existing.id, payload);
                        }
                        if (context.mounted) Navigator.pop(context, true);
                      } catch (e) {
                        setLocal(() {
                          busy = false;
                          dialogError = friendlyError(e);
                        });
                      }
                    },
              child: busy ? const BusyIndicator() : const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (ok == true && mounted) _reload();
  }
}

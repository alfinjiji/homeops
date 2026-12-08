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

  void _reload() =>
      setState(() {
        _future = widget.api.getNotes(search: _search);
      });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Notes',
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                const Text('Shared household notes · pinned first.',
                    style: TextStyle(color: kText3, fontSize: 13)),
                const SizedBox(height: 12),
                TextField(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'Search notes',
                  ),
                  onSubmitted: (v) {
                    _search = v;
                    _reload();
                  },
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
                empty: const EmptyState(
                  icon: Icons.note_alt_outlined,
                  title: 'No notes yet',
                  message: 'Write down the stuff everyone forgets — contacts, instructions, ideas.',
                ),
                onRetry: _reload,
                builder: (context, notes) {
                  final width = MediaQuery.of(context).size.width;
                  final cols = width >= 1100 ? 3 : (width >= 720 ? 2 : 1);
                  return GridView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: cols,
                      crossAxisSpacing: 12,
                      mainAxisSpacing: 12,
                      childAspectRatio: cols == 1 ? 2.6 : 1.6,
                    ),
                    itemCount: notes.length,
                    itemBuilder: (_, i) => _noteCard(notes[i]),
                  );
                },
              ),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _editDialog(null),
        icon: const Icon(Icons.add),
        label: const Text('New note'),
      ),
    );
  }

  Widget _noteCard(Note n) {
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _editDialog(n),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(n.title,
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                  ),
                  if (n.pinned) const StatusPill(label: 'Pinned', color: kSuccess),
                ],
              ),
              const SizedBox(height: 6),
              Expanded(
                child: Text(
                  n.body,
                  style: const TextStyle(color: kText2),
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (n.tags.isNotEmpty)
                Wrap(
                  spacing: 6,
                  children: n.tags
                      .map((t) => Chip(
                            label: Text(t, style: const TextStyle(fontSize: 12)),
                            visualDensity: VisualDensity.compact,
                          ))
                      .toList(),
                ),
              const SizedBox(height: 6),
              Text('Updated ${formatDate(n.updatedAt)}',
                  style: const TextStyle(color: kText3, fontSize: 12)),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _editDialog(Note? existing) async {
    final titleCtrl = TextEditingController(text: existing?.title ?? '');
    final bodyCtrl = TextEditingController(text: existing?.body ?? '');
    final tagsCtrl = TextEditingController(text: (existing?.tags ?? []).join(', '));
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
      builder: (_) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: Text(existing == null ? 'New note' : 'Edit note'),
          content: SingleChildScrollView(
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
                      hintText: 'comma, separated'),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Pin to top'),
                  value: pinned,
                  onChanged: busy ? null : (v) => setLocal(() => pinned = v),
                ),
                if (dialogError != null) ...[
                  const SizedBox(height: 8),
                  Text(dialogError!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
                ],
              ],
            ),
          ),
          actions: [
            if (existing != null)
              TextButton(
                onPressed: busy
                    ? null
                    : () async {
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
                            dialogError =
                                e is ApiException ? e.message : e.toString();
                          });
                        }
                      },
                child: const Text('Archive', style: TextStyle(color: kDanger)),
              ),
            TextButton(
                onPressed: busy ? null : () => Navigator.pop(context, false),
                child: const Text('Cancel')),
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
                          dialogError =
                              e is ApiException ? e.message : e.toString();
                        });
                      }
                    },
              child: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (ok == true && mounted) _reload();
  }
}

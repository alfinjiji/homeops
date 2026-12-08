import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/models.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

class RemindersScreen extends StatefulWidget {
  final ApiClient api;
  const RemindersScreen({super.key, required this.api});

  @override
  State<RemindersScreen> createState() => _RemindersScreenState();
}

class _RemindersScreenState extends State<RemindersScreen> {
  late Future<List<Reminder>> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.api.getReminders();
  }

  void _reload() {
    setState(() {
      _future = widget.api.getReminders();
    });
  }

  Color _kindColor(String kind) => switch (kind) {
        'bill' => kDanger,
        'expiry' => kWarn,
        'low_stock' => kDanger,
        'server' => kLink,
        _ => kText2,
      };

  String _kindLabel(String kind) => switch (kind) {
        'bill' => 'Bill',
        'expiry' => 'Expiry',
        'low_stock' => 'Low stock',
        'server' => 'Server',
        _ => 'Reminder',
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Reminders',
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
                SizedBox(height: 2),
                Text('Bill due dates, expiries and low stock — also sent to your phone and Telegram.',
                    style: TextStyle(color: kText3, fontSize: 13)),
              ],
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () async {
                _reload();
                await _future;
              },
              child: AsyncBody<List<Reminder>>(
                future: _future,
                isEmpty: (r) => r.isEmpty,
                empty: const EmptyState(
                  icon: Icons.notifications_none,
                  title: 'All caught up',
                  message: 'No open reminders. Bill due dates, expiries and low stock will appear here.',
                ),
                onRetry: _reload,
                builder: (context, reminders) {
                  return ListView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                    children: [
                      Card(
                        child: Column(
                          children: [
                            for (var i = 0; i < reminders.length; i++) ...[
                              if (i > 0) const Divider(height: 1),
                              _tile(reminders[i]),
                            ],
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _newReminderDialog,
        icon: const Icon(Icons.add_alert_outlined),
        label: const Text('New reminder'),
      ),
    );
  }

  Widget _tile(Reminder r) {
    final snoozed = r.status == 'snoozed';
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(r.title,
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
              ),
              StatusPill(label: snoozed ? 'Snoozed' : _kindLabel(r.kind), color: _kindColor(r.kind)),
            ],
          ),
          if (r.body != null && r.body!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(r.body!, style: const TextStyle(color: kText2)),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              r.scheduledFor == null
                  ? ''
                  : snoozed
                      ? 'Snoozed until ${formatDate(r.snoozedUntil)}'
                      : 'Scheduled ${formatDate(r.scheduledFor)}',
              style: const TextStyle(color: kText3, fontSize: 13),
            ),
          ),
          Row(
            children: [
              TextButton(
                onPressed: () => _act(r, complete: true),
                child: const Text('Complete'),
              ),
              TextButton(
                onPressed: () => _snoozeMenu(r),
                child: const Text('Snooze'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _act(Reminder r, {required bool complete}) async {
    try {
      await widget.api.completeReminder(r.id);
      if (!mounted) return;
      _reload();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not complete: $e')));
      }
    }
  }

  Future<void> _snoozeMenu(Reminder r) async {
    final days = await showAppModal<int>(
      context,
      (_) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: const Text('Snooze 1 day'), onTap: () => Navigator.pop(context, 1)),
            ListTile(title: const Text('Snooze 1 week'), onTap: () => Navigator.pop(context, 7)),
            ListTile(title: const Text('Snooze 30 days'), onTap: () => Navigator.pop(context, 30)),
          ],
        ),
      ),
    );
    if (days == null || !mounted) return;
    try {
      await widget.api.snoozeReminder(r.id, days: days);
      _reload();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not snooze: $e')));
      }
    }
  }

  Future<void> _newReminderDialog() async {
    final titleCtrl = TextEditingController();
    DateTime date = DateTime.now().add(const Duration(days: 1));
    TimeOfDay time = const TimeOfDay(hour: 9, minute: 0);
    bool busy = false;
    String? dialogError;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: const Text('New reminder'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleCtrl,
                decoration: const InputDecoration(labelText: 'Title'),
                autofocus: true,
              ),
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.calendar_today_outlined),
                title: const Text('Date'),
                subtitle: Text(formatDate(date)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  final p = await showDatePicker(
                    context: context,
                    initialDate: date,
                    firstDate: DateTime.now(),
                    lastDate: DateTime.now().add(const Duration(days: 3650)),
                  );
                  if (p != null) setLocal(() => date = p);
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.schedule_outlined),
                title: const Text('Time'),
                subtitle: Text(time.format(context)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  final p = await showTimePicker(context: context, initialTime: time);
                  if (p != null) setLocal(() => time = p);
                },
              ),
              if (dialogError != null) ...[
                const SizedBox(height: 8),
                Text(dialogError!,
                    style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
            ],
          ),
          actions: [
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
                      final when = DateTime(
                          date.year, date.month, date.day, time.hour, time.minute);
                      try {
                        await widget.api.createReminder({
                          'title': titleCtrl.text.trim(),
                          'scheduled_for': when.toUtc().toIso8601String(),
                        });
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
                  : const Text('Create'),
            ),
          ],
        ),
      ),
    );
    if (ok == true && mounted) _reload();
  }
}

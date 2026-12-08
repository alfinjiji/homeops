import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/models.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

class RemindersScreen extends StatefulWidget {
  final ApiClient api;

  /// Lets the shell refresh its badge.
  final VoidCallback? onChanged;
  const RemindersScreen({super.key, required this.api, this.onChanged});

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

  (IconData, Color, String) _kind(String kind) {
    final colors = context.colors;
    return switch (kind) {
      'bill' => (Icons.receipt_long_outlined, colors.danger, 'Bill'),
      'expiry' => (Icons.schedule_outlined, colors.warning, 'Expiry'),
      'low_stock' => (Icons.inventory_2_outlined, colors.warning, 'Low stock'),
      'server' => (Icons.dns_outlined, colors.info, 'Server'),
      _ => (Icons.notifications_outlined, colors.info, 'Reminder'),
    };
  }

  @override
  Widget build(BuildContext context) {
    final wide = context.isWide;
    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeaderBar(
            maxWidth: kFormWidth,
            child: PageHeader(
              title: 'Reminders',
              subtitle: 'Also sent to your phone and Telegram.',
              actions: [
                if (wide)
                  FilledButton.icon(
                    onPressed: _newReminderDialog,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('New reminder'),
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
              child: AsyncBody<List<Reminder>>(
                future: _future,
                isEmpty: (r) => r.isEmpty,
                empty: const EmptyState(
                  icon: Icons.notifications_none,
                  title: 'All caught up',
                  message: 'No open reminders. Bill due dates, expiries and low stock will appear here.',
                ),
                onRetry: _reload,
                builder: (context, reminders) => PageList(
                  maxWidth: kFormWidth,
                  children: [
                    GroupCard(children: reminders.map(_tile).toList()),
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
              onPressed: _newReminderDialog,
              icon: const Icon(Icons.add_alert_outlined),
              label: const Text('New reminder'),
            ),
    );
  }

  Widget _tile(Reminder r) {
    final snoozed = r.status == 'snoozed';
    final (icon, color, label) = _kind(r.kind);
    final when = snoozed
        ? 'Snoozed until ${formatDate(r.snoozedUntil)}'
        : r.scheduledFor == null
        ? null
        : 'Scheduled ${formatDate(r.scheduledFor!.toLocal())}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IconBadge(icon, color: color),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        r.title,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    StatusPill(
                      label: snoozed ? 'Snoozed' : label,
                      color: snoozed ? context.colors.muted : color,
                    ),
                  ],
                ),
                if (r.body != null && r.body!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(r.body!),
                ],
                if (when != null) ...[
                  const SizedBox(height: 2),
                  Text(when, style: context.caption),
                ],
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => _complete(r),
                      icon: const Icon(Icons.check, size: 18),
                      label: const Text('Complete'),
                    ),
                    TextButton.icon(
                      onPressed: () => _snoozeMenu(r),
                      icon: const Icon(Icons.snooze, size: 18),
                      label: const Text('Snooze'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _complete(Reminder r) async {
    try {
      await widget.api.completeReminder(r.id);
      if (!mounted) return;
      _reload();
      widget.onChanged?.call();
    } catch (e) {
      if (mounted) {
        showSnack(context, 'Could not complete. ${friendlyError(e)}');
      }
    }
  }

  Future<void> _snoozeMenu(Reminder r) async {
    final days = await showAppModal<int>(
      context,
      (sheet) => ModalBody(
        title: 'Snooze reminder',
        subtitle: r.title,
        children: [
          for (final (value, label) in const [
            (1, '1 day'),
            (7, '1 week'),
            (30, '30 days'),
          ])
            ListTile(
              leading: const Icon(Icons.snooze),
              title: Text(label),
              onTap: () => Navigator.pop(sheet, value),
            ),
        ],
      ),
    );
    if (days == null || !mounted) return;
    try {
      await widget.api.snoozeReminder(r.id, days: days);
      if (!mounted) return;
      showSnack(
        context,
        'Snoozed. It returns on ${formatDate(DateTime.now().add(Duration(days: days)))}.',
      );
      _reload();
      widget.onChanged?.call();
    } catch (e) {
      if (mounted) showSnack(context, 'Could not snooze. ${friendlyError(e)}');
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
      barrierDismissible: false,
      builder: (_) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: const Text('New reminder'),
          content: DialogBody(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(top: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: titleCtrl,
                    decoration: const InputDecoration(labelText: 'Title'),
                    autofocus: true,
                  ),
                  const SizedBox(height: 14),
                  PickerField(
                    label: 'Date',
                    value: formatDate(date),
                    onTap: () async {
                      final p = await showDatePicker(
                        context: context,
                        initialDate: date,
                        firstDate: DateTime.now(),
                        lastDate: DateTime.now().add(
                          const Duration(days: 3650),
                        ),
                      );
                      if (p != null) setLocal(() => date = p);
                    },
                  ),
                  const SizedBox(height: 14),
                  PickerField(
                    label: 'Time',
                    value: time.format(context),
                    icon: Icons.schedule_outlined,
                    onTap: () async {
                      final p = await showTimePicker(
                        context: context,
                        initialTime: time,
                      );
                      if (p != null) setLocal(() => time = p);
                    },
                  ),
                  if (dialogError != null) ...[
                    const SizedBox(height: 12),
                    InlineError(dialogError!),
                  ],
                ],
              ),
            ),
          ),
          actions: [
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
                      final when = DateTime(
                        date.year,
                        date.month,
                        date.day,
                        time.hour,
                        time.minute,
                      );
                      try {
                        await widget.api.createReminder({
                          'title': titleCtrl.text.trim(),
                          'scheduled_for': when.toUtc().toIso8601String(),
                        });
                        if (context.mounted) Navigator.pop(context, true);
                      } catch (e) {
                        setLocal(() {
                          busy = false;
                          dialogError = friendlyError(e);
                        });
                      }
                    },
              child: busy ? const BusyIndicator() : const Text('Create'),
            ),
          ],
        ),
      ),
    );
    if (ok == true && mounted) {
      _reload();
      widget.onChanged?.call();
    }
  }
}

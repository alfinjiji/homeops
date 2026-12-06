import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/local_notifications.dart';
import '../src/models.dart';
import '../src/nav.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

class DashboardScreen extends StatefulWidget {
  final ApiClient api;
  final LocalNotifications notifications;
  final void Function(AppScreen) onGo;
  final void Function(String billId) onOpenBill;

  const DashboardScreen({
    super.key,
    required this.api,
    required this.notifications,
    required this.onGo,
    required this.onOpenBill,
  });

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  late Future<Dashboard> _future;
  late Future<List<Note>> _notesPreview;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _future = widget.api.getDashboard();
    _notesPreview = widget.api.getNotes();
    _error = null;
    unawaited(_scheduleLocal());
  }

  Future<void> _scheduleLocal() async {
    try {
      final reminders = await widget.api.getReminders();
      await widget.notifications.scheduleReminders([
        for (final r in reminders)
          if (r.scheduledFor != null)
            (id: r.id, title: r.title, body: r.body, when: r.scheduledFor!),
      ]);
    } catch (_) {
      // best-effort; inbox remains authoritative
    }
  }

  Future<void> _refresh() async {
    setState(_load);
    await _future;
  }

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    return RefreshIndicator(
      onRefresh: _refresh,
      child: AsyncBody<Dashboard>(
        future: _future,
        isEmpty: (d) =>
            d.counts.values.every((c) => c == 0) &&
            d.upcomingBills.isEmpty &&
            d.recentPayments.isEmpty,
        empty: EmptyState(
          icon: Icons.check_circle_outline,
          title: 'Nothing needs attention',
          message: 'No overdue bills, low stock or expiries. Nice.',
          actionLabel: 'Add a bill',
          onAction: () => widget.onGo(AppScreen.bills),
        ),
        onRetry: () => setState(_load),
        builder: (context, d) {
          final todayLocal = d.today ?? today;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                'Good ${today.hour < 12 ? 'morning' : today.hour < 17 ? 'afternoon' : 'evening'}',
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 2),
              Text('HomeOps at a glance · ${formatDate(todayLocal)}',
                  style: const TextStyle(color: kText3, fontSize: 13)),
              const SizedBox(height: 14),
              GridView.count(
                crossAxisCount: MediaQuery.of(context).size.width >= 720 ? 4 : 2,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                crossAxisSpacing: 10,
                mainAxisSpacing: 10,
                childAspectRatio:
                    MediaQuery.of(context).size.width >= 720 ? 2.2 : 1.7,
                children: [
                  _kpi('Overdue', d.count('overdue_bills'), kDanger),
                  _kpi('Due this week', d.count('due_this_week'), null),
                  _kpi('Expiring soon', d.count('expiring_soon') + d.count('expired_items'), null),
                  _kpi('Low stock', d.count('low_stock_items'), null),
                ],
              ),
              const SectionLabel('Needs attention'),
              Card(
                child: Column(
                  children: [
                    for (final o in d.upcomingBills.where((o) => o.isOverdue))
                      ListTile(
                        title: Text(o.billName ?? 'Bill'),
                        subtitle: Text('Due ${formatDate(o.dueDate)} · ${dueLabel(o.dueDate, todayLocal)}'),
                        trailing: Text(formatMoney(o.expectedCents, o.currency ?? 'INR'),
                            style: const TextStyle(fontWeight: FontWeight.w600, color: kDanger)),
                        onTap: () => widget.onOpenBill(o.billId),
                      ),
                    if (d.count('expiring_soon') + d.count('expired_items') > 0)
                      ListTile(
                        title: const Text('Groceries expiring'),
                        subtitle: Text(
                            '${d.count('expired_items')} expired · ${d.count('expiring_soon')} expiring soon'),
                        trailing: const StatusPill(label: 'Check fridge', color: kWarn),
                        onTap: () => widget.onGo(AppScreen.grocery),
                      ),
                    if (d.count('low_stock_items') > 0)
                      ListTile(
                        title: const Text('Low stock'),
                        subtitle: Text('${d.count('low_stock_items')} item(s) below minimum'),
                        trailing: const StatusPill(label: 'Pantry', color: kDanger),
                        onTap: () => widget.onGo(AppScreen.grocery),
                      ),
                    if (d.count('open_reminders') > 0)
                      ListTile(
                        title: const Text('Open reminders'),
                        subtitle: Text('${d.count('open_reminders')} waiting in your inbox'),
                        onTap: () => widget.onGo(AppScreen.reminders),
                      ),
                  ],
                ),
              ),
              if (d.upcomingBills.where((o) => !o.isOverdue).isNotEmpty) ...[
                const SectionLabel('Due soon'),
                Card(
                  child: Column(
                    children: [
                      for (final o in d.upcomingBills.where((o) => !o.isOverdue))
                        ListTile(
                          title: Text(o.billName ?? 'Bill'),
                          subtitle: Text(dueLabel(o.dueDate, todayLocal)),
                          trailing: Text(formatMoney(o.expectedCents, o.currency ?? 'INR'),
                              style: const TextStyle(fontWeight: FontWeight.w600)),
                          onTap: () => widget.onOpenBill(o.billId),
                        ),
                    ],
                  ),
                ),
              ],
              if (d.recentPayments.isNotEmpty) ...[
                const SectionLabel('Recent payments'),
                Card(
                  child: Column(
                    children: [
                      for (final o in d.recentPayments)
                        ListTile(
                          title: Text('${o.billName ?? 'Bill'} paid'),
                          subtitle: Text(formatDate(o.paidAt)),
                          trailing: Text(formatMoney(o.paidCents, o.currency ?? 'INR'),
                              style: const TextStyle(fontWeight: FontWeight.w600)),
                          onTap: () => widget.onOpenBill(o.billId),
                        ),
                    ],
                  ),
                ),
              ],
              const SectionLabel('Quick links'),
              Row(
                children: [
                  Expanded(
                    child: _quickLink(
                      'Shopping list',
                      () => widget.onGo(AppScreen.shopping),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _quickLink('Notes', () => widget.onGo(AppScreen.notes)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              FutureBuilder<List<Note>>(
                future: _notesPreview,
                builder: (context, snap) {
                  final notes = snap.data;
                  if (notes == null || notes.isEmpty) return const SizedBox.shrink();
                  final first = notes.firstWhere((n) => n.pinned, orElse: () => notes.first);
                  return Text('Pinned note: ${first.title}',
                      style: const TextStyle(color: kText3, fontSize: 13));
                },
              ),
              if (_error != null) Text(_error!, style: const TextStyle(color: kDanger)),
            ],
          );
        },
      ),
    );
  }

  Widget _kpi(String label, int n, Color? color) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text('$n',
                style: TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w600,
                    color: color ?? Theme.of(context).colorScheme.onSurface)),
            Text(label,
                style: const TextStyle(color: kText3, fontSize: 13),
                maxLines: 1,
                overflow: TextOverflow.ellipsis),
          ],
        ),
      ),
    );
  }

  Widget _quickLink(String title, VoidCallback onTap) {
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        ),
      ),
    );
  }
}

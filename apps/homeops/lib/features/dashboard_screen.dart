import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/local_notifications.dart';
import '../src/models.dart';
import '../src/nav.dart';
import '../src/theme.dart';
import '../src/widgets.dart';
import 'bill_forms.dart';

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

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _future = widget.api.getDashboard();
    _notesPreview = widget.api.getNotes().catchError((_) => <Note>[]);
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
    final now = DateTime.now();
    return RefreshIndicator(
      onRefresh: _refresh,
      child: AsyncBody<Dashboard>(
        future: _future,
        isEmpty: (d) =>
            d.counts.values.every((c) => c == 0) &&
            d.upcomingBills.isEmpty &&
            d.billsDue.isEmpty &&
            d.recentPayments.isEmpty &&
            d.billsOverview.isEmpty,
        empty: EmptyState(
          icon: Icons.check_circle_outline,
          title: 'Nothing needs attention',
          message: 'No overdue bills, low stock or expiries. Nice.',
          actionLabel: 'Add a bill',
          onAction: () => widget.onGo(AppScreen.bills),
        ),
        onRetry: () => setState(_load),
        builder: (context, d) => _content(context, d, now),
      ),
    );
  }

  Widget _content(BuildContext context, Dashboard d, DateTime now) {
    final colors = context.colors;
    final today = d.today ?? now;
    final greeting = now.hour < 12
        ? 'morning'
        : now.hour < 17
        ? 'afternoon'
        : 'evening';
    // One row per bill; what is overdue is folded into that row.
    final dueBills = d.billsDue;
    final anyOverdue = dueBills.any((b) => b.hasOverdue);
    final expired = d.count('expired_items');
    final expiring = d.count('expiring_soon');
    final low = d.count('low_stock_items');
    final reminders = d.count('open_reminders');

    final attention = <Widget>[
      if (expired + expiring > 0)
        _row(
          icon: Icons.schedule_outlined,
          color: colors.warning,
          title: 'Groceries expiring',
          subtitle: '$expired expired · $expiring expiring soon',
          onTap: () => widget.onGo(AppScreen.grocery),
        ),
      if (low > 0)
        _row(
          icon: Icons.inventory_2_outlined,
          color: colors.warning,
          title: 'Running low',
          subtitle: '$low ${low == 1 ? 'item' : 'items'} below minimum',
          onTap: () => widget.onGo(AppScreen.grocery),
        ),
      if (reminders > 0)
        _row(
          icon: Icons.notifications_outlined,
          color: colors.info,
          title: 'Open reminders',
          subtitle: '$reminders waiting in your inbox',
          onTap: () => widget.onGo(AppScreen.reminders),
        ),
    ];

    final stats = [
      _kpi(
        'Overdue',
        d.count('overdue_bills'),
        Icons.error_outline,
        colors.danger,
        AppScreen.bills,
      ),
      _kpi(
        'Due this week',
        d.count('due_this_week'),
        Icons.event_outlined,
        colors.info,
        AppScreen.bills,
      ),
      _kpi(
        'Expiring soon',
        expiring + expired,
        Icons.schedule_outlined,
        colors.warning,
        AppScreen.grocery,
      ),
      _kpi(
        'Low stock',
        low,
        Icons.inventory_2_outlined,
        colors.warning,
        AppScreen.grocery,
      ),
    ];

    final dueSection = <Widget>[
      if (dueBills.isNotEmpty) ...[
        const SectionLabel('Due soon'),
        GroupCard(
          children: [for (final b in dueBills) _dueRow(b, today, colors)],
        ),
      ],
    ];

    return PageList(
      children: [
        PageHeader(
          title: 'Good $greeting',
          subtitle: 'Your household at a glance · ${formatDate(today)}',
        ),
        const SizedBox(height: 20),
        LayoutBuilder(
          builder: (context, c) {
            final columns = c.maxWidth >= 640 ? 4 : 2;
            final width = (c.maxWidth - 12 * (columns - 1)) / columns;
            return Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final s in stats) SizedBox(width: width, child: s),
              ],
            );
          },
        ),
        // Overdue money comes first: with something overdue, Due soon leads.
        if (anyOverdue) ...dueSection,
        // Overdue bills live in "Due soon", so with nothing else to flag this
        // card is left out rather than claim that nothing is overdue.
        if (attention.isNotEmpty || !anyOverdue) ...[
          const SectionLabel('Needs attention'),
          GroupCard(
            children: attention.isEmpty
                ? [
                    ListTile(
                      leading: IconBadge(
                        Icons.check_circle_outline,
                        color: colors.success,
                      ),
                      title: const Text('All clear'),
                      subtitle: const Text('Nothing is overdue or running low.'),
                    ),
                  ]
                : attention,
          ),
        ],
        if (!anyOverdue) ...dueSection,
        SectionLabel(
          'Bills last paid',
          trailing: TextButton(
            onPressed: () => widget.onGo(AppScreen.utilities),
            child: const Text('Utilities'),
          ),
        ),
        GroupCard(
          children: [
            if (d.billsOverview.isEmpty)
              ListTile(
                leading: const IconBadge(Icons.bolt_outlined),
                title: const Text('Track electricity, water and more'),
                subtitle: const Text('Add a bill and record when you last paid it.'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => widget.onGo(AppScreen.utilities),
              ),
            for (final b in d.billsOverview)
              _row(
                icon: billIcon(b.category),
                color: b.lastPaidAt == null ? colors.muted : colors.success,
                title: b.name,
                subtitle: b.lastPaidAt == null
                    ? 'No payment recorded yet'
                    : [
                        'Paid ${formatDate(b.lastPaidAt)}',
                        if (b.lastUnits != null)
                          '${formatQty(b.lastUnits!)} ${b.unit ?? 'units'}',
                      ].join(' · '),
                amount: b.lastPaidAt == null
                    ? null
                    : formatMoney(b.lastPaidCents, b.currency),
                onTap: () => widget.onOpenBill(b.billId),
              ),
          ],
        ),
        if (d.recentPayments.isNotEmpty && d.billsOverview.isEmpty) ...[
          const SectionLabel('Recent payments'),
          GroupCard(
            children: [
              for (final o in d.recentPayments)
                _row(
                  icon: Icons.check_circle_outline,
                  color: colors.success,
                  title: '${o.billName ?? 'Bill'} paid',
                  subtitle: formatDate(o.paidAt),
                  amount: formatMoney(o.paidCents, o.currency ?? 'INR'),
                  onTap: () => widget.onOpenBill(o.billId),
                ),
            ],
          ),
        ],
        const SectionLabel('Quick links'),
        FutureBuilder<List<Note>>(
          future: _notesPreview,
          builder: (context, snap) {
            final notes = snap.data ?? const <Note>[];
            final pinned = notes.where((n) => n.pinned).firstOrNull;
            return GroupCard(
              children: [
                ListTile(
                  leading: const IconBadge(Icons.shopping_cart_outlined),
                  title: const Text('Shopping list'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => widget.onGo(AppScreen.shopping),
                ),
                ListTile(
                  leading: const IconBadge(Icons.note_alt_outlined),
                  title: const Text('Notes'),
                  subtitle: pinned == null
                      ? null
                      : Text(
                          'Pinned: ${pinned.title}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => widget.onGo(AppScreen.notes),
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _dueRow(BillDue b, DateTime today, AppColors colors) {
    String money(int? c) => formatMoney(c, b.currency);
    final next = b.nextDue;
    final lines = <Widget>[
      Text(next != null
          ? 'Due ${formatDate(next)} · ${dueLabel(next, today)}'
          : 'Overdue since ${formatDate(b.overdueSince)} · ${dueLabel(b.overdueSince!, today)}'),
      if (b.nextCarriedCents > 0)
        Text(
          '${money(b.nextCarriedCents)} of this was already paid in advance',
          style: TextStyle(color: colors.warning),
        ),
      if (b.hasOverdue && next != null)
        Text(
          [
            'Includes ${money(b.overdueCents)} overdue',
            if (b.overdueCount > 1) '${b.overdueCount} payments',
            'since ${formatDate(b.overdueSince)}',
          ].join(' · '),
          style: TextStyle(color: colors.danger),
        ),
    ];
    return ListTile(
      leading: IconBadge(
        b.hasOverdue ? Icons.event_busy_outlined : Icons.event_outlined,
        color: b.hasOverdue ? colors.danger : colors.info,
      ),
      title: Text(b.name),
      subtitle: lines.length == 1
          ? lines.first
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: lines),
      trailing: b.totalCents == null
          ? const Icon(Icons.chevron_right)
          : Text(
              money(b.totalCents),
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: b.hasOverdue ? colors.danger : null,
              ),
            ),
      onTap: () => widget.onOpenBill(b.billId),
    );
  }

  Widget _row({
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    String? amount,
    Color? amountColor,
  }) {
    return ListTile(
      leading: IconBadge(icon, color: color),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: amount == null
          ? const Icon(Icons.chevron_right)
          : Text(
              amount,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: amountColor,
              ),
            ),
      onTap: onTap,
    );
  }

  /// Stat tile. The number only takes the status colour when non-zero, so
  /// "0 overdue" does not read as an alarm.
  Widget _kpi(
    String label,
    int n,
    IconData icon,
    Color color,
    AppScreen target,
  ) {
    return Card(
      child: InkWell(
        onTap: () => widget.onGo(target),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IconBadge(icon, color: n > 0 ? color : null),
              const SizedBox(height: 12),
              Text(
                '$n',
                style: TextStyle(
                  fontSize: 26,
                  height: 1.1,
                  fontWeight: FontWeight.w700,
                  color: n > 0 ? color : null,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                style: context.caption,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

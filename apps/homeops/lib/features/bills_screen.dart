import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/models.dart';
import '../src/theme.dart';
import '../src/widgets.dart';
import 'bill_forms.dart';
import 'bill_trend.dart';
import 'receipts_section.dart';

class BillsScreen extends StatefulWidget {
  final ApiClient api;
  final void Function(String billId) onOpenBill;
  const BillsScreen({super.key, required this.api, required this.onOpenBill});

  @override
  State<BillsScreen> createState() => _BillsScreenState();
}

class _BillsScreenState extends State<BillsScreen> {
  late Future<List<Bill>> _future;
  String _search = '';

  @override
  void initState() {
    super.initState();
    _future = widget.api.getBills();
  }

  void _reload() {
    setState(() {
      _future = widget.api.getBills();
    });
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
                  title: 'Bills',
                  subtitle: 'What’s due next and what you paid last.',
                  actions: [
                    if (wide)
                      FilledButton.icon(
                        onPressed: _addBillDialog,
                        icon: const Icon(Icons.add, size: 18),
                        label: const Text('Add bill'),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                TextField(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'Search bills or providers',
                  ),
                  onChanged: (v) => setState(() => _search = v.toLowerCase()),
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
              child: AsyncBody<List<Bill>>(
                future: _future,
                isEmpty: (b) => b.isEmpty,
                empty: EmptyState(
                  icon: Icons.receipt_long_outlined,
                  title: 'No bills yet',
                  message: 'Add electricity, waste, internet… and HomeOps tracks last paid and due dates.',
                  actionLabel: 'Add your first bill',
                  onAction: _addBillDialog,
                ),
                onRetry: _reload,
                builder: _list,
              ),
            ),
          ),
        ],
      ),
      floatingActionButton: wide
          ? null
          : FloatingActionButton.extended(
              onPressed: _addBillDialog,
              icon: const Icon(Icons.add),
              label: const Text('Add bill'),
            ),
    );
  }

  Widget _list(BuildContext context, List<Bill> bills) {
    final today = DateTime.now();
    final filtered = _search.isEmpty
        ? bills
        : bills
              .where(
                (b) =>
                    b.name.toLowerCase().contains(_search) ||
                    (b.provider ?? '').toLowerCase().contains(_search),
              )
              .toList();
    if (filtered.isEmpty) {
      return const EmptyState(
        icon: Icons.search_off,
        title: 'No matches',
        message: 'No bills match your search.',
      );
    }
    final overdue = filtered
        .where((b) => b.nextOccurrence?.isOverdue == true)
        .toList();
    final dueSoon = filtered.where((b) {
      final next = b.nextOccurrence;
      return next != null &&
          !next.isOverdue &&
          next.displayStatus != 'paid' &&
          next.dueDate.difference(today).inDays <= 30;
    }).toList();
    final later = filtered
        .where((b) => !overdue.contains(b) && !dueSoon.contains(b))
        .toList();

    Widget tile(Bill b) {
      final colors = context.colors;
      final next = b.nextOccurrence;
      final lp = b.lastPaid;
      final color = next == null
          ? colors.success
          : next.isOverdue
          ? colors.danger
          : colors.info;
      return ListTile(
        leading: IconBadge(Icons.receipt_long_outlined, color: color),
        title: Text(b.name),
        subtitle: Text(
          [
            if (b.provider != null) b.provider!,
            if (lp != null)
              'last paid ${formatMoney(lp.amountCents, lp.currency)} on ${formatShortDate(lp.paidAt)}'
            else
              'not paid yet',
          ].join(' · '),
        ),
        trailing: next == null
            ? StatusPill(label: 'Paid', color: colors.success)
            : Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    formatMoney(
                      next.expectedCents ?? b.expectedCents,
                      b.currency,
                    ),
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    next.isOverdue
                        ? dueLabel(next.dueDate, today)
                        : 'due ${dueLabel(next.dueDate, today)}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: next.isOverdue ? colors.danger : colors.muted,
                    ),
                  ),
                ],
              ),
        onTap: () => widget.onOpenBill(b.id),
      );
    }

    return PageList(
      children: [
        for (final (label, group) in [
          ('Overdue', overdue),
          ('Due soon', dueSoon),
          ('Later', later),
        ])
          if (group.isNotEmpty) ...[
            SectionLabel(label),
            GroupCard(children: group.map(tile).toList()),
          ],
      ],
    );
  }

  Future<void> _addBillDialog() async {
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          BillFormDialog(onSubmit: (form) => widget.api.createBill(form)),
    );
    if (ok == true && mounted) _reload();
  }
}

class BillDetailScreen extends StatefulWidget {
  final ApiClient api;
  final String billId;
  final VoidCallback onBack;
  const BillDetailScreen({
    super.key,
    required this.api,
    required this.billId,
    required this.onBack,
  });

  @override
  State<BillDetailScreen> createState() => _BillDetailScreenState();
}

class _BillDetailScreenState extends State<BillDetailScreen> {
  late Future<Bill> _future;

  /// Bumped after a change so the trend and attachments are fetched again.
  int _version = 0;

  bool get _isAdmin => widget.api.userRole == 'admin';

  @override
  void initState() {
    super.initState();
    _future = widget.api.getBill(widget.billId);
  }

  void _reload() {
    setState(() {
      _version++;
      _future = widget.api.getBill(widget.billId);
    });
  }

  @override
  Widget build(BuildContext context) {
    return AsyncBody<Bill>(
      future: _future,
      isEmpty: (_) => false,
      empty: const SizedBox.shrink(),
      onRetry: _reload,
      builder: (context, bill) {
        final today = DateTime.now();
        final next = bill.nextOccurrence;
        final lp = bill.lastPaid;
        Occurrence? latestPaid;
        for (final o in bill.history) {
          if (o.paidCents != null) {
            latestPaid = o;
            break;
          }
        }
        final colors = context.colors;
        final statusColor = next == null
            ? colors.success
            : next.isOverdue
            ? colors.danger
            : colors.info;
        return PageList(
          maxWidth: kFormWidth,
          children: [
            if (context.isWide)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: widget.onBack,
                  icon: const Icon(Icons.arrow_back, size: 18),
                  label: const Text('All bills'),
                ),
              ),
            PageHeader(
              title: bill.name,
              subtitle: [
                if (bill.provider != null) bill.provider!,
                bill.intervalMonths == 1
                    ? 'Every month'
                    : 'Every ${bill.intervalMonths} months',
                'due on day ${bill.anchorDay}',
              ].join(' · '),
              actions: [
                IconButton.outlined(
                  tooltip: 'Edit bill',
                  onPressed: () => _edit(bill),
                  icon: const Icon(Icons.edit_outlined),
                ),
                if (_isAdmin)
                  IconButton.outlined(
                    tooltip: 'Delete bill',
                    onPressed: () => _delete(bill),
                    icon: const Icon(Icons.delete_outline),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    StatusPill(
                      label: next == null
                          ? 'Paid up'
                          : next.isOverdue
                          ? 'Overdue · ${dueLabel(next.dueDate, today)}'
                          : 'Due ${dueLabel(next.dueDate, today)}',
                      color: statusColor,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      next == null
                          ? 'Nothing due'
                          : formatMoney(
                              next.expectedCents ?? bill.expectedCents,
                              bill.currency,
                            ),
                      style: const TextStyle(
                        fontSize: 30,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (next != null && next.isPartial) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Part paid: ${formatMoney(next.paidCents, bill.currency)} so far',
                        style: TextStyle(
                          color: colors.warning,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    if (next != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Due ${formatDate(next.dueDate)}',
                        style: TextStyle(color: colors.muted),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (next != null)
                          FilledButton.icon(
                            onPressed: () => _pay(bill, next),
                            icon: const Icon(Icons.check, size: 18),
                            label: const Text('Mark as paid'),
                          ),
                        OutlinedButton.icon(
                          key: const ValueKey('record-payment'),
                          onPressed: () => _pay(bill, null),
                          icon: const Icon(Icons.history, size: 18),
                          label: const Text('Record a past payment'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _stat(
                      'Last paid',
                      lp == null
                          ? '—'
                          : formatMoney(lp.amountCents, lp.currency),
                      lp == null
                          ? 'Never'
                          : '${formatDate(lp.paidAt)}${lp.paymentMethod != null ? ' · ${lp.paymentMethod}' : ''}',
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _stat(
                      'Reminders',
                      _leadSummary(bill.reminderLeadDays),
                      '09:00 household time',
                    ),
                  ),
                ],
              ),
            ),
            BillTrend(
              key: ValueKey('trend-$_version'),
              api: widget.api,
              billId: bill.id,
              currency: bill.currency,
              unit: bill.unit,
            ),
            if (latestPaid != null)
              ReceiptsSection(
                key: ValueKey('receipts-${latestPaid.id}-$_version'),
                api: widget.api,
                billId: bill.id,
                occurrenceId: latestPaid.id,
              ),
            const SectionLabel('Payment history'),
            if (bill.history.isEmpty)
              Text('No payments yet.', style: context.caption)
            else
              GroupCard(
                children: [
                  for (final o in bill.history)
                    ListTile(
                      onTap: o.paidCents == null ? null : () => _payment(bill, o),
                      title: Text(formatDate(o.dueDate)),
                      subtitle: Text(
                        o.paidAt == null
                            ? 'Not paid yet'
                            : [
                                'Paid ${formatDate(o.paidAt)}',
                                if (o.units != null) '${formatQty(o.units!)} ${bill.unit ?? 'units'}',
                                if (o.paymentMethod != null) o.paymentMethod!,
                                if (o.reference != null) o.reference!,
                              ].join(' · '),
                      ),
                      trailing: o.paidCents == null
                          ? StatusPill(
                              label: _statusLabel(o.displayStatus),
                              color: o.isOverdue ? colors.danger : colors.muted,
                            )
                          : StatusPill(
                              label: formatMoney(o.paidCents, bill.currency),
                              color: o.status == 'paid'
                                  ? colors.success
                                  : colors.warning,
                            ),
                    ),
                ],
              ),
          ],
        );
      },
    );
  }

  Widget _stat(String label, String value, String detail) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: context.caption),
            const SizedBox(height: 4),
            Text(
              value,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
            ),
            const SizedBox(height: 2),
            Text(detail, style: context.caption),
          ],
        ),
      ),
    );
  }

  /// `[7, 1, 0]` → "7 and 1 days before, and on the day".
  String _leadSummary(List<int> days) {
    final before = days.where((d) => d > 0).toList();
    final onDay = days.contains(0);
    if (before.isEmpty) return onDay ? 'On the due day' : 'Off';
    final list = before.length == 1
        ? '${before.first}'
        : '${before.sublist(0, before.length - 1).join(', ')} and ${before.last}';
    final unit = before.length == 1 && before.first == 1 ? 'day' : 'days';
    return '$list $unit before${onDay ? ', and on the day' : ''}';
  }

  /// API values such as `due_soon` or `dueSoon` → "Due soon".
  String _statusLabel(String raw) {
    final words = raw
        .replaceAllMapped(RegExp(r'(?<=[a-z])[A-Z]'), (m) => ' ${m[0]}')
        .replaceAll('_', ' ')
        .toLowerCase();
    return words.isEmpty ? words : words[0].toUpperCase() + words.substring(1);
  }

  Future<void> _pay(Bill bill, Occurrence? next) async {
    final ok = await showPaymentSheet(
      context,
      PaymentSheet(
        api: widget.api,
        billId: bill.id,
        billName: bill.name,
        currency: bill.currency,
        unit: bill.unit,
        occurrence: next,
        expectedCents: bill.expectedCents,
      ),
    );
    if (ok && mounted) {
      _reload();
      showSnack(context, 'Payment recorded');
    }
  }

  Future<void> _edit(Bill bill) async {
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => BillFormDialog(
          bill: bill, onSubmit: (form) => widget.api.patchBill(bill.id, form)),
    );
    if (ok == true && mounted) _reload();
  }

  Future<void> _delete(Bill bill) async {
    final ok = await confirmDialog(
      context,
      title: 'Delete ${bill.name}?',
      message: 'It disappears from your bills and reminders stop. The payment history is kept on the server.',
      actionLabel: 'Delete',
      destructive: true,
    );
    if (!ok || !mounted) return;
    try {
      await widget.api.archiveBill(bill.id);
      if (mounted) widget.onBack();
    } catch (e) {
      if (mounted) showSnack(context, friendlyError(e));
    }
  }

  /// One payment: its attachments, and a way to undo a wrong entry.
  Future<void> _payment(Bill bill, Occurrence o) async {
    final removed = await showAppModal<bool>(
      context,
      (ctx) => ModalBody(
        title: formatMoney(o.paidCents, bill.currency),
        subtitle: 'Paid ${formatDate(o.paidAt)} · due ${formatDate(o.dueDate)}',
        children: [
          ReceiptsSection(api: widget.api, billId: bill.id, occurrenceId: o.id),
          const SizedBox(height: 20),
          TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: Theme.of(ctx).colorScheme.error),
            icon: const Icon(Icons.undo, size: 18),
            label: const Text('Remove this payment'),
            onPressed: () async {
              final sure = await confirmDialog(
                ctx,
                title: 'Remove this payment?',
                message: 'Use this for an entry made by mistake.',
                actionLabel: 'Remove',
                destructive: true,
              );
              if (!sure) return;
              try {
                await widget.api.removePayment(bill.id, o.id);
                if (ctx.mounted) Navigator.pop(ctx, true);
              } catch (e) {
                if (ctx.mounted) {
                  Navigator.pop(ctx);
                  if (mounted) showSnack(context, friendlyError(e));
                }
              }
            },
          ),
        ],
      ),
    );
    if (removed == true && mounted) _reload();
  }
}

/// Last-12-months spend bars for one bill (task 3.3). Hides itself when
/// there is no data or the request fails (offline detail still works).

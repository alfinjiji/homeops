import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/models.dart';
import '../src/theme.dart';
import '../src/widgets.dart';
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
          _BillFormDialog(onSubmit: (form) => widget.api.createBill(form)),
    );
    if (ok == true && mounted) _reload();
  }
}

class _BillFormDialog extends StatefulWidget {
  final Future<void> Function(Map<String, Object?> form) onSubmit;
  const _BillFormDialog({required this.onSubmit});
  @override
  State<_BillFormDialog> createState() => _BillFormDialogState();
}

class _BillFormDialogState extends State<_BillFormDialog> {
  final _form = GlobalKey<FormState>();
  String _name = '';
  String _provider = '';
  String _amount = '';
  int _interval = 1;
  int _anchor = 14;
  bool _busy = false;
  String? _error;
  final _leads = {7: true, 1: true, 0: true};

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    _form.currentState!.save();
    final amount = double.tryParse(_amount);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onSubmit(<String, Object?>{
        'name': _name,
        if (_provider.isNotEmpty) 'provider': _provider,
        'interval_months': _interval,
        'anchor_day': _anchor,
        // No currency key: the server applies the household default.
        if (amount != null && amount > 0)
          'expected_amount_cents': (amount * 100).round(),
        'reminder_lead_days': _leads.entries
            .where((e) => e.value)
            .map((e) => e.key)
            .toList(),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add bill'),
      content: DialogBody(
        child: Form(
          key: _form,
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(top: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  decoration: const InputDecoration(
                    labelText: 'Name (e.g. Electricity)',
                  ),
                  validator: (v) =>
                      (v == null || v.trim().isEmpty) ? 'Required' : null,
                  onSaved: (v) => _name = v!.trim(),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  decoration: const InputDecoration(
                    labelText: 'Provider (optional)',
                  ),
                  onSaved: (v) => _provider = v?.trim() ?? '',
                ),
                const SizedBox(height: 14),
                TextFormField(
                  decoration: const InputDecoration(
                    labelText: 'Expected amount (optional)',
                    helperText: 'Leave empty if it varies each month',
                  ),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[\d.]')),
                  ],
                  validator: (v) {
                    final t = (v ?? '').trim();
                    if (t.isEmpty) return null;
                    final d = double.tryParse(t);
                    return (d == null || d < 0) ? 'Enter a valid amount' : null;
                  },
                  onSaved: (v) => _amount = v ?? '',
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<int>(
                        isExpanded: true,
                        initialValue: _interval,
                        decoration: const InputDecoration(labelText: 'Every'),
                        items: const [
                          DropdownMenuItem(value: 1, child: Text('1 month')),
                          DropdownMenuItem(value: 3, child: Text('3 months')),
                          DropdownMenuItem(value: 6, child: Text('6 months')),
                          DropdownMenuItem(value: 12, child: Text('12 months')),
                        ],
                        onChanged: (v) => setState(() => _interval = v ?? 1),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: DropdownButtonFormField<int>(
                        isExpanded: true,
                        initialValue: _anchor,
                        decoration: const InputDecoration(labelText: 'Due day'),
                        items: List.generate(
                          28,
                          (i) => DropdownMenuItem(
                            value: i + 1,
                            child: Text('${i + 1}'),
                          ),
                        ),
                        onChanged: (v) => setState(() => _anchor = v ?? 14),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(
                      Icons.info_outline,
                      size: 16,
                      color: context.colors.muted,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Currency comes from your household settings.',
                        style: context.caption,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Remind me before the due date',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 8,
                    children: _leads.keys.map((d) {
                      return FilterChip(
                        label: Text(
                          d == 0 ? 'On the day' : '$d day${d == 1 ? '' : 's'}',
                        ),
                        selected: _leads[d]!,
                        onSelected: (v) => setState(() => _leads[d] = v),
                      );
                    }).toList(),
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 14),
                  InlineError(_error!),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy ? const BusyIndicator() : const Text('Add bill'),
        ),
      ],
    );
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

  @override
  void initState() {
    super.initState();
    _future = widget.api.getBill(widget.billId);
  }

  void _reload() {
    setState(() {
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
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: () => _markPaid(bill, next),
                        icon: const Icon(Icons.check, size: 18),
                        label: const Text('Mark as paid'),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'You can record the actual amount you paid.',
                        style: context.caption,
                      ),
                    ],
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
            _SpendingTrend(
              api: widget.api,
              billId: bill.id,
              currency: bill.currency,
            ),
            if (latestPaid != null)
              ReceiptsSection(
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
                      title: Text(formatDate(o.dueDate)),
                      subtitle: Text(
                        o.paidAt == null
                            ? 'Not paid yet'
                            : 'Paid ${formatDate(o.paidAt)}${o.paymentMethod != null ? ' · ${o.paymentMethod}' : ''}${o.reference != null ? ' · ${o.reference}' : ''}',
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

  Future<void> _markPaid(Bill bill, Occurrence next) async {
    final ok = await showAppModal<bool>(
      context,
      (_) => _MarkPaidSheet(
        bill: bill,
        occurrence: next,
        onPay: (body) => widget.api.payOccurrence(bill.id, next.id, body),
      ),
    );
    if (ok == true && mounted) {
      _reload();
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Payment recorded')));
    }
  }
}

class _MarkPaidSheet extends StatefulWidget {
  final Bill bill;
  final Occurrence occurrence;
  final Future<void> Function(Map<String, Object?> body) onPay;
  const _MarkPaidSheet({
    required this.bill,
    required this.occurrence,
    required this.onPay,
  });

  @override
  State<_MarkPaidSheet> createState() => _MarkPaidSheetState();
}

class _MarkPaidSheetState extends State<_MarkPaidSheet> {
  late final TextEditingController _amount;
  late final TextEditingController _ref;
  DateTime _date = DateTime.now();
  String _method = 'UPI';
  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    final amount = double.tryParse(_amount.text.trim());
    if (amount == null || amount <= 0) {
      setState(() => _error = 'Enter a valid amount');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onPay(<String, Object?>{
        'paid_amount_cents': (amount * 100).round(),
        'paid_at': isoDate(_date),
        'payment_method': _method,
        if (_ref.text.trim().isNotEmpty) 'reference': _ref.text.trim(),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  void initState() {
    super.initState();
    // After a part payment only the remainder is owed.
    final expected =
        widget.occurrence.expectedCents ?? widget.bill.expectedCents;
    final paid = widget.occurrence.paidCents ?? 0;
    final cents = expected == null
        ? null
        : (expected > paid ? expected - paid : 0);
    _amount = TextEditingController(
      text: cents == null ? '' : (cents / 100).toStringAsFixed(2),
    );
    _ref = TextEditingController();
  }

  @override
  void dispose() {
    _amount.dispose();
    _ref.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ModalBody(
      title: 'Mark ${widget.bill.name} as paid',
      subtitle: 'Paying less than the expected amount leaves the rest due.',
      children: [
        TextField(
          controller: _amount,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: 'Amount paid (${widget.bill.currency})',
          ),
        ),
        const SizedBox(height: 14),
        PickerField(
          label: 'Paid date',
          value: formatDate(_date),
          onTap: () async {
            final picked = await showDatePicker(
              context: context,
              initialDate: _date,
              firstDate: DateTime(2000),
              lastDate: DateTime.now().add(const Duration(days: 365)),
            );
            if (picked != null) setState(() => _date = picked);
          },
        ),
        const SizedBox(height: 14),
        DropdownButtonFormField<String>(
          isExpanded: true,
          initialValue: _method,
          decoration: const InputDecoration(labelText: 'Method'),
          items: const [
            'UPI',
            'Card',
            'Bank transfer',
            'Cash',
            'Other',
          ].map((m) => DropdownMenuItem(value: m, child: Text(m))).toList(),
          onChanged: (v) => setState(() => _method = v ?? 'UPI'),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _ref,
          decoration: const InputDecoration(labelText: 'Reference (optional)'),
        ),
        if (_error != null) ...[
          const SizedBox(height: 14),
          InlineError(_error!),
        ],
        const SizedBox(height: 20),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _busy ? null : () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                onPressed: _busy ? null : _submit,
                child: _busy
                    ? const BusyIndicator()
                    : const Text('Confirm payment'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Last-12-months spend bars for one bill (task 3.3). Hides itself when
/// there is no data or the request fails (offline detail still works).
class _SpendingTrend extends StatefulWidget {
  final ApiClient api;
  final String billId;
  final String currency;
  const _SpendingTrend({
    required this.api,
    required this.billId,
    required this.currency,
  });

  @override
  State<_SpendingTrend> createState() => _SpendingTrendState();
}

class _SpendingTrendState extends State<_SpendingTrend> {
  late Future<List<TrendPoint>> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.api.getBillTrends(billId: widget.billId, months: 12);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<TrendPoint>>(
      future: _future,
      builder: (context, snap) {
        final points = snap.data;
        if (points == null || points.every((p) => p.totalCents == 0)) {
          return const SizedBox.shrink();
        }
        final maxCents = points
            .map((p) => p.totalCents)
            .reduce((a, b) => a > b ? a : b);
        final total = points.fold<int>(0, (a, p) => a + p.totalCents);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SectionLabel('Spending trend'),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Last 12 months: ${formatMoney(total, widget.currency)}',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      height: 110,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          for (final p in points)
                            Expanded(
                              child: Semantics(
                                label:
                                    '${p.month}: ${formatMoney(p.totalCents, widget.currency)}',
                                child: Tooltip(
                                  message: formatMoney(
                                    p.totalCents,
                                    widget.currency,
                                  ),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      Container(
                                        width: 36,
                                        height: maxCents == 0
                                            ? 4
                                            : 4 +
                                                  (76 *
                                                      (p.totalCents /
                                                          maxCents)),
                                        margin: const EdgeInsets.symmetric(
                                          horizontal: 3,
                                        ),
                                        decoration: BoxDecoration(
                                          color: kLink,
                                          borderRadius: BorderRadius.circular(
                                            4,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        _monthLabel(p.month),
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: context.colors.muted,
                                        ),
                                        maxLines: 1,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  String _monthLabel(String yyyyMm) {
    final parts = yyyyMm.split('-');
    if (parts.length != 2) return yyyyMm;
    final m = int.tryParse(parts[1]) ?? 1;
    const names = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return (m >= 1 && m <= 12) ? names[m - 1] : yyyyMm;
  }
}

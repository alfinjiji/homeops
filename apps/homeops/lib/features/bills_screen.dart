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
    return Scaffold(
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Bills',
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                const Text('Last paid, next due and history — fixed and variable in one list.',
                    style: TextStyle(color: kText3, fontSize: 13)),
                const SizedBox(height: 12),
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
                builder: (context, bills) {
                  final today = DateTime.now();
                  final filtered = _search.isEmpty
                      ? bills
                      : bills
                          .where((b) =>
                              b.name.toLowerCase().contains(_search) ||
                              (b.provider ?? '').toLowerCase().contains(_search))
                          .toList();
                  if (filtered.isEmpty) {
                    return const EmptyState(
                      icon: Icons.search_off,
                      title: 'No matches',
                      message: 'No bills match your search.',
                    );
                  }
                  List<Bill> group(bool Function(Bill) test) =>
                      filtered.where(test).toList();
                  List<Bill> overdue = group((b) => b.nextOccurrence?.isOverdue == true);
                  List<Bill> dueSoon = group((b) =>
                      b.nextOccurrence != null &&
                      !b.nextOccurrence!.isOverdue &&
                      b.nextOccurrence!.displayStatus != 'paid' &&
                      dueLabel(b.nextOccurrence!.dueDate, today) != 'in 20 days' &&
                      b.nextOccurrence!.dueDate.difference(today).inDays <= 30);
                  // `dueSoon` above is really "within a month"; split rest as later.
                  List<Bill> later = filtered
                      .where((b) => !overdue.contains(b) && !dueSoon.contains(b))
                      .toList();

                  Widget tile(Bill b) {
                    final next = b.nextOccurrence;
                    final lp = b.lastPaid;
                    final right = next == null
                        ? const StatusPill(label: 'Paid', color: kSuccess)
                        : next.isOverdue
                            ? StatusPill(label: dueLabel(next.dueDate, today), color: kDanger)
                            : Text(
                                formatMoney(next.expectedCents ?? b.expectedCents, b.currency),
                                style: const TextStyle(fontWeight: FontWeight.w600));
                    return ListTile(
                      title: Text(b.name),
                      subtitle: Text([
                        if (b.provider != null) b.provider!,
                        if (lp != null)
                          'last paid ${formatMoney(lp.amountCents, lp.currency)} · ${formatDate(lp.paidAt)}'
                        else
                          'not paid yet',
                        if (next != null && !next.isOverdue) 'due ${dueLabel(next.dueDate, today)}',
                      ].join(' · ')),
                      trailing: right,
                      onTap: () => widget.onOpenBill(b.id),
                    );
                  }

                  return ListView(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                    children: [
                      if (overdue.isNotEmpty) ...[
                        const SectionLabel('Overdue'),
                        Card(child: Column(children: overdue.map(tile).toList())),
                      ],
                      if (dueSoon.isNotEmpty) ...[
                        const SectionLabel('Due soon'),
                        Card(child: Column(children: dueSoon.map(tile).toList())),
                      ],
                      if (later.isNotEmpty) ...[
                        const SectionLabel('Later'),
                        Card(child: Column(children: later.map(tile).toList())),
                      ],
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _addBillDialog,
        icon: const Icon(Icons.add),
        label: const Text('Add bill'),
      ),
    );
  }

  Future<void> _addBillDialog() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => _BillFormDialog(
        onSubmit: (form) => widget.api.createBill(form),
      ),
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
        'reminder_lead_days':
            _leads.entries.where((e) => e.value).map((e) => e.key).toList(),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e is ApiException ? e.message : e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add bill'),
      content: Form(
        key: _form,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                decoration: const InputDecoration(labelText: 'Name (e.g. Electricity)'),
                validator: (v) => (v == null || v.trim().isEmpty) ? 'Required' : null,
                onSaved: (v) => _name = v!.trim(),
              ),
              const SizedBox(height: 14),
              TextFormField(
                decoration: const InputDecoration(labelText: 'Provider (optional)'),
                onSaved: (v) => _provider = v?.trim() ?? '',
              ),
              const SizedBox(height: 14),
              TextFormField(
                decoration: const InputDecoration(
                    labelText: 'Expected amount (optional)',
                    helperText: 'Leave empty if it varies each month'),
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[\d.]'))],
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
                      initialValue: _anchor,
                      decoration: const InputDecoration(labelText: 'Due day'),
                      items: List.generate(
                          28, (i) => DropdownMenuItem(value: i + 1, child: Text('${i + 1}'))),
                      onChanged: (v) => setState(() => _anchor = v ?? 14),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Icon(Icons.info_outline,
                      size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
                  const SizedBox(width: 6),
                  const Expanded(
                    child: Text('Currency comes from your household settings.',
                        style: TextStyle(fontSize: 13)),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              const Align(
                alignment: Alignment.centerLeft,
                child: Text('Remind me before due date:',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
              ),
              Wrap(
                spacing: 8,
                children: _leads.keys.map((d) {
                  return FilterChip(
                    label: Text(d == 0 ? 'on the day' : '$d day${d == 1 ? '' : 's'}'),
                    selected: _leads[d]!,
                    onSelected: (v) => setState(() => _leads[d] = v),
                  );
                }).toList(),
              ),
              if (_error != null) ...[
                const SizedBox(height: 14),
                Text(_error!,
                    style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Add bill'),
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
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: widget.onBack,
                icon: const Icon(Icons.arrow_back),
                label: const Text('Bills'),
              ),
            ),
            Text(bill.name, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text(
              [if (bill.provider != null) bill.provider!, 'every ${bill.intervalMonths} month(s)', 'due on day ${bill.anchorDay}']
                  .join(' · '),
              style: const TextStyle(color: kText3, fontSize: 13),
            ),
            const SizedBox(height: 14),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (next != null)
                      StatusPill(
                        label: next.isOverdue
                            ? 'Overdue · ${dueLabel(next.dueDate, today)}'
                            : 'Due ${formatDate(next.dueDate)}',
                        color: next.isOverdue ? kDanger : kWarn,
                      ),
                    const SizedBox(height: 10),
                    Text(
                      next == null
                          ? 'Paid up'
                          : '${formatMoney(next.expectedCents ?? bill.expectedCents, bill.currency)} due ${formatDate(next.dueDate)}',
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 4),
                    const Text('The amount you actually pay is recorded when you mark paid.',
                        style: TextStyle(color: kText3, fontSize: 13)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Last paid', style: TextStyle(color: kText3, fontSize: 13)),
                          Text(
                            lp == null
                                ? '—'
                                : formatMoney(lp.amountCents, lp.currency),
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                          ),
                          Text(
                            lp == null
                                ? 'never'
                                : '${formatDate(lp.paidAt)}${lp.paymentMethod != null ? ' · ${lp.paymentMethod}' : ''}',
                            style: const TextStyle(color: kText3, fontSize: 13),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Reminders', style: TextStyle(color: kText3, fontSize: 13)),
                          Text(
                            bill.reminderLeadDays
                                .map((d) => d == 0 ? 'on day' : '$d day(s) before')
                                .join(' · '),
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                          ),
                          const Text('09:00 household time',
                              style: TextStyle(color: kText3, fontSize: 13)),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (next != null)
              FilledButton(
                onPressed: () => _markPaid(bill, next),
                child: const Text('Mark as paid'),
              ),
            _SpendingTrend(api: widget.api, billId: bill.id, currency: bill.currency),
            if (latestPaid != null)
              ReceiptsSection(
                api: widget.api,
                billId: bill.id,
                occurrenceId: latestPaid.id,
              ),
            const SectionLabel('Payment history'),
            if (bill.history.isEmpty)
              const Text('No payments yet.', style: TextStyle(color: kText2))
            else
              Card(
                child: Column(
                  children: [
                    for (final o in bill.history)
                      ListTile(
                        title: Text(formatShortDate(o.dueDate)),
                        subtitle: Text(o.paidAt == null
                            ? 'Unpaid'
                            : 'Paid ${formatDate(o.paidAt)}${o.paymentMethod != null ? ' · ${o.paymentMethod}' : ''}${o.reference != null ? ' · ${o.reference}' : ''}'),
                        trailing: o.paidCents == null
                            ? StatusPill(label: o.displayStatus, color: kText2)
                            : StatusPill(
                                label: formatMoney(o.paidCents, bill.currency),
                                color: o.status == 'paid' ? kSuccess : kWarn),
                      ),
                  ],
                ),
              ),
          ],
        );
      },
    );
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
  const _MarkPaidSheet(
      {required this.bill, required this.occurrence, required this.onPay});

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
          _error = e is ApiException ? e.message : e.toString();
        });
      }
    }
  }

  @override
  void initState() {
    super.initState();
    final cents = widget.occurrence.expectedCents ?? widget.bill.expectedCents;
    _amount = TextEditingController(text: cents == null ? '' : (cents / 100).toStringAsFixed(2));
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
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Mark ${widget.bill.name} as paid',
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            const Text('Records the payment in history and creates the next due date.',
                style: TextStyle(color: kText3, fontSize: 13)),
            const SizedBox(height: 16),
            TextField(
              controller: _amount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                  labelText: 'Amount paid (${widget.bill.currency})'),
            ),
            const SizedBox(height: 12),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Paid date'),
              subtitle: Text(formatDate(_date)),
              trailing: const Icon(Icons.calendar_today_outlined),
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
            DropdownButtonFormField<String>(
              initialValue: _method,
              decoration: const InputDecoration(labelText: 'Method'),
              items: const ['UPI', 'Card', 'Bank transfer', 'Cash', 'Other']
                  .map((m) => DropdownMenuItem(value: m, child: Text(m)))
                  .toList(),
              onChanged: (v) => setState(() => _method = v ?? 'UPI'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _ref,
              decoration: const InputDecoration(labelText: 'Reference (optional)'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                      onPressed: _busy ? null : () => Navigator.pop(context),
                      child: const Text('Cancel')),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: _busy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Text('Confirm payment'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Last-12-months spend bars for one bill (task 3.3). Hides itself when
/// there is no data or the request fails (offline detail still works).
class _SpendingTrend extends StatefulWidget {
  final ApiClient api;
  final String billId;
  final String currency;
  const _SpendingTrend({required this.api, required this.billId, required this.currency});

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
        final maxCents = points.map((p) => p.totalCents).reduce((a, b) => a > b ? a : b);
        final total = points.fold<int>(0, (a, p) => a + p.totalCents);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SectionLabel('Spending trend'),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Last 12 months: ${formatMoney(total, widget.currency)}',
                        style: const TextStyle(fontWeight: FontWeight.w600)),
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
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    Container(
                                      height: maxCents == 0
                                          ? 4
                                          : 4 + (76 * (p.totalCents / maxCents)),
                                      margin: const EdgeInsets.symmetric(horizontal: 3),
                                      decoration: BoxDecoration(
                                        color: kLink,
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      _monthLabel(p.month),
                                      style: const TextStyle(fontSize: 9, color: kText3),
                                      maxLines: 1,
                                    ),
                                  ],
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
    const names = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return (m >= 1 && m <= 12) ? names[m - 1] : yyyyMm;
  }
}

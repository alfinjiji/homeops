import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/models.dart';
import '../src/theme.dart';
import '../src/widgets.dart';
import 'receipts_section.dart';

/// The household bills most homes have. [category] matches the server's
/// bill categories.
const billPresets = [
  (label: 'Electricity', category: 'Electricity', unit: 'kWh', icon: Icons.bolt_outlined),
  (label: 'Water', category: 'Water', unit: 'kL', icon: Icons.water_drop_outlined),
  (label: 'Broadband', category: 'Internet', unit: null, icon: Icons.wifi_outlined),
  (label: 'Waste management', category: 'Waste management', unit: null, icon: Icons.delete_outline),
];

IconData billIcon(String? category) {
  for (final p in billPresets) {
    if (p.category == category) return p.icon;
  }
  return Icons.receipt_long_outlined;
}

/// Add or edit a bill.
class BillFormDialog extends StatefulWidget {
  final Future<void> Function(Map<String, Object?> form) onSubmit;

  /// Set when editing.
  final Bill? bill;

  /// A preset to start from, by label.
  final String? preset;
  const BillFormDialog({super.key, required this.onSubmit, this.bill, this.preset});

  @override
  State<BillFormDialog> createState() => _BillFormDialogState();
}

class _BillFormDialogState extends State<BillFormDialog> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.bill?.name);
  late final _provider = TextEditingController(text: widget.bill?.provider);
  late final _unit = TextEditingController(text: widget.bill?.unit);
  late final _amount = TextEditingController(
      text: widget.bill?.expectedCents == null
          ? ''
          : (widget.bill!.expectedCents! / 100).toStringAsFixed(2));
  late int _interval = widget.bill?.intervalMonths ?? 1;
  late int _anchor = widget.bill?.anchorDay ?? 14;
  String? _category;
  bool _busy = false;
  String? _error;
  late final _leads = {
    for (final d in const [7, 1, 0])
      d: widget.bill?.reminderLeadDays.contains(d) ?? true,
  };

  bool get _editing => widget.bill != null;

  @override
  void initState() {
    super.initState();
    final preset = widget.preset;
    if (preset != null) _apply(billPresets.firstWhere((p) => p.label == preset));
  }

  void _apply(({String label, String category, String? unit, IconData icon}) p) {
    final replaceable = _name.text.isEmpty || billPresets.any((o) => o.label == _name.text);
    if (replaceable) _name.text = p.label;
    _unit.text = p.unit ?? '';
    _category = p.category;
  }

  @override
  void dispose() {
    for (final c in [_name, _provider, _unit, _amount]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    final amount = double.tryParse(_amount.text.trim());
    final cents = amount != null && amount > 0 ? (amount * 100).round() : null;
    final provider = _provider.text.trim();
    final unit = _unit.text.trim();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onSubmit(<String, Object?>{
        'name': _name.text.trim(),
        if (provider.isNotEmpty || _editing) 'provider': provider.isEmpty ? null : provider,
        if (unit.isNotEmpty || _editing) 'unit': unit.isEmpty ? null : unit,
        if (_category != null) 'category': _category,
        'interval_months': _interval,
        'anchor_day': _anchor,
        // No currency key: the server applies the household default.
        if (cents != null || _editing) 'expected_amount_cents': cents,
        'reminder_lead_days': _leads.entries.where((e) => e.value).map((e) => e.key).toList(),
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
    // A day set elsewhere may be later than the 28 offered here.
    final days = {for (var d = 1; d <= 28; d++) d, _anchor}.toList()..sort();
    final intervals = {1, 2, 3, 6, 12, _interval}.toList()..sort();
    return AlertDialog(
      title: Text(_editing ? 'Edit bill' : 'Add bill'),
      content: DialogBody(
        child: Form(
          key: _form,
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(top: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!_editing) ...[
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final p in billPresets)
                      ChoiceChip(
                        key: ValueKey('preset-${p.label}'),
                        avatar: Icon(p.icon, size: 16),
                        showCheckmark: false,
                        label: Text(p.label),
                        selected: _category == p.category,
                        onSelected: (_) => setState(() => _apply(p)),
                      ),
                  ]),
                  const SizedBox(height: 16),
                ],
                TextFormField(
                  controller: _name,
                  decoration: const InputDecoration(labelText: 'Name (e.g. Electricity)'),
                  validator: (v) => (v == null || v.trim().isEmpty) ? 'Required' : null,
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _provider,
                  decoration: const InputDecoration(labelText: 'Provider (optional)'),
                ),
                const SizedBox(height: 14),
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(
                    flex: 3,
                    child: TextFormField(
                      controller: _amount,
                      decoration: const InputDecoration(labelText: 'Usual amount (optional)'),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[\d.]'))],
                      validator: (v) {
                        final t = (v ?? '').trim();
                        if (t.isEmpty) return null;
                        final d = double.tryParse(t);
                        return (d == null || d < 0) ? 'Enter a valid amount' : null;
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: TextFormField(
                      controller: _unit,
                      maxLength: 12,
                      decoration: const InputDecoration(labelText: 'Unit used', hintText: 'kWh', counterText: ''),
                    ),
                  ),
                ]),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<int>(
                        isExpanded: true,
                        initialValue: _interval,
                        decoration: const InputDecoration(labelText: 'Every'),
                        items: [
                          for (final m in intervals)
                            DropdownMenuItem(value: m, child: Text(m == 1 ? '1 month' : '$m months')),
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
                        items: [for (final d in days) DropdownMenuItem(value: d, child: Text('$d'))],
                        onChanged: (v) => setState(() => _anchor = v ?? 14),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(Icons.info_outline, size: 16, color: context.colors.muted),
                    const SizedBox(width: 6),
                    Expanded(child: Text('Currency comes from your household settings.', style: context.caption)),
                  ],
                ),
                const SizedBox(height: 14),
                const Text('Remind me before the due date', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: _leads.keys.map((d) {
                    return FilterChip(
                      label: Text(d == 0 ? 'On the day' : '$d day${d == 1 ? '' : 's'}'),
                      selected: _leads[d]!,
                      onSelected: (v) => setState(() => _leads[d] = v),
                    );
                  }).toList(),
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
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy ? const BusyIndicator() : Text(_editing ? 'Save' : 'Add bill'),
        ),
      ],
    );
  }
}

/// Records a payment. With an [occurrence] it settles what is due; without
/// one it records a payment already made, possibly long ago. Either way the
/// paper or PDF bill can be attached.
class PaymentSheet extends StatefulWidget {
  final ApiClient api;
  final String billId;
  final String billName;
  final String currency;
  final String? unit;
  final Occurrence? occurrence;
  final int? expectedCents;
  const PaymentSheet({
    super.key,
    required this.api,
    required this.billId,
    required this.billName,
    required this.currency,
    this.unit,
    this.occurrence,
    this.expectedCents,
  });

  @override
  State<PaymentSheet> createState() => _PaymentSheetState();
}

/// Opens [PaymentSheet]; true when a payment was saved.
Future<bool> showPaymentSheet(BuildContext context, PaymentSheet sheet) async =>
    await showAppModal<bool>(context, (_) => sheet) == true;

class _PaymentSheetState extends State<PaymentSheet> {
  late final TextEditingController _amount;
  final _units = TextEditingController();
  final _ref = TextEditingController();
  DateTime _date = DateTime.now();
  String _method = 'UPI';
  PickedBillFile? _file;
  bool _carry = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // After a part payment only the remainder is owed.
    final expected = widget.occurrence?.expectedCents ?? widget.expectedCents;
    final paid = widget.occurrence?.paidCents ?? 0;
    final cents = expected == null ? null : (expected > paid ? expected - paid : 0);
    _amount = TextEditingController(
      text: widget.occurrence == null || cents == null ? '' : (cents / 100).toStringAsFixed(2),
    );
  }

  /// What is still owed on this due, when it is known.
  int? get _owedCents {
    final o = widget.occurrence;
    final expected = o?.expectedCents ?? widget.expectedCents;
    if (o == null || expected == null) return null;
    final left = expected - (o.paidCents ?? 0);
    return left > 0 ? left : 0;
  }

  /// How much of the typed amount is more than this due needs.
  int get _extraCents {
    final owed = _owedCents;
    final amount = double.tryParse(_amount.text.trim());
    if (owed == null || amount == null) return 0;
    final extra = (amount * 100).round() - owed;
    return extra > 0 ? extra : 0;
  }

  @override
  void dispose() {
    _amount.dispose();
    _units.dispose();
    _ref.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final amount = double.tryParse(_amount.text.trim());
    if (amount == null || amount <= 0) {
      setState(() => _error = 'Enter a valid amount');
      return;
    }
    final unitsText = _units.text.trim();
    final units = double.tryParse(unitsText);
    if (unitsText.isNotEmpty && (units == null || units < 0)) {
      setState(() => _error = 'Enter the units as a number');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final body = <String, Object?>{
      'paid_amount_cents': (amount * 100).round(),
      'paid_at': isoDate(_date),
      'payment_method': _method,
      if (units != null) 'units': units,
      if (_ref.text.trim().isNotEmpty) 'reference': _ref.text.trim(),
      if (_extraCents > 0 && _carry) 'carry_forward': true,
    };
    final String occurrenceId;
    try {
      final o = widget.occurrence;
      occurrenceId = o == null
          ? (await widget.api.recordPayment(widget.billId, body)).id
          : (await widget.api.payOccurrence(widget.billId, o.id, body)).id;
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = friendlyError(e);
        });
      }
      return;
    }
    // The payment is saved: a failed upload must not invite a second one.
    String? warning;
    final file = _file;
    if (file != null) {
      try {
        await widget.api.uploadReceipt(widget.billId, occurrenceId,
            filename: file.name, contentType: file.mime, bytes: file.bytes);
      } catch (e) {
        warning = 'Payment saved, but the file was not attached. ${friendlyError(e)}';
      }
    }
    if (!mounted) return;
    if (warning != null) showSnack(context, warning);
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final due = widget.occurrence != null;
    return ModalBody(
      title: due ? 'Mark ${widget.billName} as paid' : 'Record a ${widget.billName} payment',
      subtitle: due
          ? 'Paying less than the expected amount leaves the rest due.'
          : 'For a bill you have already paid, however long ago.',
      children: [
        TextField(
          controller: _amount,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: 'Amount paid (${widget.currency})'),
          onChanged: (_) => setState(() {}),
        ),
        if (_extraCents > 0) ...[
          const SizedBox(height: 10),
          _ExtraWarning(
            extra: formatMoney(_extraCents, widget.currency),
            carry: _carry,
            onChanged: (v) => setState(() => _carry = v),
          ),
        ],
        const SizedBox(height: 14),
        PickerField(
          label: 'Paid date',
          value: formatDate(_date),
          onTap: () async {
            final picked = await showDatePicker(
              context: context,
              initialDate: _date,
              firstDate: DateTime(2000),
              lastDate: DateTime.now(),
            );
            if (picked != null) setState(() => _date = picked);
          },
        ),
        if (widget.unit != null) ...[
          const SizedBox(height: 14),
          TextField(
            controller: _units,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'Units used (${widget.unit}, from the bill)'),
          ),
        ],
        const SizedBox(height: 14),
        DropdownButtonFormField<String>(
          isExpanded: true,
          initialValue: _method,
          decoration: const InputDecoration(labelText: 'Method'),
          items: const ['UPI', 'Card', 'Bank transfer', 'Cash', 'Other']
              .map((m) => DropdownMenuItem(value: m, child: Text(m)))
              .toList(),
          onChanged: (v) => setState(() => _method = v ?? 'UPI'),
        ),
        const SizedBox(height: 14),
        TextField(controller: _ref, decoration: const InputDecoration(labelText: 'Reference (optional)')),
        const SizedBox(height: 14),
        OutlinedButton.icon(
          onPressed: _busy
              ? null
              : () async {
                  final picked = await pickBillFile(context);
                  if (picked != null && mounted) setState(() => _file = picked);
                },
          icon: const Icon(Icons.attach_file, size: 18),
          label: Text(
            _file?.name ?? 'Attach the bill (photo or PDF)',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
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
                child: _busy ? const BusyIndicator() : Text(due ? 'Confirm payment' : 'Save payment'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Shown when more is entered than the due needs: says where the extra goes.
class _ExtraWarning extends StatelessWidget {
  final String extra;
  final bool carry;
  final ValueChanged<bool> onChanged;
  const _ExtraWarning({required this.extra, required this.carry, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final color = context.colors.warning;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(kControlRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_outlined, size: 20, color: color),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  carry
                      ? '$extra is more than this due. The extra is paid towards the next due, '
                          'which will show it as already paid.'
                      : '$extra is more than this due. It stays on this payment and the next due is unchanged.',
                ),
              ),
            ],
          ),
          // Its own Material, so the tile's ink is not hidden by the tint above.
          Material(
            type: MaterialType.transparency,
            child: CheckboxListTile(
            value: carry,
            onChanged: (v) => onChanged(v ?? true),
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('Apply the extra to the next due'),
            subtitle: const Text('Untick for a bill that varies, such as electricity.'),
            ),
          ),
        ],
      ),
    );
  }
}

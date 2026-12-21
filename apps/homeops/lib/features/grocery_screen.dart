import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/models.dart';
import '../src/theme.dart';
import '../src/widgets.dart';
import 'barcode_screen.dart';

class GroceryScreen extends StatefulWidget {
  final ApiClient api;
  const GroceryScreen({super.key, required this.api});

  @override
  State<GroceryScreen> createState() => _GroceryScreenState();
}

class _GroceryScreenState extends State<GroceryScreen> {
  late Future<List<GroceryItem>> _future;
  String _location = 'all';
  String _search = '';

  @override
  void initState() {
    super.initState();
    _future = widget.api.getGrocery();
  }

  void _reload() {
    setState(() {
      _future = widget.api.getGrocery();
    });
  }

  static String _cap(String s) =>
      s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  @override
  Widget build(BuildContext context) {
    final wide = context.isWide;
    return Scaffold(
      body: Column(
        children: [
          PageHeaderBar(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                PageHeader(
                  title: 'Grocery stock',
                  subtitle: 'Low and expiring items are flagged.',
                  actions: [
                    // The browser scanner loads code from another site.
                    if (!kIsWeb)
                      IconButton.outlined(
                        icon: const Icon(Icons.qr_code_scanner),
                        tooltip: 'Scan barcode',
                        onPressed: _scanFlow,
                      ),
                    if (wide)
                      FilledButton.icon(
                        onPressed: _addItemDialog,
                        icon: const Icon(Icons.add, size: 18),
                        label: const Text('Add item'),
                      ),
                  ],
                ),
                const SizedBox(height: 16),
                TextField(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'Search items',
                  ),
                  onChanged: (v) => setState(() => _search = v.toLowerCase()),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final loc in const [
                      'all',
                      'pantry',
                      'fridge',
                      'freezer',
                      'other',
                    ])
                      ChoiceChip(
                        label: Text(_cap(loc)),
                        selected: _location == loc,
                        showCheckmark: false,
                        labelPadding: const EdgeInsets.symmetric(horizontal: 2),
                        onSelected: (_) => setState(() => _location = loc),
                      ),
                  ],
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
              child: AsyncBody<List<GroceryItem>>(
                future: _future,
                isEmpty: (items) => items.isEmpty,
                empty: EmptyState(
                  icon: Icons.kitchen_outlined,
                  title: 'No groceries tracked yet',
                  message: 'Add what’s in the pantry, fridge and freezer — HomeOps warns you before you run out.',
                  actionLabel: 'Add first item',
                  onAction: _addItemDialog,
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
              onPressed: _addItemDialog,
              icon: const Icon(Icons.add),
              label: const Text('Add item'),
            ),
    );
  }

  Widget _list(BuildContext context, List<GroceryItem> items) {
    var filtered = items;
    if (_location != 'all') {
      filtered = filtered.where((i) => i.location == _location).toList();
    }
    if (_search.isNotEmpty) {
      filtered = filtered
          .where((i) => i.name.toLowerCase().contains(_search))
          .toList();
    }
    if (filtered.isEmpty) {
      return const EmptyState(
        icon: Icons.search_off,
        title: 'No items here',
        message: 'Nothing matches this filter.',
      );
    }
    final lowCount = filtered.where((i) => i.isLowStock).length;
    return PageList(
      children: [
        SectionLabel(
          '${filtered.length} ${filtered.length == 1 ? 'item' : 'items'}',
          trailing: lowCount == 0
              ? null
              : StatusPill(
                  label: '$lowCount below minimum',
                  color: context.colors.danger,
                ),
        ),
        GroupCard(children: filtered.map(_tile).toList()),
      ],
    );
  }

  Widget _tile(GroceryItem item) {
    final colors = context.colors;
    final flags = <Widget>[
      if (item.isLowStock) StatusPill(label: 'Low stock', color: colors.danger),
      if (item.expiryStatus == 'expired')
        StatusPill(
          label: 'Expired ${formatShortDate(item.expiryDate)}',
          color: colors.danger,
        ),
      if (item.expiryStatus == 'expiring_soon')
        StatusPill(
          label:
              'Expires ${item.daysToExpiry == 1 ? 'tomorrow' : 'in ${item.daysToExpiry} days'}',
          color: colors.warning,
        ),
    ];
    final details = [
      _cap(item.location),
      if (item.lowStockThreshold != null)
        'min ${formatQty(item.lowStockThreshold!)} ${item.unit}',
      if (item.expiryDate != null &&
          item.expiryStatus != 'expired' &&
          item.expiryStatus != 'expiring_soon')
        'exp ${formatShortDate(item.expiryDate)}',
    ].join(' · ');
    return ListTile(
      title: Text(item.name),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(details),
          if (flags.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 4, children: flags),
          ],
        ],
      ),
      // Quantity and adjust only, so the row fits phone widths.
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            item.qtyLabel,
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
          ),
          const SizedBox(width: 4),
          IconButton(
            icon: const Icon(Icons.exposure),
            tooltip: 'Adjust ${item.name}',
            onPressed: () => _adjustDialog(item),
          ),
        ],
      ),
      onTap: () => _detailSheet(item),
    );
  }

  Future<void> _adjustDialog(GroceryItem item) async {
    final res = await showAppModal<AdjustResult>(
      context,
      (_) => _AdjustSheet(
        item: item,
        onSave: (m) => widget.api.adjustStock(
          item.id,
          m['delta'] as double,
          m['kind'] as String,
          note: m['note'] as String?,
          batchId: m['batch_id'] as String?,
          expiryDate: m['expiry_date'] is DateTime
              ? m['expiry_date'] as DateTime
              : null,
        ),
      ),
    );
    if (res == null || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          res.queued
              ? 'Saved offline — will sync when the server is reachable.'
              : 'Stock updated',
        ),
      ),
    );
    _reload();
  }

  Future<void> _removeItem(GroceryItem item, BuildContext sheet) async {
    final ok = await confirmDialog(
      context,
      title: 'Remove ${item.name}?',
      message: 'The item will be removed from your stock lists. Its movement history is kept on the server, and you can re-add the same name later.',
      actionLabel: 'Remove',
      destructive: true,
    );
    if (!ok || !mounted) return;
    try {
      await widget.api.archiveGrocery(item.id);
      if (!mounted) return;
      if (sheet.mounted) Navigator.of(sheet).pop();
      _reload();
      showSnack(context, '${item.name} removed');
    } catch (e) {
      if (mounted) {
        showSnack(context, 'Could not remove item. ${friendlyError(e)}');
      }
    }
  }

  static String _movementTitle(Map<String, dynamic> m, String unit) {
    final label = switch (m['kind']?.toString()) {
      'restock' => 'Restocked',
      'purchase' => 'Purchased',
      'consume' => 'Consumed',
      'expired' => 'Expired',
      'adjust' => 'Adjusted',
      final other => _cap(other ?? 'Change'),
    };
    final delta = num.tryParse('${m['delta']}');
    if (delta == null) return label;
    final sign = delta > 0 ? '+' : '−';
    return '$label · $sign${formatQty(delta.abs().toDouble())} $unit';
  }

  static String _movementDetail(Map<String, dynamic> m) {
    final at = parseDateTime(m['created_at']);
    final note = m['note']?.toString() ?? '';
    return [
      if (at != null) formatDate(at.toLocal()),
      if (note.isNotEmpty) note,
    ].join(' · ');
  }

  Future<void> _detailSheet(GroceryItem item) async {
    List<Map<String, dynamic>>? movements;
    try {
      movements = await widget.api.getMovements(item.id);
    } catch (_) {
      movements = null;
    }
    if (!mounted) return;
    await showAppModal<void>(
      context,
      (sheet) => ModalBody(
        title: item.name,
        subtitle:
            '${item.qtyLabel} · ${_cap(item.location)}'
            '${item.expiryDate != null ? ' · expires ${formatDate(item.expiryDate)}' : ''}',
        children: [
          if (item.batches.isNotEmpty) ...[
            const Text(
              'Batches (earliest expiry first)',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            for (final b in item.batches)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(
                  '${formatQty(b.quantity)} ${item.unit}'
                  '${b.expiryDate != null ? ' · expires ${formatDate(b.expiryDate)}' : ' · no expiry'}',
                  style: sheet.caption,
                ),
              ),
            const SizedBox(height: 16),
          ],
          const Text(
            'Recent movements',
            style: TextStyle(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          if (movements == null)
            Text('Couldn’t load history (offline?).', style: sheet.caption)
          else if (movements.isEmpty)
            Text('No movements recorded.', style: sheet.caption)
          else
            for (final m in movements.take(8))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(_movementTitle(m, item.unit)),
                subtitle: Text(_movementDetail(m)),
              ),
          const SizedBox(height: 20),
          // Wraps onto two lines on very narrow phones.
          OverflowBar(
            alignment: MainAxisAlignment.spaceBetween,
            overflowAlignment: OverflowBarAlignment.end,
            overflowSpacing: 8,
            children: [
              TextButton(
                onPressed: () => _removeItem(item, sheet),
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(sheet).colorScheme.error,
                ),
                child: const Text('Remove'),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(sheet),
                    child: const Text('Close'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () {
                      Navigator.pop(sheet);
                      _adjustDialog(item);
                    },
                    child: const Text('Adjust stock'),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _scanFlow() async {
    final code = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const BarcodeScanScreen()),
    );
    if (code == null || !mounted) return;
    await _addItemDialog(initialName: code);
  }

  Future<void> _addItemDialog({String? initialName}) async {
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _GroceryFormDialog(
        initialName: initialName,
        onSubmit: (form) => widget.api.createGrocery(form),
      ),
    );
    if (ok == true && mounted) _reload();
  }
}

class _AdjustSheet extends StatefulWidget {
  final GroceryItem item;
  final Future<AdjustResult> Function(Map<String, Object?> change) onSave;
  const _AdjustSheet({required this.item, required this.onSave});

  @override
  State<_AdjustSheet> createState() => _AdjustSheetState();
}

class _AdjustSheetState extends State<_AdjustSheet> {
  String _kind = 'consume';

  /// Direction of an `adjust` correction.
  bool _adjustUp = true;
  double _qty = 1;
  String? _batchId;
  DateTime? _expiryDate;
  bool _busy = false;
  String? _error;
  final _note = TextEditingController();
  final _qtyCtrl = TextEditingController(text: '1');

  bool get _adds => _kind == 'restock' || (_kind == 'adjust' && _adjustUp);

  void _step(double by) {
    setState(() {
      _qty = (_qty + by).clamp(0.5, 9999).toDouble();
      _qtyCtrl.text = formatQty(_qty);
    });
  }

  Future<void> _submit() async {
    final qty = double.tryParse(_qtyCtrl.text.trim());
    if (qty == null || qty <= 0) {
      setState(() => _error = 'Enter a quantity above zero');
      return;
    }
    if (_kind == 'adjust' && _note.text.trim().isEmpty) {
      setState(() => _error = 'Adjust needs a reason');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.onSave(<String, Object?>{
        'delta': _adds ? qty : -qty,
        'kind': _kind,
        if (_note.text.trim().isNotEmpty) 'note': _note.text.trim(),
        if (_batchId != null) 'batch_id': _batchId,
        if (_adds && _expiryDate != null) 'expiry_date': _expiryDate,
      });
      if (mounted) Navigator.pop(context, result);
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
  void dispose() {
    _note.dispose();
    _qtyCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ModalBody(
      title: 'Adjust ${widget.item.name}',
      subtitle:
          '${widget.item.qtyLabel} in stock. Changes are kept in the history.',
      children: [
        const Text(
          'What happened?',
          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final (value, label) in const [
              ('consume', 'Consumed'),
              ('restock', 'Restocked'),
              ('expired', 'Expired'),
              ('adjust', 'Correction'),
            ])
              ChoiceChip(
                label: Text(label),
                selected: _kind == value,
                onSelected: (_) => setState(() => _kind = value),
              ),
          ],
        ),
        if (_kind == 'adjust') ...[
          const SizedBox(height: 14),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: true, label: Text('Add stock')),
              ButtonSegment(value: false, label: Text('Take away')),
            ],
            selected: {_adjustUp},
            onSelectionChanged: (s) => setState(() => _adjustUp = s.first),
          ),
        ],
        const SizedBox(height: 16),
        Row(
          children: [
            IconButton.outlined(
              icon: const Icon(Icons.remove),
              tooltip: 'Less',
              onPressed: () => _step(-0.5),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _qtyCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[\d.]')),
                ],
                textAlign: TextAlign.center,
                decoration: InputDecoration(
                  labelText: 'Quantity',
                  suffixText: widget.item.unit,
                ),
                onChanged: (v) => _qty = double.tryParse(v) ?? _qty,
              ),
            ),
            const SizedBox(width: 8),
            IconButton.outlined(
              icon: const Icon(Icons.add),
              tooltip: 'More',
              onPressed: () => _step(0.5),
            ),
          ],
        ),
        if (widget.item.batches.isNotEmpty) ...[
          const SizedBox(height: 14),
          DropdownButtonFormField<String?>(
            isExpanded: true,
            initialValue: _batchId,
            decoration: InputDecoration(
              labelText: _adds ? 'Add to batch' : 'Take from batch',
              helperText: _adds
                  ? 'Auto uses the freshest batch'
                  : 'Auto uses the earliest expiry first',
            ),
            items: [
              const DropdownMenuItem<String?>(value: null, child: Text('Auto')),
              for (final b in widget.item.batches)
                DropdownMenuItem<String?>(
                  value: b.id,
                  child: Text(
                    '${formatQty(b.quantity)} ${widget.item.unit} · ${b.expiryDate == null ? 'no expiry' : 'exp ${formatShortDate(b.expiryDate)}'}',
                  ),
                ),
            ],
            onChanged: (v) => setState(() => _batchId = v),
          ),
        ],
        if (_adds) ...[
          const SizedBox(height: 14),
          PickerField(
            label: 'Expiry for this stock (optional)',
            value: _expiryDate == null ? 'Not set' : formatDate(_expiryDate),
            onTap: () async {
              final picked = await showDatePicker(
                context: context,
                initialDate:
                    _expiryDate ?? DateTime.now().add(const Duration(days: 7)),
                firstDate: DateTime.now().subtract(const Duration(days: 365)),
                lastDate: DateTime.now().add(const Duration(days: 3650)),
              );
              if (picked != null) setState(() => _expiryDate = picked);
            },
          ),
        ],
        if (_kind == 'adjust') ...[
          const SizedBox(height: 14),
          TextField(
            controller: _note,
            decoration: const InputDecoration(
              labelText: 'Reason (required)',
              hintText: 'e.g. miscounted during cleaning',
            ),
          ),
        ],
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
                    : const Text('Save change'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _GroceryFormDialog extends StatefulWidget {
  final String? initialName;
  final Future<void> Function(Map<String, Object?> form) onSubmit;
  const _GroceryFormDialog({this.initialName, required this.onSubmit});
  @override
  State<_GroceryFormDialog> createState() => _GroceryFormDialogState();
}

class _GroceryFormDialogState extends State<_GroceryFormDialog> {
  final _form = GlobalKey<FormState>();
  String _name = '';
  String _location = 'pantry';
  String _unit = 'pcs';
  String _qty = '1';
  String _threshold = '';
  DateTime? _expiry;
  bool _busy = false;
  String? _error;

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    _form.currentState!.save();
    final qty = double.tryParse(_qty) ?? 0;
    final thr = double.tryParse(_threshold);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onSubmit(<String, Object?>{
        'name': _name,
        'location': _location,
        'unit': _unit,
        'quantity': qty,
        if (thr != null) 'low_stock_threshold': thr,
        if (_expiry != null) 'expiry_date': isoDate(_expiry!),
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
      title: const Text('Add grocery item'),
      content: DialogBody(
        child: Form(
          key: _form,
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(top: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  initialValue: widget.initialName,
                  decoration: InputDecoration(
                    labelText: widget.initialName == null
                        ? 'Name'
                        : 'Name (prefilled from barcode)',
                  ),
                  validator: (v) =>
                      (v == null || v.trim().isEmpty) ? 'Required' : null,
                  onSaved: (v) => _name = v!.trim(),
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  initialValue: _location,
                  decoration: const InputDecoration(labelText: 'Location'),
                  items: const ['pantry', 'fridge', 'freezer', 'other']
                      .map(
                        (l) => DropdownMenuItem(
                          value: l,
                          child: Text(l[0].toUpperCase() + l.substring(1)),
                        ),
                      )
                      .toList(),
                  onChanged: (v) => setState(() => _location = v ?? 'pantry'),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  initialValue: _unit,
                  decoration: const InputDecoration(
                    labelText: 'Unit (pcs, kg, L, g, pack…)',
                  ),
                  onSaved: (v) => _unit = (v?.trim().isNotEmpty ?? false)
                      ? v!.trim()
                      : 'pcs',
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        initialValue: '1',
                        decoration: const InputDecoration(
                          labelText: 'Quantity',
                        ),
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        onSaved: (v) => _qty = v ?? '1',
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextFormField(
                        decoration: const InputDecoration(
                          labelText: 'Low below (optional)',
                        ),
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        onSaved: (v) => _threshold = v ?? '',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                PickerField(
                  label: 'Expiry date (optional)',
                  value: _expiry == null ? 'None' : formatDate(_expiry),
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate:
                          _expiry ??
                          DateTime.now().add(const Duration(days: 7)),
                      firstDate: DateTime.now().subtract(
                        const Duration(days: 365),
                      ),
                      lastDate: DateTime.now().add(const Duration(days: 3650)),
                    );
                    if (picked != null) setState(() => _expiry = picked);
                  },
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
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
          child: _busy ? const BusyIndicator() : const Text('Add item'),
        ),
      ],
    );
  }
}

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

  void _reload() => setState(() => _future = widget.api.getGrocery());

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
                Row(
                  children: [
                    const Expanded(
                      child: Text('Grocery stock',
                          style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
                    ),
                    IconButton(
                      icon: const Icon(Icons.qr_code_scanner),
                      tooltip: 'Scan barcode',
                      onPressed: _scanFlow,
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                const Text('Tap + to consume or restock. Low and expiring items are flagged.',
                    style: TextStyle(color: kText3, fontSize: 13)),
                const SizedBox(height: 12),
                TextField(
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'Search items',
                  ),
                  onChanged: (v) => setState(() => _search = v.toLowerCase()),
                ),
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final loc in const ['all', 'pantry', 'fridge', 'freezer', 'other'])
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: Text(loc == 'all' ? 'All' : loc[0].toUpperCase() + loc.substring(1)),
                            selected: _location == loc,
                            onSelected: (_) => setState(() => _location = loc),
                          ),
                        ),
                    ],
                  ),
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
                builder: (context, items) {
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
                  return ListView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                    children: [
                      if (lowCount > 0)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Text('$lowCount item(s) below minimum',
                              style: const TextStyle(color: kDanger, fontWeight: FontWeight.w600)),
                        ),
                      Card(
                        child: Column(
                          children: [
                            for (var idx = 0; idx < filtered.length; idx++) ...[
                              if (idx > 0) const Divider(height: 1),
                              _tile(filtered[idx]),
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
        onPressed: _addItemDialog,
        icon: const Icon(Icons.add),
        label: const Text('Add item'),
      ),
    );
  }

  Widget _tile(GroceryItem item) {
    final expiryLabel = switch (item.expiryStatus) {
      'expired' => 'Expired ${formatShortDate(item.expiryDate)}',
      'expiring_soon' =>
        'Expires ${item.daysToExpiry == 1 ? 'tomorrow' : 'in ${item.daysToExpiry} days'}',
      _ => item.expiryDate != null ? 'exp ${formatShortDate(item.expiryDate)}' : null,
    };
    return ListTile(
      title: Text(item.name),
      subtitle: Text([
        item.location,
        if (item.lowStockThreshold != null) 'min ${formatQty(item.lowStockThreshold!)} ${item.unit}',
        if (item.isLowStock) 'Low stock',
        if (expiryLabel != null) expiryLabel,
      ].join(' · ')),
      // Keep the trailing row narrow (qty + button only) so the tile fits
      // phone widths — status text lives in the subtitle above.
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(item.qtyLabel, style: const TextStyle(fontWeight: FontWeight.w600)),
          IconButton(
            icon: const Icon(Icons.add_circle_outline),
            tooltip: 'Adjust ${item.name}',
            onPressed: () => _adjustDialog(item),
          ),
        ],
      ),
      onTap: () => _detailSheet(item),
    );
  }

  Future<void> _adjustDialog(GroceryItem item) async {
    final result = await showModalBottomSheet<Map<String, Object?>>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _AdjustSheet(item: item),
    );
    if (result == null || !mounted) return;
    final delta = result['delta'] as double;
    final kind = result['kind'] as String;
    try {
      final res = await widget.api.adjustStock(item.id, delta, kind,
          note: result['note'] as String?,
          batchId: result['batch_id'] as String?,
          expiryDate: result['expiry_date'] is DateTime
              ? result['expiry_date'] as DateTime
              : null);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(res.queued
            ? 'Saved offline — will sync when the server is reachable.'
            : 'Stock updated'),
      ));
      _reload();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not update stock: $e')));
      }
    }
  }

  Future<void> _detailSheet(GroceryItem item) async {
    List<Map<String, dynamic>>? movements;
    try {
      movements = await widget.api.getMovements(item.id);
    } catch (_) {
      movements = null;
    }
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(item.name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text('${item.qtyLabel} · ${item.location}'
                '${item.expiryDate != null ? ' · expires ${formatDate(item.expiryDate)}' : ''}'),
            if (item.batches.isNotEmpty) ...[
              const SizedBox(height: 14),
              const Text('Batches (earliest expiry first)',
                  style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              for (final b in item.batches)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text(
                    '${formatQty(b.quantity)} ${item.unit}'
                    '${b.expiryDate != null ? ' · expires ${formatDate(b.expiryDate)}' : ' · no expiry'}',
                    style: const TextStyle(color: kText2),
                  ),
                ),
            ],
            const SizedBox(height: 16),
            const Text('Recent movements', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            if (movements == null)
              const Text('Couldn’t load history (offline?).', style: TextStyle(color: kText2))
            else if (movements.isEmpty)
              const Text('No movements recorded.', style: TextStyle(color: kText2))
            else
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.4),
                child: ListView(
                  shrinkWrap: true,
                  children: movements
                      .map((m) => ListTile(
                            dense: true,
                            title: Text('${m['kind']} ${m['delta']}'),
                            subtitle: Text('${m['created_at'] ?? ''} ${m['note'] ?? ''}'),
                          ))
                      .toList(),
                ),
              ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                      onPressed: () => Navigator.pop(context), child: const Text('Close')),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: () {
                      Navigator.pop(context);
                      _adjustDialog(item);
                    },
                    child: const Text('Adjust stock'),
                  ),
                ),
              ],
            ),
          ],
        ),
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
    final form = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => _GroceryFormDialog(initialName: initialName),
    );
    if (form == null || !mounted) return;
    try {
      await widget.api.createGrocery(form);
      _reload();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not add item: $e')));
      }
    }
  }
}

class _AdjustSheet extends StatefulWidget {
  final GroceryItem item;
  const _AdjustSheet({required this.item});

  @override
  State<_AdjustSheet> createState() => _AdjustSheetState();
}

class _AdjustSheetState extends State<_AdjustSheet> {
  String _kind = 'consume';
  double _qty = 1;
  String? _batchId;
  DateTime? _expiryDate;
  final _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  double get _signedDelta {
    // consume/expired decrease; restock/adjust increase as entered
    // (adjust expects an explicit signed amount via stepper direction below).
    return (_kind == 'restock') ? _qty : -_qty;
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Adjust ${widget.item.name} (${widget.item.qtyLabel})',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          const Text('Changes are recorded in the stock history.'),
          const SizedBox(height: 16),
          const Text('What happened?', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          const SizedBox(height: 8),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'consume', label: Text('Consume')),
              ButtonSegment(value: 'restock', label: Text('Restock')),
              ButtonSegment(value: 'expired', label: Text('Expired')),
              ButtonSegment(value: 'adjust', label: Text('Adjust')),
            ],
            selected: {_kind},
            onSelectionChanged: (s) => setState(() => _kind = s.first),
          ),
          if (widget.item.batches.isNotEmpty) ...[
            const SizedBox(height: 12),
            DropdownButtonFormField<String?>(
              initialValue: _batchId,
              decoration: InputDecoration(
                labelText: _kind == 'restock' || _kind == 'adjust'
                    ? 'Add to batch (auto = freshest)'
                    : 'Take from batch (auto = earliest expiry)',
              ),
              items: [
                const DropdownMenuItem<String?>(
                    value: null, child: Text('Auto')),
                for (final b in widget.item.batches)
                  DropdownMenuItem<String?>(
                    value: b.id,
                    child: Text(
                        '${formatQty(b.quantity)} ${widget.item.unit} · ${b.expiryDate == null ? 'no expiry' : 'exp ${formatShortDate(b.expiryDate)}'}'),
                  ),
              ],
              onChanged: (v) => setState(() => _batchId = v),
            ),
          ],
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Expiry for this stock (optional)'),
            subtitle: Text(_expiryDate == null
                ? 'Not set'
                : formatDate(_expiryDate)),
            trailing: const Icon(Icons.calendar_today_outlined),
            onTap: () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: _expiryDate ??
                    DateTime.now().add(const Duration(days: 7)),
                firstDate: DateTime.now().subtract(const Duration(days: 365)),
                lastDate: DateTime.now().add(const Duration(days: 3650)),
              );
              if (picked != null) setState(() => _expiryDate = picked);
            },
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              const Text('Quantity', style: TextStyle(fontWeight: FontWeight.w600)),
              const Spacer(),
              IconButton(
                icon: const Icon(Icons.remove_circle_outline),
                onPressed: () => setState(() => _qty = (_qty - 0.5).clamp(0.5, 9999)),
              ),
              SizedBox(
                width: 72,
                child: TextField(
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[\d.]'))],
                  textAlign: TextAlign.center,
                  controller: TextEditingController(text: formatQty(_qty)),
                  onChanged: (v) => _qty = double.tryParse(v) ?? _qty,
                ),
              ),
              IconButton(
                icon: const Icon(Icons.add_circle_outline),
                onPressed: () => setState(() => _qty = (_qty + 0.5).clamp(0.5, 9999)),
              ),
              Text(widget.item.unit),
            ],
          ),
          if (_kind == 'adjust') ...[
            const SizedBox(height: 8),
            TextField(
              controller: _note,
              decoration: const InputDecoration(
                labelText: 'Reason (required for Adjust)',
                hintText: 'e.g. miscounted during cleaning',
              ),
            ),
          ],
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                    onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: () {
                    // For 'adjust', +/- stepper direction is encoded by sign
                    // in the note flow: positive restock-like unless the user
                    // typed a leading '-' in quantity (not supported) — treat
                    // adjust separately below.
                    final delta = _kind == 'adjust' ? _qty : _signedDelta;
                    if (_kind == 'adjust' && _note.text.trim().isEmpty) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                          content: Text('Adjust needs a reason')));
                      return;
                    }
                    Navigator.pop(context, <String, Object?>{
                      'delta': delta,
                      'kind': _kind,
                      if (_note.text.trim().isNotEmpty) 'note': _note.text.trim(),
                      if (_batchId != null) 'batch_id': _batchId,
                      if (_expiryDate != null) 'expiry_date': _expiryDate,
                    });
                  },
                  child: const Text('Save change'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text('Adjust adds stock; to correct downwards, use Consume with a note.',
              style: TextStyle(color: kText3, fontSize: 12)),
        ],
      ),
    );
  }
}

class _GroceryFormDialog extends StatefulWidget {
  final String? initialName;
  const _GroceryFormDialog({this.initialName});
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

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add grocery item'),
      content: Form(
        key: _form,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: widget.initialName,
                decoration: InputDecoration(
                    labelText: widget.initialName == null
                        ? 'Name'
                        : 'Name (prefilled from barcode)'),
                validator: (v) => (v == null || v.trim().isEmpty) ? 'Required' : null,
                onSaved: (v) => _name = v!.trim(),
              ),
              DropdownButtonFormField<String>(
                initialValue: _location,
                decoration: const InputDecoration(labelText: 'Location'),
                items: const ['pantry', 'fridge', 'freezer', 'other']
                    .map((l) => DropdownMenuItem(value: l, child: Text(l)))
                    .toList(),
                onChanged: (v) => setState(() => _location = v ?? 'pantry'),
              ),
              TextFormField(
                initialValue: _unit,
                decoration: const InputDecoration(labelText: 'Unit (pcs, kg, L, g, pack…)'),
                onSaved: (v) => _unit = (v?.trim().isNotEmpty ?? false) ? v!.trim() : 'pcs',
              ),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      initialValue: '1',
                      decoration: const InputDecoration(labelText: 'Quantity'),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      onSaved: (v) => _qty = v ?? '1',
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextFormField(
                      decoration: const InputDecoration(labelText: 'Low below (optional)'),
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      onSaved: (v) => _threshold = v ?? '',
                    ),
                  ),
                ],
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Expiry date (optional)'),
                subtitle: Text(_expiry == null ? 'None' : formatDate(_expiry)),
                trailing: const Icon(Icons.calendar_today_outlined),
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: _expiry ?? DateTime.now().add(const Duration(days: 7)),
                    firstDate: DateTime.now().subtract(const Duration(days: 365)),
                    lastDate: DateTime.now().add(const Duration(days: 3650)),
                  );
                  if (picked != null) setState(() => _expiry = picked);
                },
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            if (!_form.currentState!.validate()) return;
            _form.currentState!.save();
            final qty = double.tryParse(_qty) ?? 0;
            final thr = double.tryParse(_threshold);
            Navigator.pop(context, <String, Object?>{
              'name': _name,
              'location': _location,
              'unit': _unit,
              'quantity': qty,
              if (thr != null) 'low_stock_threshold': thr,
              if (_expiry != null) 'expiry_date': isoDate(_expiry!),
            });
          },
          child: const Text('Add item'),
        ),
      ],
    );
  }
}

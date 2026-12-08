import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/models.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

class ShoppingScreen extends StatefulWidget {
  final ApiClient api;
  const ShoppingScreen({super.key, required this.api});

  @override
  State<ShoppingScreen> createState() => _ShoppingScreenState();
}

class _ShoppingScreenState extends State<ShoppingScreen> {
  late Future<List<ShoppingList>> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.api.getShoppingLists();
  }

  void _reload() {
    setState(() {
      _future = widget.api.getShoppingLists();
    });
  }

  ShoppingList? _openList(List<ShoppingList> lists) {
    for (final l in lists) {
      if (l.status == 'open') return l;
    }
    return lists.isEmpty ? null : lists.first;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: RefreshIndicator(
        onRefresh: () async {
          _reload();
          await _future;
        },
        child: AsyncBody<List<ShoppingList>>(
          future: _future,
          isEmpty: (lists) => _openList(lists) == null || _openList(lists)!.items.isEmpty,
          empty: Column(children: [
            const Expanded(
              child: EmptyState(
                icon: Icons.shopping_cart_outlined,
                title: 'Nothing to buy',
                message: 'Your shopping list is empty. Low-stock groceries can be added in one tap.',
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 320),
                  child: FilledButton(
                    onPressed: _fromLowStock,
                    child: const Text('Add low-stock items'),
                  ),
                ),
              ),
            ),
          ]),
          onRetry: _reload,
          builder: (context, lists) {
            final list = _openList(lists)!;
            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(list.name, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(
                  list.status == 'open'
                      ? 'Tap the circle when bought. Linked items offer to restock.'
                      : 'This list is completed.',
                  style: const TextStyle(color: kText3, fontSize: 13),
                ),
                const SizedBox(height: 14),
                Card(
                  child: Column(
                    children: [
                      for (var i = 0; i < list.items.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        _itemTile(list, list.items[i]),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _fromLowStock,
                        child: const Text('Add low-stock items'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed: () => _addItemDialog(list),
                        child: const Text('Add item'),
                      ),
                    ),
                  ],
                ),
                if (list.status == 'open') ...[
                  const SizedBox(height: 10),
                  TextButton(
                    onPressed: () => _complete(list),
                    child: const Text('Mark list done'),
                  ),
                ],
              ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _itemTile(ShoppingList list, ShoppingItem item) {
    return CheckboxListTile(
      value: item.checked,
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(item.name,
          style: TextStyle(
              fontWeight: FontWeight.w600,
              decoration: item.checked ? TextDecoration.lineThrough : null,
              color: item.checked ? kText3 : null)),
      subtitle: Text([
        if (item.quantityNeeded != null) '${formatQty(item.quantityNeeded!)} ${item.unit ?? ''}'.trim(),
        if (item.groceryItemId != null) 'linked to stock',
      ].join(' · ')),
      onChanged: list.status == 'open' ? (_) => _toggle(list, item) : null,
    );
  }

  Future<void> _toggle(ShoppingList list, ShoppingItem item) async {
    if (!item.checked && item.groceryItemId != null) {
      final qty = item.quantityNeeded ?? 1;
      final ok = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: Text('Bought ${item.name}?'),
          content: Text('Restock ${formatQty(qty)} ${item.unit ?? ''} in grocery stock too?'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false), child: const Text('Just check off')),
            FilledButton(
                onPressed: () => Navigator.pop(context, true), child: const Text('Restock + check')),
          ],
        ),
      );
      if (ok == null || !mounted) return;
      try {
        if (ok) {
          await widget.api.restockShoppingItem(list.id, item.id, qty);
        } else {
          await widget.api.patchShoppingItem(list.id, item.id, {'checked': true});
        }
        _reload();
      } catch (e) {
        _snack('Could not update: $e');
      }
      return;
    }
    try {
      await widget.api.patchShoppingItem(list.id, item.id, {'checked': !item.checked});
      _reload();
    } catch (e) {
      _snack('Could not update: $e');
    }
  }

  Future<void> _complete(ShoppingList list) async {
    try {
      await widget.api.completeShoppingList(list.id);
      _reload();
    } catch (e) {
      _snack('Could not complete list: $e');
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _fromLowStock() async {
    try {
      await widget.api.createListFromLowStock();
      _reload();
    } on ApiException catch (e) {
      _snack(e.status == 409
          ? 'An open list was already generated today.'
          : e.message);
    } catch (e) {
      _snack('Could not build list: $e');
    }
  }

  Future<void> _addItemDialog(ShoppingList list) async {
    final nameCtrl = TextEditingController();
    final qtyCtrl = TextEditingController(text: '1');
    final unitCtrl = TextEditingController(text: 'pcs');
    bool busy = false;
    String? dialogError;
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: const Text('Add to list'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'Item'),
                  autofocus: true),
              const SizedBox(height: 14),
              TextField(
                  controller: qtyCtrl,
                  decoration: const InputDecoration(labelText: 'Quantity'),
                  keyboardType: TextInputType.number),
              const SizedBox(height: 14),
              TextField(
                  controller: unitCtrl,
                  decoration: const InputDecoration(labelText: 'Unit')),
              if (dialogError != null) ...[
                const SizedBox(height: 10),
                Text(dialogError!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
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
                      if (nameCtrl.text.trim().isEmpty) {
                        setLocal(() => dialogError = 'Item name is required');
                        return;
                      }
                      setLocal(() {
                        busy = true;
                        dialogError = null;
                      });
                      try {
                        await widget.api.addShoppingItem(list.id, {
                          'name': nameCtrl.text.trim(),
                          'quantity_needed': double.tryParse(qtyCtrl.text) ?? 1,
                          'unit': unitCtrl.text.trim(),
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
                  : const Text('Add'),
            ),
          ],
        ),
      ),
    );
    nameCtrl.dispose();
    qtyCtrl.dispose();
    unitCtrl.dispose();
    if (ok == true && mounted) _reload();
  }
}

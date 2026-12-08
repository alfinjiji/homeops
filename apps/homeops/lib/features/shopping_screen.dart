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
    return null;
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
          isEmpty: (lists) => _openList(lists)?.items.isEmpty ?? true,
          empty: EmptyState(
            icon: Icons.shopping_cart_outlined,
            title: 'Nothing to buy',
            message: 'Your shopping list is empty. Add low-stock groceries in one tap, or add items yourself.',
            actionLabel: 'Add low-stock items',
            onAction: _fromLowStock,
            secondaryLabel: 'Add an item',
            onSecondary: _addToCurrentList,
          ),
          onRetry: _reload,
          builder: (context, lists) {
            final list = _openList(lists)!;
            final bought = list.items.where((i) => i.checked).length;
            final total = list.items.length;
            return PageList(
              maxWidth: kFormWidth,
              children: [
                PageHeader(
                  title: list.name,
                  subtitle: '$bought of $total bought',
                  actions: [
                    FilledButton.icon(
                      onPressed: () => _addItemDialog(list),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Add item'),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: bought / total,
                    minHeight: 6,
                    backgroundColor: Theme.of(context)
                        .colorScheme
                        .surfaceContainerHighest,
                  ),
                ),
                const SizedBox(height: 16),
                GroupCard(
                  children: [
                    for (final item in list.items) _itemTile(list, item),
                  ],
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _fromLowStock,
                      icon: const Icon(Icons.playlist_add, size: 18),
                      label: const Text('Add low-stock items'),
                    ),
                    TextButton.icon(
                      onPressed: () => _complete(list),
                      icon: const Icon(Icons.done_all, size: 18),
                      label: const Text('Mark list done'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'Checking off a stock-linked item offers to restock it.',
                  style: context.caption,
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _itemTile(ShoppingList list, ShoppingItem item) {
    final details = [
      if (item.quantityNeeded != null)
        '${formatQty(item.quantityNeeded!)} ${item.unit ?? ''}'.trim(),
      if (item.groceryItemId != null) 'linked to stock',
    ].join(' · ');
    return CheckboxListTile(
      value: item.checked,
      controlAffinity: ListTileControlAffinity.leading,
      title: Text(
        item.name,
        style: TextStyle(
          fontWeight: FontWeight.w600,
          decoration: item.checked ? TextDecoration.lineThrough : null,
          color: item.checked ? context.colors.muted : null,
        ),
      ),
      subtitle: details.isEmpty ? null : Text(details),
      onChanged: (_) => _toggle(list, item),
    );
  }

  /// Adds an item even when no list is open yet.
  Future<void> _addToCurrentList() async {
    try {
      final lists = await widget.api.getShoppingLists();
      final list =
          _openList(lists) ??
          await widget.api.createShoppingList('Shopping list');
      if (!mounted) return;
      await _addItemDialog(list);
    } catch (e) {
      _snack('Could not add an item. ${friendlyError(e)}');
    }
  }

  Future<void> _toggle(ShoppingList list, ShoppingItem item) async {
    if (!item.checked && item.groceryItemId != null) {
      final qty = item.quantityNeeded ?? 1;
      final ok = await showDialog<bool>(
        context: context,
        builder: (_) => AlertDialog(
          title: Text('Bought ${item.name}?'),
          content: Text(
            'Restock ${formatQty(qty)} ${item.unit ?? ''} in grocery stock too?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Just check off'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Restock + check'),
            ),
          ],
        ),
      );
      if (ok == null || !mounted) return;
      try {
        if (ok) {
          await widget.api.restockShoppingItem(list.id, item.id, qty);
        } else {
          await widget.api.patchShoppingItem(list.id, item.id, {
            'checked': true,
          });
        }
        _reload();
      } catch (e) {
        _snack('Could not update. ${friendlyError(e)}');
      }
      return;
    }
    try {
      await widget.api.patchShoppingItem(list.id, item.id, {
        'checked': !item.checked,
      });
      _reload();
    } catch (e) {
      _snack('Could not update. ${friendlyError(e)}');
    }
  }

  Future<void> _complete(ShoppingList list) async {
    try {
      await widget.api.completeShoppingList(list.id);
      _reload();
    } catch (e) {
      _snack('Could not complete the list. ${friendlyError(e)}');
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    showSnack(context, msg);
  }

  Future<void> _fromLowStock() async {
    try {
      await widget.api.createListFromLowStock();
      _reload();
    } on ApiException catch (e) {
      _snack(
        e.status == 409
            ? 'An open list was already generated today.'
            : e.message,
      );
    } catch (e) {
      _snack('Could not build the list. ${friendlyError(e)}');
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
          content: DialogBody(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(top: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(labelText: 'Item'),
                    autofocus: true,
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: qtyCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Quantity',
                          ),
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: unitCtrl,
                          decoration: const InputDecoration(labelText: 'Unit'),
                        ),
                      ),
                    ],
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
                          dialogError = friendlyError(e);
                        });
                      }
                    },
              child: busy ? const BusyIndicator() : const Text('Add'),
            ),
          ],
        ),
      ),
    );
    // Left to the garbage collector: the dialog still reads them while its
    // exit animation runs.
    if (ok == true && mounted) _reload();
  }
}

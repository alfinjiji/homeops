import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/models.dart';
import '../src/theme.dart';
import '../src/widgets.dart';
import 'bill_forms.dart';
import 'bill_trend.dart';

/// The house's electricity, water, broadband and waste bills: when each was
/// last paid, what was used, and where to enter or upload the next one.
class UtilitiesScreen extends StatefulWidget {
  final ApiClient api;
  final void Function(String billId) onOpenBill;
  const UtilitiesScreen({super.key, required this.api, required this.onOpenBill});

  @override
  State<UtilitiesScreen> createState() => _UtilitiesScreenState();
}

class _UtilitiesScreenState extends State<UtilitiesScreen> {
  late Future<Dashboard> _future = widget.api.getDashboard();
  String? _selected;
  int _version = 0;

  void _reload() => setState(() {
        _version++;
        _future = widget.api.getDashboard();
      });

  static bool _isUtility(BillOverview b) =>
      b.unit != null || billPresets.any((p) => p.category == b.category);

  Future<void> _add(String? preset) async {
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => BillFormDialog(
          preset: preset, onSubmit: (form) => widget.api.createBill(form)),
    );
    if (ok == true && mounted) _reload();
  }

  Future<void> _record(BillOverview b) async {
    final ok = await showPaymentSheet(
      context,
      PaymentSheet(
        api: widget.api,
        billId: b.billId,
        billName: b.name,
        currency: b.currency,
        unit: b.unit,
      ),
    );
    if (ok && mounted) {
      _selected = b.billId;
      _reload();
      showSnack(context, 'Payment recorded');
    }
  }

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: () async {
        _reload();
        await _future;
      },
      child: AsyncBody<Dashboard>(
        future: _future,
        isEmpty: (_) => false,
        empty: const SizedBox.shrink(),
        onRetry: _reload,
        builder: (context, data) {
          // Electricity first, in the order of the presets.
          int rank(BillOverview b) {
            final i = billPresets.indexWhere((p) => p.category == b.category);
            return i < 0 ? billPresets.length : i;
          }

          final bills = data.billsOverview.where(_isUtility).toList()
            ..sort((a, b) => rank(a) != rank(b)
                ? rank(a).compareTo(rank(b))
                : a.name.toLowerCase().compareTo(b.name.toLowerCase()));
          final missing = billPresets
              .where((p) => !bills.any((b) => b.category == p.category))
              .toList();
          final selected = bills.isEmpty
              ? null
              : bills.firstWhere(
                  (b) => b.billId == _selected,
                  orElse: () => bills.firstWhere((b) => b.lastPaidAt != null,
                      orElse: () => bills.first),
                );
          return PageList(children: [
            PageHeader(
              title: 'Utilities',
              subtitle: 'Your house bills: what you used and when you last paid.',
              actions: [
                if (context.isWide)
                  FilledButton.icon(
                    onPressed: () => _add(null),
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Add bill'),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            if (bills.isNotEmpty)
              StatGrid(
                columns: const [3, 2],
                minTileWidth: 250,
                children: [for (final b in bills) _card(context, b, b == selected)],
              ),
            if (missing.isNotEmpty) ...[
              SectionLabel(bills.isEmpty ? 'What do you pay for?' : 'Add another'),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final p in missing)
                  ActionChip(
                    key: ValueKey('add-${p.label}'),
                    avatar: Icon(p.icon, size: 16),
                    label: Text(p.label),
                    onPressed: () => _add(p.label),
                  ),
              ]),
            ],
            if (selected != null) ...[
              BillTrend(
                key: ValueKey('${selected.billId}-$_version'),
                api: widget.api,
                billId: selected.billId,
                currency: selected.currency,
                unit: selected.unit,
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => widget.onOpenBill(selected.billId),
                  icon: const Icon(Icons.history, size: 18),
                  label: Text('${selected.name} history and attached bills'),
                ),
              ),
            ],
          ]);
        },
      ),
    );
  }

  Widget _card(BuildContext context, BillOverview b, bool selected) {
    final colors = context.colors;
    final paid = b.lastPaidAt;
    return Card(
      shape: selected
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(kRadius),
              side: const BorderSide(color: kLink, width: 1.5),
            )
          : null,
      child: InkWell(
        key: ValueKey('utility-${b.billId}'),
        onTap: () => setState(() => _selected = b.billId),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                IconBadge(billIcon(b.category), color: kLink),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(b.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
              ]),
              const SizedBox(height: 12),
              Text(
                paid == null ? 'Not recorded' : formatMoney(b.lastPaidCents, b.currency),
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
              ),
              Text(
                paid == null
                    ? 'Add when you last paid it'
                    : [
                        'Last paid ${formatDate(paid)}',
                        if (b.lastUnits != null) '${formatQty(b.lastUnits!)} ${b.unit ?? 'units'}',
                      ].join(' · '),
                style: context.caption,
              ),
              if (b.nextDue != null)
                Text('Next due ${formatDate(b.nextDue)}',
                    style: context.caption.copyWith(color: colors.muted)),
              const Spacer(),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () => _record(b),
                  icon: const Icon(Icons.upload_file_outlined, size: 18),
                  label: const Text('Enter or upload bill'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

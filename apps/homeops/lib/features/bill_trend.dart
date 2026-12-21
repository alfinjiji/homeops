import 'package:intl/intl.dart' hide TextDirection;
import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/charts.dart';
import '../src/format.dart';
import '../src/models.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

/// Twelve months of what one bill cost, and the units used when recorded.
/// Hides itself when there is nothing to draw or the request fails, so the
/// rest of the page still works offline.
class BillTrend extends StatefulWidget {
  final ApiClient api;
  final String billId;
  final String currency;
  final String? unit;
  const BillTrend({
    super.key,
    required this.api,
    required this.billId,
    required this.currency,
    this.unit,
  });

  @override
  State<BillTrend> createState() => _BillTrendState();
}

class _BillTrendState extends State<BillTrend> {
  late final Future<List<TrendPoint>> _future =
      widget.api.getBillTrends(billId: widget.billId, months: 12);

  String _month(String yyyyMm) {
    final d = DateTime.tryParse('$yyyyMm-01');
    return d == null ? yyyyMm : DateFormat.MMM().format(d);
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
        final total = points.fold<int>(0, (a, p) => a + p.totalCents);
        final units = points.fold<double>(0, (a, p) => a + (p.units ?? 0));
        final unit = widget.unit ?? 'units';
        Widget card(String title, Widget chart) => Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 12),
                    chart,
                  ],
                ),
              ),
            );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SectionLabel('Spending trend'),
            card(
              'Last 12 months: ${formatMoney(total, widget.currency)}',
              BarChart(
                format: (v) => formatMoney((v * 100).round(), widget.currency).replaceAll('.00', ''),
                bars: [for (final p in points) Bar(_month(p.month), p.totalCents / 100)],
              ),
            ),
            if (units > 0) ...[
              const SizedBox(height: 12),
              card(
                'Used: ${formatQty(units)} $unit',
                BarChart(
                  format: (v) => '${formatQty(v.roundToDouble())} $unit',
                  bars: [for (final p in points) Bar(_month(p.month), p.units ?? 0)],
                ),
              ),
            ],
            const SizedBox(height: 4),
            Text('Months are when you paid.', style: context.caption),
          ],
        );
      },
    );
  }
}

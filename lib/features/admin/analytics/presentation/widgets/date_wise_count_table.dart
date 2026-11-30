import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../../core/theme/tokens.dart';
import '../../../../../ui/primitives/primitives.dart';
import '../../domain/analytics_models.dart';
import 'analytics_section_card.dart';

/// Exact enquiry counts per day / week / month (newest first) for the selected
/// range — the numbers behind the trend line. Shows [initialRows] until
/// "Show all" is tapped.
class DateWiseCountTable extends StatefulWidget {
  const DateWiseCountTable({
    super.key,
    required this.data,
    required this.bucket,
    this.initialRows = 14,
  });

  final List<SeriesPoint> data;
  final TimeBucket bucket;
  final int initialRows;

  /// Row label for a bucket start, e.g. `Mon, 30 Nov` / `Week of 23 Nov` / `Nov 2026`.
  static String labelFor(DateTime x, TimeBucket bucket) {
    switch (bucket) {
      case TimeBucket.day:
        return DateFormat('EEE, d MMM yyyy').format(x);
      case TimeBucket.week:
        return 'Week of ${DateFormat('d MMM yyyy').format(x)}';
      case TimeBucket.month:
        return DateFormat('MMM yyyy').format(x);
    }
  }

  @override
  State<DateWiseCountTable> createState() => _DateWiseCountTableState();
}

class _DateWiseCountTableState extends State<DateWiseCountTable> {
  bool _showAll = false;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final rows = [...widget.data]..sort((a, b) => b.x.compareTo(a.x));
    final total = rows.fold<int>(0, (sum, p) => sum + p.count);
    final busiest = rows.fold<int>(0, (m, p) => p.count > m ? p.count : m);
    final visible = _showAll ? rows : rows.take(widget.initialRows).toList();
    final unit = switch (widget.bucket) {
      TimeBucket.day => 'Date',
      TimeBucket.week => 'Week',
      TimeBucket.month => 'Month',
    };

    return AnalyticsSectionCard(
      eyebrow: '${widget.bucket.label} count',
      title: 'Enquiries by $unit',
      subtitle: '$total enquiries in this range',
      child: rows.isEmpty
          ? const AnalyticsEmptyState(icon: Icons.calendar_month_rounded)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: AppTokens.space2),
                  child: Row(
                    children: [
                      Expanded(child: Eyebrow(unit)),
                      const Eyebrow('Enquiries'),
                    ],
                  ),
                ),
                for (final p in visible)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: AppTokens.space2),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            DateWiseCountTable.labelFor(p.x, widget.bucket),
                            style: t.bodyMedium?.copyWith(
                              color: p.count == 0 ? cs.onSurfaceVariant : cs.onSurface,
                            ),
                          ),
                        ),
                        Text(
                          '${p.count}',
                          style: t.bodyMedium?.copyWith(
                            fontWeight: p.count == busiest && busiest > 0
                                ? FontWeight.w800
                                : FontWeight.w600,
                            color: p.count == 0 ? cs.onSurfaceVariant : cs.onSurface,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                if (rows.length > widget.initialRows)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: () => setState(() => _showAll = !_showAll),
                      child: Text(_showAll ? 'Show less' : 'Show all ${rows.length}'),
                    ),
                  ),
              ],
            ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../../../core/theme/tokens.dart';
import '../../data/analytics_repository.dart';
import '../../domain/profit_metrics.dart';
import '../analytics_controller.dart';
import 'analytics_section_card.dart';
import 'analytics_state_views.dart';

final profitReportProvider = FutureProvider.autoDispose<ProfitReport>((ref) async {
  final analytics = await ref.watch(analyticsControllerProvider.future);
  final rows = await ref.watch(analyticsRawRowsProvider.future);
  final filtered = rows.where((r) => matchesAnalyticsFilters(r, analytics.filters)).toList();
  final profitRows = <ProfitBookingRow>[];
  for (final row in filtered) {
    final id = row['id'] as String? ?? '';
    if (id.isEmpty) continue;
    final built = profitRowFrom(id, row, row);
    if (built != null) profitRows.add(built);
  }
  final range = analytics.filters.dateRange;
  return buildProfitReport(rows: profitRows, rangeStart: range.start, rangeEnd: range.end);
});

class AnalyticsProfitTab extends ConsumerWidget {
  const AnalyticsProfitTab({super.key, required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reportAsync = ref.watch(profitReportProvider);
    return reportAsync.when(
      loading: () => const AnalyticsLoadingView(),
      error: (e, _) => AnalyticsErrorView(error: e.toString(), onRetry: onRetry),
      data: (report) {
        final fmt = NumberFormat.currency(locale: 'en_IN', symbol: '₹', decimalDigits: 0);
        return ListView(
          padding: const EdgeInsets.fromLTRB(
            AppTokens.space4,
            AppTokens.space3,
            AppTokens.space4,
            96,
          ),
          children: [
            AnalyticsSectionCard(
              title: 'Profit overview',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Charged: ${fmt.format(report.totalCharged)}'),
                  Text('Expenses: ${fmt.format(report.totalExpenses)}'),
                  Text(
                    'Profit: ${fmt.format(report.totalProfit)}'
                    '${report.averageMarginPercent != null ? ' · avg margin ${report.averageMarginPercent!.toStringAsFixed(0)}%' : ''}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Text('${report.bookingCount} bookings in range'),
                ],
              ),
            ),
            const SizedBox(height: AppTokens.space4),
            AnalyticsSectionCard(
              title: 'Profit by month',
              child: report.profitByMonth.isEmpty
                  ? const Text('No data')
                  : Column(
                      children: [
                        for (final m in report.profitByMonth)
                          ListTile(
                            dense: true,
                            title: Text(m.monthKey),
                            trailing: Text(fmt.format(m.profit)),
                          ),
                      ],
                    ),
            ),
            const SizedBox(height: AppTokens.space4),
            AnalyticsSectionCard(
              title: 'Margin % by event type (min 3)',
              child: report.marginByEventType.isEmpty
                  ? const Text('Not enough bookings per type')
                  : Column(
                      children: [
                        for (final t in report.marginByEventType)
                          ListTile(
                            dense: true,
                            title: Text(t.eventType),
                            subtitle: Text('${t.count} bookings'),
                            trailing: Text('${t.marginPercent.toStringAsFixed(0)}%'),
                          ),
                      ],
                    ),
            ),
            const SizedBox(height: AppTokens.space4),
            AnalyticsSectionCard(
              title: 'Expenses by category',
              child: report.expensesByCategory.isEmpty
                  ? const Text('No expenses')
                  : Column(
                      children: [
                        for (final c in report.expensesByCategory)
                          ListTile(
                            dense: true,
                            title: Text(c.category),
                            trailing: Text(fmt.format(c.amount)),
                          ),
                      ],
                    ),
            ),
            const SizedBox(height: AppTokens.space4),
            AnalyticsSectionCard(
              title: 'Bookings with no expenses recorded: ${report.noExpensesCount}',
              child: report.noExpenseEnquiryIds.isEmpty
                  ? const Text('All covered')
                  : Text(
                      report.noExpenseEnquiryIds.take(20).join(', ') +
                          (report.noExpenseEnquiryIds.length > 20 ? '…' : ''),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
            ),
          ],
        );
      },
    );
  }
}

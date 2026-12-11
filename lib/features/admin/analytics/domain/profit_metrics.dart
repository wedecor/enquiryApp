import '../../../../core/constants/status_vocabulary.dart';
import 'pipeline_metrics.dart';

/// One booking's expense/profit row for analytics (joined enquiry + financial summary).
class ProfitBookingRow {
  const ProfitBookingRow({
    required this.enquiryId,
    required this.eventDate,
    required this.eventType,
    required this.statusValue,
    required this.totalCost,
    required this.expenseTotal,
    required this.expenseCount,
    required this.expensesNotNeeded,
    required this.expenseByCategory,
  });

  final String enquiryId;
  final DateTime? eventDate;
  final String eventType;
  final String statusValue;
  final double? totalCost;
  final double expenseTotal;
  final int expenseCount;
  final bool expensesNotNeeded;
  final Map<String, double> expenseByCategory;

  double? get profit => totalCost == null ? null : totalCost! - expenseTotal;

  double? get marginPercent {
    final p = profit;
    if (p == null || totalCost == null || totalCost == 0) return null;
    return (p / totalCost!) * 100;
  }

  bool get hasExpenses => expenseCount > 0 || expenseTotal > 0;
}

/// Aggregate profit analytics over a date range (by event date).
class ProfitReport {
  const ProfitReport({
    required this.totalCharged,
    required this.totalExpenses,
    required this.totalProfit,
    required this.averageMarginPercent,
    required this.profitByMonth,
    required this.marginByEventType,
    required this.expensesByCategory,
    required this.noExpensesCount,
    required this.noExpenseEnquiryIds,
    required this.bookingCount,
  });

  final double totalCharged;
  final double totalExpenses;
  final double totalProfit;
  final double? averageMarginPercent;
  final List<({String monthKey, double profit})> profitByMonth;
  final List<({String eventType, double marginPercent, int count})> marginByEventType;
  final List<({String category, double amount})> expensesByCategory;
  final int noExpensesCount;
  final List<String> noExpenseEnquiryIds;
  final int bookingCount;
}

/// [end] is exclusive (same convention as [DateRange]).
bool _inRange(DateTime? d, DateTime start, DateTime end) {
  if (d == null) return false;
  final day = DateTime(d.year, d.month, d.day);
  final s = DateTime(start.year, start.month, start.day);
  return !day.isBefore(s) && day.isBefore(end);
}

/// Include completed, approved, or cancelled-with-expenses (or ever-approved cancel).
bool isProfitEligible(Map<String, dynamic> enquiry, Map<String, dynamic>? summary) {
  final status = EnquiryStatus.fromValue(enquiry['statusValue'] as String?);
  final expenseCount = (summary?['expenseCount'] is num)
      ? (summary!['expenseCount'] as num).toInt()
      : 0;
  final expenseTotal = metricNum(summary?['expenseTotal']) ?? 0;
  final hasExpenses = expenseCount > 0 || expenseTotal > 0;
  if (status == EnquiryStatus.approved || status == EnquiryStatus.completed) return true;
  if (status == EnquiryStatus.cancelled) {
    if (hasExpenses) return true;
    if (enquiry['approvedAt'] != null) return true;
  }
  return false;
}

ProfitBookingRow? profitRowFrom(
  String enquiryId,
  Map<String, dynamic> enquiry,
  Map<String, dynamic>? summary,
) {
  if (!isProfitEligible(enquiry, summary)) return null;
  final byCat = <String, double>{};
  final raw = summary?['expenseByCategory'];
  if (raw is Map) {
    raw.forEach((k, v) {
      if (v is num) byCat[k.toString()] = v.toDouble();
    });
  }
  return ProfitBookingRow(
    enquiryId: enquiryId,
    eventDate: metricDate(enquiry['eventDate'] ?? enquiry['eventStartDate']),
    eventType: eventTypeOf(enquiry),
    statusValue: (enquiry['statusValue'] as String?) ?? '',
    totalCost: metricNum(summary?['totalCost'] ?? enquiry['totalCost']),
    expenseTotal: metricNum(summary?['expenseTotal']) ?? 0,
    expenseCount: (summary?['expenseCount'] is num) ? (summary!['expenseCount'] as num).toInt() : 0,
    expensesNotNeeded: summary?['expensesNotNeeded'] == true,
    expenseByCategory: byCat,
  );
}

ProfitReport buildProfitReport({
  required List<ProfitBookingRow> rows,
  required DateTime rangeStart,
  required DateTime rangeEnd,
  int minTypeBookings = 3,
}) {
  final inRange = rows.where((r) => _inRange(r.eventDate, rangeStart, rangeEnd)).toList();
  double charged = 0;
  double expenses = 0;
  double profitSum = 0;
  double marginSum = 0;
  int marginN = 0;
  final byMonth = <String, double>{};
  final typeMargins = <String, List<double>>{};
  final byCat = <String, double>{};
  final noExpenseIds = <String>[];

  for (final r in inRange) {
    final c = r.totalCost ?? 0;
    charged += c;
    expenses += r.expenseTotal;
    final p = r.profit ?? (r.totalCost == null ? -r.expenseTotal : r.totalCost! - r.expenseTotal);
    // When no totalCost, still count expenses as negative contribution to totalProfit.
    if (r.totalCost == null) {
      profitSum -= r.expenseTotal;
    } else {
      profitSum += p;
    }
    final m = r.marginPercent;
    if (m != null) {
      marginSum += m;
      marginN += 1;
      typeMargins.putIfAbsent(r.eventType, () => []).add(m);
    }
    final d = r.eventDate;
    if (d != null) {
      final key = '${d.year}-${d.month.toString().padLeft(2, '0')}';
      byMonth[key] = (byMonth[key] ?? 0) + (r.totalCost == null ? -r.expenseTotal : p);
    }
    r.expenseByCategory.forEach((k, v) {
      byCat[k] = (byCat[k] ?? 0) + v;
    });
    if (!r.hasExpenses && !r.expensesNotNeeded) {
      noExpenseIds.add(r.enquiryId);
    }
  }

  final monthList = byMonth.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
  final typeList = <({String eventType, double marginPercent, int count})>[];
  typeMargins.forEach((type, margins) {
    if (margins.length < minTypeBookings) return;
    final avg = margins.reduce((a, b) => a + b) / margins.length;
    typeList.add((eventType: type, marginPercent: avg, count: margins.length));
  });
  typeList.sort((a, b) => b.marginPercent.compareTo(a.marginPercent));

  final catList = byCat.entries.map((e) => (category: e.key, amount: e.value)).toList()
    ..sort((a, b) => b.amount.compareTo(a.amount));

  return ProfitReport(
    totalCharged: charged,
    totalExpenses: expenses,
    totalProfit: profitSum,
    averageMarginPercent: marginN == 0 ? null : marginSum / marginN,
    profitByMonth: monthList.map((e) => (monthKey: e.key, profit: e.value)).toList(),
    marginByEventType: typeList,
    expensesByCategory: catList,
    noExpensesCount: noExpenseIds.length,
    noExpenseEnquiryIds: noExpenseIds,
    bookingCount: inRange.length,
  );
}

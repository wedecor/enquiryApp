import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/features/admin/analytics/domain/profit_metrics.dart';

void main() {
  test('buildProfitReport aggregates charged, expenses, profit, categories', () {
    final rows = [
      ProfitBookingRow(
        enquiryId: 'a',
        eventDate: DateTime(2026, 12, 5),
        eventType: 'wedding',
        statusValue: 'completed',
        totalCost: 10000,
        expenseTotal: 2000,
        expenseCount: 2,
        expensesNotNeeded: false,
        expenseByCategory: {'flowers': 1500, 'labour': 500},
      ),
      ProfitBookingRow(
        enquiryId: 'b',
        eventDate: DateTime(2026, 12, 10),
        eventType: 'wedding',
        statusValue: 'approved',
        totalCost: 8000,
        expenseTotal: 1000,
        expenseCount: 1,
        expensesNotNeeded: false,
        expenseByCategory: {'transport': 1000},
      ),
      ProfitBookingRow(
        enquiryId: 'c',
        eventDate: DateTime(2026, 12, 12),
        eventType: 'birthday',
        statusValue: 'completed',
        totalCost: 5000,
        expenseTotal: 0,
        expenseCount: 0,
        expensesNotNeeded: false,
        expenseByCategory: const {},
      ),
      // Outside range
      ProfitBookingRow(
        enquiryId: 'd',
        eventDate: DateTime(2026, 1, 1),
        eventType: 'wedding',
        statusValue: 'completed',
        totalCost: 99999,
        expenseTotal: 1,
        expenseCount: 1,
        expensesNotNeeded: false,
        expenseByCategory: const {'misc': 1},
      ),
    ];

    final report = buildProfitReport(
      rows: rows,
      rangeStart: DateTime(2026, 12, 1),
      // Exclusive end (DateRange convention): include through 31 Dec.
      rangeEnd: DateTime(2027, 1, 1),
      minTypeBookings: 2,
    );

    expect(report.bookingCount, 3);
    expect(report.totalCharged, 23000);
    expect(report.totalExpenses, 3000);
    expect(report.totalProfit, 20000);
    expect(report.noExpensesCount, 1);
    expect(report.noExpenseEnquiryIds, ['c']);
    expect(report.expensesByCategory.first.category, 'flowers');
    expect(report.marginByEventType.single.eventType, 'wedding');
    expect(report.profitByMonth.single.monthKey, '2026-12');
  });

  test('cancelled with expenses is eligible', () {
    expect(
      isProfitEligible(
        {'statusValue': 'cancelled', 'approvedAt': null},
        {'expenseCount': 1, 'expenseTotal': 100},
      ),
      isTrue,
    );
    expect(isProfitEligible({'statusValue': 'new'}, null), isFalse);
  });
}

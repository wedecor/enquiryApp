import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/features/enquiries/domain/expense.dart';

void main() {
  group('Expense.isValidAmount', () {
    test('rejects zero / negative / over cap', () {
      expect(Expense.isValidAmount(0), isFalse);
      expect(Expense.isValidAmount(-1), isFalse);
      expect(Expense.isValidAmount(1000001), isFalse);
      expect(Expense.isValidAmount(1), isTrue);
      expect(Expense.isValidAmount(1000000), isTrue);
    });
  });

  group('ExpenseProfitSummary', () {
    test('with totalCost shows profit and margin', () {
      final s = ExpenseProfitSummary.fromTotals(
        totalCost: 10000,
        expenseTotal: 2500,
        expenseCount: 2,
      );
      expect(s.profit, 7500);
      expect(s.marginPercent, 75);
    });

    test('without totalCost profit is null', () {
      final s = ExpenseProfitSummary.fromTotals(
        totalCost: null,
        expenseTotal: 500,
        expenseCount: 1,
      );
      expect(s.profit, isNull);
      expect(s.marginPercent, isNull);
    });
  });

  group('shouldShowExpensesSection', () {
    test('approved / completed always', () {
      expect(
        shouldShowExpensesSection(statusValue: 'approved', hasExpenses: false, everApproved: false),
        isTrue,
      );
      expect(
        shouldShowExpensesSection(statusValue: 'completed', hasExpenses: false, everApproved: true),
        isTrue,
      );
    });

    test('cancelled only with expenses or ever approved', () {
      expect(
        shouldShowExpensesSection(
          statusValue: 'cancelled',
          hasExpenses: false,
          everApproved: false,
        ),
        isFalse,
      );
      expect(
        shouldShowExpensesSection(statusValue: 'cancelled', hasExpenses: true, everApproved: false),
        isTrue,
      );
      expect(
        shouldShowExpensesSection(statusValue: 'cancelled', hasExpenses: false, everApproved: true),
        isTrue,
      );
    });

    test('new enquiry hidden', () {
      expect(
        shouldShowExpensesSection(statusValue: 'new', hasExpenses: false, everApproved: false),
        isFalse,
      );
    });
  });
}

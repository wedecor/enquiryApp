import 'package:cloud_firestore/cloud_firestore.dart';

/// Payment mode for an event expense.
enum ExpenseMode {
  cash('cash'),
  upi('upi'),
  bank('bank'),
  card('card'),
  other('other');

  const ExpenseMode(this.value);
  final String value;

  static ExpenseMode? fromValue(String? raw) {
    if (raw == null) return null;
    final v = raw.trim().toLowerCase();
    for (final m in ExpenseMode.values) {
      if (m.value == v) return m;
    }
    return null;
  }

  String get label {
    switch (this) {
      case ExpenseMode.cash:
        return 'Cash';
      case ExpenseMode.upi:
        return 'UPI';
      case ExpenseMode.bank:
        return 'Bank';
      case ExpenseMode.card:
        return 'Card';
      case ExpenseMode.other:
        return 'Other';
    }
  }
}

/// `enquiries/{id}/expenses/{expenseId}` — admin-only money out for a booking.
class Expense {
  const Expense({
    required this.id,
    required this.amount,
    required this.category,
    this.paidTo,
    required this.date,
    required this.mode,
    this.note,
    this.billPath,
    this.createdAt,
    this.createdBy,
    this.updatedAt,
    this.updatedBy,
  });

  final String id;
  final double amount;
  final String category;
  final String? paidTo;
  final DateTime date;
  final ExpenseMode mode;
  final String? note;

  /// Storage path `enquiries/{id}/expenses/{file}` — never a download URL.
  final String? billPath;
  final DateTime? createdAt;
  final String? createdBy;
  final DateTime? updatedAt;
  final String? updatedBy;

  static const maxAmount = 1000000.0;
  static const maxPaidTo = 80;
  static const maxNote = 300;
  static const maxCategory = 60;
  static const maxBillPath = 300;

  static bool isValidAmount(num? n) => n != null && n > 0 && n <= maxAmount;

  factory Expense.fromDoc(DocumentSnapshot<Map<String, dynamic>> doc) {
    final data = doc.data() ?? const <String, dynamic>{};
    return Expense.fromMap(doc.id, data);
  }

  factory Expense.fromMap(String id, Map<String, dynamic> data) {
    DateTime? ts(Object? raw) {
      if (raw is Timestamp) return raw.toDate();
      if (raw is DateTime) return raw;
      return null;
    }

    final amountRaw = data['amount'];
    final amount = amountRaw is num ? amountRaw.toDouble() : 0.0;
    final mode = ExpenseMode.fromValue(data['mode'] as String?) ?? ExpenseMode.other;
    return Expense(
      id: id,
      amount: amount,
      category: (data['category'] as String?)?.trim() ?? '',
      paidTo: (data['paidTo'] as String?)?.trim(),
      date: ts(data['date']) ?? DateTime.now(),
      mode: mode,
      note: (data['note'] as String?)?.trim(),
      billPath: (data['billPath'] as String?)?.trim(),
      createdAt: ts(data['createdAt']),
      createdBy: data['createdBy'] as String?,
      updatedAt: ts(data['updatedAt']),
      updatedBy: data['updatedBy'] as String?,
    );
  }

  /// Client create/update payload (timestamps filled by caller).
  Map<String, Object?> toWriteMap({required String uid, required bool isCreate}) {
    final cat = category.trim();
    final paid = paidTo?.trim();
    final n = note?.trim();
    final bill = billPath?.trim();
    return {
      'amount': amount,
      'category': cat.length > maxCategory ? cat.substring(0, maxCategory) : cat,
      if (paid != null && paid.isNotEmpty)
        'paidTo': paid.length > maxPaidTo ? paid.substring(0, maxPaidTo) : paid,
      'date': Timestamp.fromDate(date),
      'mode': mode.value,
      if (n != null && n.isNotEmpty) 'note': n.length > maxNote ? n.substring(0, maxNote) : n,
      if (bill != null && bill.isNotEmpty) 'billPath': bill,
      if (isCreate) 'createdBy': uid,
      'updatedBy': uid,
    };
  }
}

/// Pure profit math for the expenses summary card and tests.
class ExpenseProfitSummary {
  const ExpenseProfitSummary({
    required this.charged,
    required this.expenseTotal,
    required this.expenseCount,
    required this.profit,
    required this.marginPercent,
  });

  final double? charged;
  final double expenseTotal;
  final int expenseCount;

  /// null when [charged] is null.
  final double? profit;
  final double? marginPercent;

  static ExpenseProfitSummary fromTotals({
    double? totalCost,
    required double expenseTotal,
    required int expenseCount,
  }) {
    final charged = totalCost;
    final profit = charged == null ? null : charged - expenseTotal;
    final margin = (charged == null || charged == 0) ? null : (profit! / charged) * 100;
    return ExpenseProfitSummary(
      charged: charged,
      expenseTotal: expenseTotal,
      expenseCount: expenseCount,
      profit: profit,
      marginPercent: margin,
    );
  }
}

/// Whether the Expenses section should show for this enquiry (admin UI gate).
bool shouldShowExpensesSection({
  required String? statusValue,
  required bool hasExpenses,
  required bool everApproved,
}) {
  final s = (statusValue ?? '').trim().toLowerCase();
  if (s == 'approved' || s == 'completed' || s == 'confirmed' || s == 'scheduled') {
    return true;
  }
  if (s == 'cancelled' && (hasExpenses || everApproved)) return true;
  return false;
}

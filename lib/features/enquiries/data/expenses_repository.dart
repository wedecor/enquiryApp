import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/enquiry_financials.dart';
import '../../../core/services/firestore_service.dart';
import '../domain/expense.dart';

final expensesRepositoryProvider = Provider<ExpensesRepository>((ref) {
  return ExpensesRepository(ref.watch(firestoreServiceProvider).firestore);
});

final enquiryExpensesProvider = StreamProvider.family<List<Expense>, String>((ref, enquiryId) {
  return ref.watch(expensesRepositoryProvider).watchExpenses(enquiryId);
});

class ExpensesRepository {
  ExpensesRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> _col(String enquiryId) =>
      _db.collection('enquiries').doc(enquiryId).collection('expenses');

  Stream<List<Expense>> watchExpenses(String enquiryId) {
    return _col(enquiryId)
        .orderBy('date', descending: true)
        .snapshots()
        .map((snap) => snap.docs.map(Expense.fromDoc).toList());
  }

  Future<String> createExpense({
    required String enquiryId,
    required Expense draft,
    required String uid,
  }) async {
    final ref = _col(enquiryId).doc();
    final data = draft.toWriteMap(uid: uid, isCreate: true);
    data['createdAt'] = FieldValue.serverTimestamp();
    data['updatedAt'] = FieldValue.serverTimestamp();
    await ref.set(data);
    return ref.id;
  }

  Future<void> updateExpense({
    required String enquiryId,
    required String expenseId,
    required Expense draft,
    required String uid,
  }) async {
    final data = draft.toWriteMap(uid: uid, isCreate: false);
    data['updatedAt'] = FieldValue.serverTimestamp();
    await _col(enquiryId).doc(expenseId).update(data);
  }

  Future<void> deleteExpense({
    required String enquiryId,
    required String expenseId,
    String? billPath,
  }) async {
    await _col(enquiryId).doc(expenseId).delete();
    final path = billPath?.trim();
    if (path != null && path.isNotEmpty) {
      try {
        await FirebaseStorage.instance.ref(path).delete();
      } catch (_) {
        // Best-effort: doc is already gone.
      }
    }
  }

  Future<void> setExpensesNotNeeded({required String enquiryId, required bool value}) async {
    await EnquiryFinancials.ref(
      _db,
      enquiryId,
    ).set(EnquiryFinancials.summaryWrite({'expensesNotNeeded': value}), SetOptions(merge: true));
  }

  /// Upload one bill photo; returns Storage path (never a download URL).
  Future<String> uploadBillPhoto({
    required String enquiryId,
    required Uint8List bytes,
    required String fileName,
    required String contentType,
  }) async {
    final safeName = fileName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final name = '${DateTime.now().millisecondsSinceEpoch}_$safeName';
    final ref = FirebaseStorage.instance
        .ref()
        .child('enquiries')
        .child(enquiryId)
        .child('expenses')
        .child(name);
    final task = await ref.putData(bytes, SettableMetadata(contentType: contentType));
    return task.ref.fullPath;
  }
}

import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

final enquiryMergeServiceProvider = Provider<EnquiryMergeService>((ref) {
  return EnquiryMergeService();
});

/// Thrown when the merge callable refuses or fails; [message] is shown to the user
/// (e.g. "This is a confirmed booking. Merge the other enquiry into this one instead.").
class EnquiryMergeException implements Exception {
  const EnquiryMergeException(this.message, {this.code});

  final String message;

  /// Firebase Functions error code, e.g. `failed-precondition`.
  final String? code;

  @override
  String toString() => message;
}

/// Admin-only "Mark as duplicate of…". The merge itself runs server-side in the
/// `mergeDuplicateEnquiry` Cloud Function (functions/src/mergeDuplicates.ts): it checks
/// the guards (confirmed booking, merged / deleted target), closes the source as a
/// duplicate, and moves notes, images, contacts, quotations, history, event functions
/// and money onto the target.
class EnquiryMergeService {
  EnquiryMergeService({HttpsCallable? callable}) : _callable = callable;

  final HttpsCallable? _callable;

  HttpsCallable get _merge =>
      _callable ??
      FirebaseFunctions.instanceFor(region: 'asia-south1').httpsCallable('mergeDuplicateEnquiry');

  /// Note appended to the target when the duplicate had notes.
  ///
  /// Mirrors `mergeNote` in functions/src/mergeDuplicates.ts — keep the two in sync.
  static String mergeNote({
    required String customerName,
    required DateTime? sourceCreatedAt,
    required String notes,
  }) {
    final date = sourceCreatedAt == null
        ? ''
        : ' ${DateFormat('d MMM yyyy').format(sourceCreatedAt)}';
    return 'Merged from duplicate enquiry $customerName$date: $notes';
  }

  /// Closes [sourceId] as a duplicate of [targetId] (Closed Lost, reason `duplicate`,
  /// `mergedInto`) via the `mergeDuplicateEnquiry` callable. Throws
  /// [EnquiryMergeException] with a user-readable message when the server refuses.
  Future<void> markAsDuplicate({required String sourceId, required String targetId}) async {
    if (sourceId == targetId) {
      throw ArgumentError('An enquiry cannot be a duplicate of itself');
    }
    try {
      await _merge.call<dynamic>(<String, dynamic>{'sourceId': sourceId, 'targetId': targetId});
    } on FirebaseFunctionsException catch (e) {
      final message = e.message;
      throw EnquiryMergeException(
        message != null && message.isNotEmpty ? message : 'Request failed (${e.code})',
        code: e.code,
      );
    }
  }
}

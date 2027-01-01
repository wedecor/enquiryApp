import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/status_vocabulary.dart';
import '../../../core/logging/logger.dart';
import '../../../core/providers/audit_provider.dart';
import '../../../core/services/audit_service.dart';
import '../../../core/services/contact_log_service.dart';
import '../../../core/services/enquiry_financials.dart';
import '../../../core/services/firestore_service.dart';
import '../../../services/dropdown_lookup.dart';
import '../domain/booking_amounts.dart';
import '../domain/enquiry_lifecycle.dart';
import '../domain/enquiry_location.dart';
import 'pagination_state.dart';

/// Provider for enquiry repository
final enquiryRepositoryProvider = Provider<EnquiryRepository>((ref) {
  final firestoreService = ref.watch(firestoreServiceProvider);
  final dropdownLookupFuture = ref.watch(dropdownLookupProvider.future);
  return EnquiryRepository(firestoreService, dropdownLookupFuture, ref.watch(auditServiceProvider));
});

/// Repository for enquiry data operations
class EnquiryRepository {
  final FirestoreService _firestoreService;
  final Future<DropdownLookup> _dropdownLookupFuture;
  final AuditService _auditService;

  EnquiryRepository(this._firestoreService, this._dropdownLookupFuture, this._auditService);

  CollectionReference<Map<String, dynamic>> get _enquiries => _firestoreService.enquiriesCollection;

  /// Newest-first list query; staff are scoped to their own enquiries.
  Query<Map<String, dynamic>> _listQuery({
    required bool isAdmin,
    String? assignedTo,
    String? status,
  }) {
    Query<Map<String, dynamic>> query = _enquiries.orderBy('createdAt', descending: true);

    if (!isAdmin && assignedTo != null) {
      query = query.where('assignedTo', isEqualTo: assignedTo);
    }

    if (status != null && status.isNotEmpty && status != 'All' && status != 'reminders') {
      query = query.where('statusValue', whereIn: EnquiryStatus.rawValuesFor(status));
    }
    return query;
  }

  /// Live view of the newest [limit] enquiries, scoped like [getPaginatedEnquiries].
  ///
  /// Includes metadata changes so listeners learn when a cache-only result has been
  /// confirmed by the server.
  Stream<QuerySnapshot<Map<String, dynamic>>> watchEnquiriesPage({
    required bool isAdmin,
    String? assignedTo,
    String? status,
    required int limit,
  }) {
    return _listQuery(
      isAdmin: isAdmin,
      assignedTo: assignedTo,
      status: status,
    ).limit(limit).snapshots(includeMetadataChanges: true);
  }

  /// Get paginated enquiries (cursor-based pagination)
  Future<PaginationState> getPaginatedEnquiries({
    required bool isAdmin,
    String? assignedTo,
    String? status,
    QueryDocumentSnapshot<Map<String, dynamic>>? lastDocument,
    int pageSize = 20,
  }) async {
    try {
      var query = _listQuery(isAdmin: isAdmin, assignedTo: assignedTo, status: status);

      if (lastDocument != null) {
        query = query.startAfterDocument(lastDocument);
      }

      query = query.limit(pageSize + 1);

      final snapshot = await query.get();
      final docs = snapshot.docs;

      final hasMore = docs.length > pageSize;
      final documents = hasMore ? docs.sublist(0, pageSize) : docs;
      final newLastDocument = documents.isNotEmpty ? documents.last : null;

      return PaginationState(
        documents: documents,
        lastDocument: newLastDocument,
        hasMore: hasMore,
        isLoading: false,
      );
    } catch (e) {
      return PaginationState(error: e.toString(), isLoading: false);
    }
  }

  /// Update status fields with server timestamps (rules-compliant for staff).
  ///
  /// The read, stage stamping, update and history entries run in one transaction, so
  /// concurrent status changes can't stamp the wrong stage or log a stale "from" status.
  ///
  /// [extraFields] are written in the same update (e.g. the location and optional
  /// amounts confirmed in the Confirm booking sheet; amount changes get history
  /// entries). Approving requires a known location (see [isLocationKnown]) in the
  /// resulting document; otherwise [ApprovalLocationRequiredException] is thrown
  /// before anything is written (firestore.rules enforce the same rule).
  Future<void> updateStatus({
    required String id,
    required String nextStatus,
    required String userId,
    LostReasonChoice? lostReason,
    Map<String, Object?>? extraFields,
  }) async {
    final lookup = await _dropdownLookupFuture;
    final canonicalNext = EnquiryStatus.canonicalValue(nextStatus) ?? nextStatus;
    final statusLabel = lookup.labelForStatus(canonicalNext);
    final isLost = EnquiryStatus.isLost(canonicalNext);
    final clearLost = EnquiryStageFields.clearsLostFields(canonicalNext);
    final docRef = _enquiries.doc(id);

    await _firestoreService.firestore.runTransaction<void>((transaction) async {
      final oldEnquiryDoc = await transaction.get(docRef);
      if (!oldEnquiryDoc.exists) {
        throw Exception('Enquiry not found: $id');
      }

      final oldEnquiryData = oldEnquiryDoc.data()!;
      final oldStatusValue =
          EnquiryStatus.canonicalValue(oldEnquiryData['statusValue'] as String?) ??
          (oldEnquiryData['statusValue'] as String? ?? 'new');

      if (oldStatusValue == canonicalNext) return;

      final extras = extraFields ?? const <String, Object?>{};
      // Amounts (admin only) go to the admin-only financial summary, never the parent.
      final parts = EnquiryFinancials.split(Map<String, dynamic>.from(extras));
      final summaryRef = parts.money.isEmpty
          ? null
          : EnquiryFinancials.ref(_firestoreService.firestore, id);
      Map<String, dynamic>? oldSummary;
      if (summaryRef != null) {
        final summarySnap = await transaction.get(summaryRef);
        oldSummary = summarySnap.exists ? summarySnap.data() : null;
      }
      final oldMoneyData = EnquiryFinancials.merge(oldEnquiryData, oldSummary);
      if (EnquiryStatus.isApproved(canonicalNext) && !EnquiryStatus.isApproved(oldStatusValue)) {
        final merged = <String, dynamic>{...oldEnquiryData};
        extras.forEach((key, value) {
          if (value is FieldValue) {
            merged.remove(key); // only deletes are staged here
          } else {
            merged[key] = value;
          }
        });
        if (!isLocationKnownInData(merged)) throw const ApprovalLocationRequiredException();
      }

      final spokeNow =
          oldStatusValue == EnquiryStatus.newEnquiry.value &&
          canonicalNext == EnquiryStatus.inTalks.value;
      if (spokeNow) {
        transaction.set(docRef.collection('contacts').doc(), {
          'type': ContactType.manual.value,
          'at': FieldValue.serverTimestamp(),
          'by': userId,
        });
      }

      transaction.update(docRef, {
        ...parts.parent,
        'statusValue': canonicalNext,
        'statusLabel': statusLabel,
        'statusUpdatedAt': FieldValue.serverTimestamp(),
        'statusUpdatedBy': userId,
        'updatedAt': FieldValue.serverTimestamp(),
        'updatedBy': userId,
        'eventStatus': FieldValue.delete(),
        'status': FieldValue.delete(),
        'status_slug': FieldValue.delete(),
        for (final field in EnquiryStageFields.fieldsToStamp(oldEnquiryData, canonicalNext))
          field: FieldValue.serverTimestamp(),
        // Moving a New enquiry to In Talks means someone spoke to the customer.
        if (spokeNow)
          ...ContactLogService.contactUpdateFields(oldEnquiryData, type: ContactType.manual),
        if (isLost && lostReason != null) ...lostReason.toFields(),
        if (clearLost)
          for (final field in EnquiryStageFields.lostOnlyFields) field: FieldValue.delete(),
      });

      transaction.set(
        _auditService.newHistoryRef(id),
        _auditService.buildHistoryEntry(
          fieldChanged: 'statusValue',
          oldValue: oldStatusValue,
          newValue: canonicalNext,
        ),
      );

      // Reopened with a new event date.
      final newDate = extras['eventDate'];
      if (newDate is Timestamp && newDate != oldEnquiryData['eventDate']) {
        transaction.set(
          _auditService.newHistoryRef(id),
          _auditService.buildHistoryEntry(
            fieldChanged: 'eventDate',
            oldValue: oldEnquiryData['eventDate'],
            newValue: newDate,
          ),
        );
      }

      final newLocation = extras['eventLocation'];
      final oldLocation = oldEnquiryData['eventLocation'];
      if (newLocation is String && newLocation != oldLocation) {
        transaction.set(
          _auditService.newHistoryRef(id),
          _auditService.buildHistoryEntry(
            fieldChanged: 'eventLocation',
            oldValue: oldLocation,
            newValue: newLocation,
          ),
        );
      }

      // Amounts entered in the Confirm booking sheet (admin only): same history
      // entries as the edit form records for financial changes.
      if (summaryRef != null) {
        transaction.set(
          summaryRef,
          EnquiryFinancials.summaryWrite(parts.money),
          SetOptions(merge: true),
        );
      }
      bookingAmountAuditChanges(oldMoneyData, extras).forEach((field, change) {
        transaction.set(
          _auditService.historyRefForField(id, field),
          _auditService.buildHistoryEntry(
            fieldChanged: field,
            oldValue: change['old_value'],
            newValue: change['new_value'],
          ),
        );
      });

      final oldLostReason = oldEnquiryData['lostReason'];
      if (isLost && lostReason != null) {
        transaction.set(
          _auditService.newHistoryRef(id),
          _auditService.buildHistoryEntry(
            fieldChanged: 'lostReason',
            oldValue: oldLostReason,
            newValue: lostReason.reason.value,
          ),
        );
      } else if (clearLost && oldLostReason != null) {
        transaction.set(
          _auditService.newHistoryRef(id),
          _auditService.buildHistoryEntry(
            fieldChanged: 'lostReason',
            oldValue: oldLostReason,
            newValue: null,
          ),
        );
      }
    });
  }

  /// Moves every enquiry in [ids] to [nextStatus] through [updateStatus] (same
  /// stage fields, history and rules as a single change), [chunkSize] at a
  /// time. Returns the ids that failed; the rest are done.
  Future<List<String>> updateStatusForMany({
    required List<String> ids,
    required String nextStatus,
    required String userId,
    LostReasonChoice? lostReason,
    int chunkSize = bulkStatusChunkSize,
  }) {
    return runInChunks(
      ids,
      chunkSize: chunkSize,
      (id) => updateStatus(id: id, nextStatus: nextStatus, userId: userId, lostReason: lostReason),
    );
  }

  /// Create enquiry via [FirestoreService] (single write path + search indexes).
  Future<String> createEnquiry(Map<String, dynamic> data) {
    return _firestoreService.createEnquiryFromData(data);
  }
}

/// Status changes run in parallel per chunk in [EnquiryRepository.updateStatusForMany].
const int bulkStatusChunkSize = 10;

/// Runs [action] for every id, [chunkSize] in parallel at a time, and returns
/// the ids whose action threw.
Future<List<String>> runInChunks(
  List<String> ids,
  Future<void> Function(String id) action, {
  int chunkSize = bulkStatusChunkSize,
}) async {
  final failed = <String>[];
  for (var start = 0; start < ids.length; start += chunkSize) {
    final chunk = ids.sublist(start, (start + chunkSize).clamp(0, ids.length));
    await Future.wait(
      chunk.map((id) async {
        try {
          await action(id);
        } catch (e) {
          Log.w('bulk_status_change_failed', data: {'enquiryId': id, 'error': e.toString()});
          failed.add(id);
        }
      }),
    );
  }
  return failed;
}

/// Thrown by [EnquiryRepository.updateStatus] when approving an enquiry whose
/// location is only the city (or empty).
class ApprovalLocationRequiredException implements Exception {
  const ApprovalLocationRequiredException();

  @override
  String toString() => 'Add the area (e.g. JP Nagar) or the venue before approving.';
}

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../constants/firestore_schema.dart';
import '../constants/status_vocabulary.dart';
import '../logging/logger.dart';
import 'firestore_service.dart';

/// Kind of customer contact made from the app.
enum ContactType {
  call('call'),
  whatsapp('whatsapp'),
  reminder('reminder'),
  reviewRequest('review_request'),

  /// Yearly re-engagement wish ("same time next year").
  reengagement('reengagement'),

  /// Staff marked contact without dialing (spoke on another phone, met in person,
  /// website lead with no phone).
  manual('manual'),

  /// Called but nobody answered. Kept in the log; does NOT count as contact.
  noAnswer('no_answer');

  const ContactType(this.value);

  /// Value stored in `enquiries/{id}/contacts/{cid}.type`.
  final String value;
}

/// Note on the callback set after an unanswered call. Speaking to the customer
/// clears a callback that carries it.
const String kNoAnswerCallbackNote = 'No answer last time';

/// Provider for [ContactLogService].
final contactLogServiceProvider = Provider<ContactLogService>((ref) {
  final firestore = ref.watch(firestoreServiceProvider).firestore;
  return ContactLogService(firestore, () => FirebaseAuth.instance.currentUser?.uid);
});

/// Latest thank-you / review request send time for an enquiry, or null if never sent.
/// Prefers denorm [EnquiryFields.lastReviewRequestedAt], falls back to contacts scan.
final lastReviewRequestAtProvider = StreamProvider.autoDispose.family<DateTime?, String>((
  ref,
  enquiryId,
) {
  if (enquiryId.trim().isEmpty) return Stream.value(null);
  final firestore = ref.watch(firestoreServiceProvider).firestore;
  return firestore.collection('enquiries').doc(enquiryId).snapshots().map((snap) {
    final raw = snap.data()?[EnquiryFields.lastReviewRequestedAt];
    if (raw is Timestamp) return raw.toDate();
    return null;
  });
});

/// Persists every answered call, WhatsApp and manual contact so analytics can
/// measure speed-to-lead and follow-up discipline. Unanswered calls are logged
/// without touching the contact stamps.
///
/// Writes in one transaction:
/// * `enquiries/{id}/contacts/{auto}` → `{type, at, by}`
/// * on the enquiry: `lastContactAt`, `contactCount` (+1), `firstContactAt`
///   (first time), and for review asks `reviewAskedAt` / `lastReviewRequestedAt`.
/// * Auto-assigns an unassigned open enquiry on call / WhatsApp (admins only by
///   rules — staff cannot read unassigned).
class ContactLogService {
  ContactLogService(this._firestore, this._currentUid);

  final FirebaseFirestore _firestore;
  final String? Function() _currentUid;

  /// Returns false when there is no signed-in uid or the write failed.
  Future<bool> record({required String enquiryId, required ContactType type}) async {
    if (enquiryId.trim().isEmpty) return false;
    final uid = _currentUid();
    if (uid == null || uid.isEmpty) {
      Log.w('ContactLogService: skip record — no signed-in user');
      return false;
    }
    final enquiryRef = _firestore.collection('enquiries').doc(enquiryId);
    final userRef = _firestore.collection('users').doc(uid);

    try {
      await _firestore.runTransaction<void>((tx) async {
        final snap = await tx.get(enquiryRef);
        if (!snap.exists) return;
        final data = snap.data() ?? const <String, dynamic>{};
        final shouldAssign = shouldAutoAssign(data, type: type);
        // All reads before writes (Firestore transaction rule).
        final userSnap = shouldAssign ? await tx.get(userRef) : null;

        final contactRef = enquiryRef.collection('contacts').doc();
        tx.set(contactRef, {'type': type.value, 'at': FieldValue.serverTimestamp(), 'by': uid});
        final promote = statusPromotionFields(data, type: type, uid: uid);
        final assign = shouldAssign
            ? autoAssignFields(uid: uid, assigneeName: _nameFromUserDoc(userSnap?.data()))
            : const <String, Object>{};
        tx.update(enquiryRef, {
          ...contactUpdateFields(data, type: type),
          ...clearNoAnswerCallbackFields(data, type: type, uid: uid),
          ...promote,
          ...assign,
        });
        if (promote.isNotEmpty) {
          tx.set(enquiryRef.collection('history').doc(), {
            'field_changed': 'statusValue',
            'old_value': promotionOldStatus(data),
            'new_value': EnquiryStatus.inTalks.value,
            'user_id': uid,
            'timestamp': FieldValue.serverTimestamp(),
          });
        }
        if (assign.isNotEmpty) {
          tx.set(enquiryRef.collection('history').doc(), {
            'field_changed': 'assignedTo',
            'old_value': null,
            'new_value': uid,
            'user_id': uid,
            'timestamp': FieldValue.serverTimestamp(),
          });
        }
      });
      return true;
    } catch (e, st) {
      Log.e('ContactLogService: failed to record contact', error: e, stackTrace: st);
      return false;
    }
  }

  /// One-shot latest review-request time (denorm first, then contacts).
  Future<DateTime?> latestAt({required String enquiryId, required ContactType type}) async {
    if (enquiryId.trim().isEmpty) return null;
    try {
      final enquiry = await _firestore.collection('enquiries').doc(enquiryId).get();
      if (type == ContactType.reviewRequest) {
        final denorm = enquiry.data()?[EnquiryFields.lastReviewRequestedAt];
        if (denorm is Timestamp) return denorm.toDate();
      }
      final snap = await _firestore
          .collection('enquiries')
          .doc(enquiryId)
          .collection('contacts')
          .where('type', isEqualTo: type.value)
          .get();
      DateTime? latest;
      for (final doc in snap.docs) {
        final raw = doc.data()['at'];
        final at = raw is Timestamp ? raw.toDate() : null;
        if (at == null) continue;
        if (latest == null || at.isAfter(latest)) latest = at;
      }
      return latest;
    } catch (e, st) {
      Log.e('ContactLogService: failed to read latest contact', error: e, stackTrace: st);
      return null;
    }
  }

  /// Shared New → In Talks field set (call / WhatsApp / quote sent).
  static Map<String, Object> newToInTalksFields(Map<String, dynamic> enquiryData, String uid) {
    return {
      'statusValue': EnquiryStatus.inTalks.value,
      'statusLabel': EnquiryStatus.inTalks.label,
      'statusUpdatedAt': FieldValue.serverTimestamp(),
      'statusUpdatedBy': uid,
      'updatedAt': FieldValue.serverTimestamp(),
      if (enquiryData['inTalksAt'] == null) 'inTalksAt': FieldValue.serverTimestamp(),
      'eventStatus': FieldValue.delete(),
      'status': FieldValue.delete(),
      'status_slug': FieldValue.delete(),
    };
  }

  /// History `old_value` for a New → In Talks promotion: the stored raw value
  /// (a legacy `enquired` stays `enquired`), never a hard-coded `new`.
  static String promotionOldStatus(Map<String, dynamic> enquiryData) {
    final raw = enquiryData['statusValue'];
    return raw is String && raw.isNotEmpty ? raw : EnquiryStatus.newEnquiry.value;
  }

  /// Call / WhatsApp / Follow Up reminder WhatsApp on a **New** enquiry → In Talks.
  /// Wishes and review requests never promote.
  static Map<String, Object> statusPromotionFields(
    Map<String, dynamic> enquiryData, {
    required ContactType? type,
    required String uid,
  }) {
    if (type == ContactType.noAnswer || !isAssigningContactType(type)) return const {};
    final status = EnquiryStatus.fromValue(enquiryData['statusValue'] as String?);
    if (status != EnquiryStatus.newEnquiry) return const {};
    return newToInTalksFields(enquiryData, uid);
  }

  /// True when [assignedTo] is null or blank.
  static bool isUnassigned(Map<String, dynamic> enquiryData) {
    final raw = enquiryData['assignedTo'];
    if (raw == null) return true;
    if (raw is String) return raw.trim().isEmpty;
    return false;
  }

  /// Open pipeline statuses that may take an auto-assignee.
  static bool isOpenForAutoAssign(Map<String, dynamic> enquiryData) {
    final status = EnquiryStatus.fromValue(enquiryData['statusValue'] as String?);
    return status == EnquiryStatus.newEnquiry ||
        status == EnquiryStatus.inTalks ||
        status == EnquiryStatus.approved;
  }

  /// Call (answered or not) / WhatsApp / Follow Up reminder / manual mark — not
  /// wishes or review requests.
  static bool isAssigningContactType(ContactType? type) {
    return type == ContactType.call ||
        type == ContactType.whatsapp ||
        type == ContactType.reminder ||
        type == ContactType.manual ||
        type == ContactType.noAnswer;
  }

  /// Speaking to the customer closes the callback that an unanswered call had set.
  static Map<String, Object?> clearNoAnswerCallbackFields(
    Map<String, dynamic> enquiryData, {
    required ContactType? type,
    required String uid,
  }) {
    if (type != ContactType.call && type != ContactType.manual) return const {};
    if (enquiryData['followUpDueAt'] == null) return const {};
    if (enquiryData['followUpNote'] != kNoAnswerCallbackNote) return const {};
    return {
      'followUpDueAt': null,
      'followUpNote': null,
      'followUpSeq': FieldValue.increment(1),
      'followUpNotifiedStage': null,
      'followUpLastCompletedAt': FieldValue.serverTimestamp(),
      'followUpLastCompletedBy': uid,
    };
  }

  /// Unassigned + open + assigning contact type → claim for the actor. Never overwrites.
  static bool shouldAutoAssign(Map<String, dynamic> enquiryData, {ContactType? type}) {
    return isUnassigned(enquiryData) &&
        isOpenForAutoAssign(enquiryData) &&
        isAssigningContactType(type);
  }

  /// Enquiry fields for claiming an unassigned lead. Sets [updatedBy] so the
  /// notify trigger can skip a self-assignment push.
  static Map<String, Object> autoAssignFields({required String uid, required String assigneeName}) {
    return {
      'assignedTo': uid,
      EnquiryFields.assigneeName: assigneeName,
      'updatedBy': uid,
      'updatedAt': FieldValue.serverTimestamp(),
    };
  }

  static String _nameFromUserDoc(Map<String, dynamic>? data) {
    final name = (data?['name'] as String?)?.trim();
    if (name != null && name.isNotEmpty) return name;
    final email = (data?['email'] as String?)?.trim();
    if (email != null && email.isNotEmpty) return email;
    return 'User';
  }

  /// Fields to write on the enquiry for one new contact.
  static Map<String, Object> contactUpdateFields(
    Map<String, dynamic> enquiryData, {
    ContactType? type,
  }) {
    // Analytics reads only rows whose `updatedAt` moved.
    if (type == ContactType.noAnswer) return {'updatedAt': FieldValue.serverTimestamp()};
    final alreadyContacted = enquiryData['firstContactAt'] != null;
    final isReview = type == ContactType.reviewRequest;
    final firstAsk = isReview && enquiryData['reviewAskedAt'] == null;
    return {
      'updatedAt': FieldValue.serverTimestamp(),
      'lastContactAt': FieldValue.serverTimestamp(),
      'contactCount': FieldValue.increment(1),
      if (!alreadyContacted) ...{
        'firstContactAt': FieldValue.serverTimestamp(),
        'firstContactEstimated': false,
      },
      if (firstAsk) EnquiryFields.reviewAskedAt: FieldValue.serverTimestamp(),
      if (isReview) EnquiryFields.lastReviewRequestedAt: FieldValue.serverTimestamp(),
    };
  }
}

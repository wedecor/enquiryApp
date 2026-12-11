import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers/role_provider.dart';
import '../domain/enquiry_images.dart';

/// Resolves a Storage path to a download URL with the signed-in user's access
/// (storage.rules: admins, or the enquiry's assignee).
typedef StorageUrlResolver = Future<String> Function(String path);

final storageUrlResolverProvider = Provider<StorageUrlResolver>(
  (ref) =>
      (path) => FirebaseStorage.instance.ref(path).getDownloadURL(),
);

/// Display URL for an image ref: legacy URLs as they are; Storage paths resolved
/// on demand and cached for the session (per signed-in user). A failed lookup is
/// not cached, so the next build retries it.
final enquiryImageUrlProvider = FutureProvider.autoDispose.family<String, String>((
  ref,
  imageRef,
) async {
  if (isImageUrl(imageRef)) return imageRef;
  ref.watch(currentUserUidProvider);
  final url = await ref.watch(storageUrlResolverProvider)(imageRef);
  ref.keepAlive();
  return url;
});

/// Enquiry reference images. New uploads store the Storage path
/// (`enquiries/{id}/images/{file}`) in `imagePaths`; older docs hold permanent
/// download URLs in `images`. An image "ref" is either a path or a legacy URL.
///
/// Mirrors functions/src/enquiryImages.ts — keep the two in sync.
library;

const String kImagePathsField = 'imagePaths';
const String kLegacyImagesField = 'images';

/// Limits enforced by firestore.rules (`isValidImagePaths`).
const int kMaxImagePaths = 30;
const int kMaxImagePathLength = 300;

bool isImageUrl(String ref) => ref.startsWith('https://') || ref.startsWith('http://');

String enquiryImagePath(String enquiryId, String fileName) =>
    'enquiries/$enquiryId/images/$fileName';

/// Object path of a Firebase Storage download URL
/// (`…/v0/b/{bucket}/o/{url-encoded path}?alt=media&token=…`), or null.
String? storagePathFromDownloadUrl(String url) {
  final match = RegExp(r'/v0/b/[^/]+/o/([^?#]+)').firstMatch(url);
  if (match == null) return null;
  try {
    final path = Uri.decodeComponent(match.group(1)!);
    return path.isEmpty ? null : path;
  } on ArgumentError {
    return null;
  }
}

/// Identity of an image: its Storage path when known, else the URL itself.
String imageRefKey(String ref) => isImageUrl(ref) ? (storagePathFromDownloadUrl(ref) ?? ref) : ref;

List<String> _strings(Object? raw) => [
  if (raw is List)
    for (final e in raw)
      if (e is String && e.trim().isNotEmpty) e.trim(),
];

/// The enquiry's images for display / editing: every `imagePaths` entry, then
/// legacy `images` URLs whose file isn't already listed (an old doc without
/// `imagePaths` shows its URLs; a migrated doc shows each image once).
List<String> enquiryImageRefs(Map<String, dynamic> data) {
  final refs = <String>[];
  final keys = <String>{};
  for (final path in _strings(data[kImagePathsField])) {
    if (keys.add(path)) refs.add(path);
  }
  for (final url in _strings(data[kLegacyImagesField])) {
    if (keys.add(imageRefKey(url))) refs.add(url);
  }
  return refs;
}

/// New `imagePaths` / `images` lists after removing [removedRefs] and adding
/// [addedPaths], applied to the server's current lists (images someone else added
/// meanwhile are kept). A removed image disappears from both lists. Only lists
/// that change are returned. Nothing new is ever added to `images`.
Map<String, List<String>> enquiryImageListsAfterEdit(
  Map<String, dynamic> serverData, {
  required Iterable<String> removedRefs,
  List<String> addedPaths = const [],
}) {
  final removedKeys = {for (final r in removedRefs) imageRefKey(r)};
  final serverPaths = _strings(serverData[kImagePathsField]);
  final serverUrls = _strings(serverData[kLegacyImagesField]);
  final paths = [
    ...serverPaths.where((p) => !removedKeys.contains(p)),
    ...addedPaths.where((p) => !serverPaths.contains(p) && !removedKeys.contains(p)),
  ];
  final urls = serverUrls.where((u) => !removedKeys.contains(imageRefKey(u))).toList();
  return {
    if (!_sameList(paths, serverPaths)) kImagePathsField: paths,
    if (!_sameList(urls, serverUrls)) kLegacyImagesField: urls,
  };
}

bool _sameList(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

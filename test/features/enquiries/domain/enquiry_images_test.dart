import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/features/enquiries/domain/enquiry_change_set.dart';
import 'package:we_decor_enquiries/features/enquiries/domain/enquiry_images.dart';

String _url(String path) =>
    'https://firebasestorage.googleapis.com/v0/b/wedecorenquries.appspot.com/o/'
    '${Uri.encodeComponent(path)}?alt=media&token=abc';

void main() {
  group('storagePathFromDownloadUrl', () {
    test('decodes the object path of a download URL', () {
      expect(
        storagePathFromDownloadUrl(_url('enquiries/e1/images/1_a b.jpg')),
        'enquiries/e1/images/1_a b.jpg',
      );
      expect(
        storagePathFromDownloadUrl(
          'http://127.0.0.1:9199/v0/b/demo/o/enquiries%2Fe1%2Fimages%2Fx.png?alt=media',
        ),
        'enquiries/e1/images/x.png',
      );
    });

    test('returns null for other URLs', () {
      expect(storagePathFromDownloadUrl('https://example.com/a.jpg'), isNull);
      expect(storagePathFromDownloadUrl('a.jpg'), isNull);
    });

    test('paths vs URLs', () {
      expect(isImageUrl('enquiries/e1/images/a.jpg'), isFalse);
      expect(isImageUrl(_url('enquiries/e1/images/a.jpg')), isTrue);
      expect(enquiryImagePath('e1', 'a.jpg'), 'enquiries/e1/images/a.jpg');
      expect(imageRefKey(_url('enquiries/e1/images/a.jpg')), 'enquiries/e1/images/a.jpg');
      expect(imageRefKey('https://example.com/a.jpg'), 'https://example.com/a.jpg');
    });
  });

  group('enquiryImageRefs', () {
    test('old doc without imagePaths shows its URLs', () {
      final urls = [_url('enquiries/e1/images/1.jpg'), _url('enquiries/e1/images/2.jpg')];
      expect(enquiryImageRefs({'images': urls}), urls);
    });

    test('imagePaths first, then URLs whose file is not listed (no duplicates)', () {
      final refs = enquiryImageRefs({
        'imagePaths': ['enquiries/e1/images/2.jpg', 'enquiries/e1/images/3.jpg'],
        'images': [_url('enquiries/e1/images/1.jpg'), _url('enquiries/e1/images/2.jpg'), ''],
      });
      expect(refs, [
        'enquiries/e1/images/2.jpg',
        'enquiries/e1/images/3.jpg',
        _url('enquiries/e1/images/1.jpg'),
      ]);
    });

    test('missing / malformed fields → empty', () {
      expect(enquiryImageRefs({}), isEmpty);
      expect(enquiryImageRefs({'images': 'x', 'imagePaths': null}), isEmpty);
    });
  });

  group('enquiryImageListsAfterEdit', () {
    final server = {
      'imagePaths': ['enquiries/e1/images/2.jpg'],
      'images': [_url('enquiries/e1/images/1.jpg'), _url('enquiries/e1/images/2.jpg')],
    };

    test('removing a path also drops the legacy URL of the same file', () {
      expect(enquiryImageListsAfterEdit(server, removedRefs: ['enquiries/e1/images/2.jpg']), {
        'imagePaths': <String>[],
        'images': [_url('enquiries/e1/images/1.jpg')],
      });
    });

    test('removing a legacy URL rewrites only images; additions go to imagePaths', () {
      expect(
        enquiryImageListsAfterEdit(
          server,
          removedRefs: [_url('enquiries/e1/images/1.jpg')],
          addedPaths: ['enquiries/e1/images/9.jpg'],
        ),
        {
          'imagePaths': ['enquiries/e1/images/2.jpg', 'enquiries/e1/images/9.jpg'],
          'images': [_url('enquiries/e1/images/2.jpg')],
        },
      );
    });

    test('nothing to change → no fields', () {
      expect(
        enquiryImageListsAfterEdit(server, removedRefs: ['enquiries/e1/images/gone.jpg']),
        isEmpty,
      );
    });
  });

  test('edit diff compares image refs from imagePaths and images', () {
    final values = enquiryEditValuesFromData({
      'customerName': 'A',
      'imagePaths': ['enquiries/e1/images/2.jpg'],
      'images': [_url('enquiries/e1/images/1.jpg')],
    });
    expect(values[EnquiryEditField.images], [
      'enquiries/e1/images/2.jpg',
      _url('enquiries/e1/images/1.jpg'),
    ]);
  });
}

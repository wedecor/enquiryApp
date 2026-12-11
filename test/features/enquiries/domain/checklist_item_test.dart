import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/features/enquiries/domain/checklist_item.dart';

void main() {
  group('ChecklistItem', () {
    test('fromMap clamps qty and reads name/order', () {
      final item = ChecklistItem.fromMap('x', {
        'name': ' Balloon arch ',
        'qty': 1500,
        'order': 2,
        'fromTemplate': true,
      });
      expect(item.name, 'Balloon arch');
      expect(item.qty, ChecklistItem.maxQty);
      expect(item.order, 2);
      expect(item.fromTemplate, isTrue);
    });

    test('fromMap ignores legacy status/note', () {
      final item = ChecklistItem.fromMap('x', {
        'name': 'Tape',
        'qty': 1,
        'order': 0,
        'status': 'returned',
        'note': 'old',
      });
      expect(item.name, 'Tape');
      expect(item.qty, 1);
    });
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/features/enquiries/domain/checklist_item.dart';

void main() {
  group('ChecklistItemStatus', () {
    test('tap cycles forward along the packing path', () {
      expect(ChecklistItemStatus.todo.nextForward, ChecklistItemStatus.packed);
      expect(ChecklistItemStatus.packed.nextForward, ChecklistItemStatus.loaded);
      expect(ChecklistItemStatus.loaded.nextForward, ChecklistItemStatus.setup);
      expect(ChecklistItemStatus.setup.nextForward, ChecklistItemStatus.returned);
      expect(ChecklistItemStatus.returned.nextForward, ChecklistItemStatus.returned);
      expect(ChecklistItemStatus.skipped.nextForward, ChecklistItemStatus.todo);
    });
  });

  group('ChecklistProgress', () {
    test('prefill progress and return-check badge counts', () {
      final items = [
        const ChecklistItem(id: '1', name: 'A', qty: 1, status: ChecklistItemStatus.todo, order: 0),
        const ChecklistItem(
          id: '2',
          name: 'B',
          qty: 1,
          status: ChecklistItemStatus.packed,
          order: 1,
        ),
        const ChecklistItem(
          id: '3',
          name: 'C',
          qty: 1,
          status: ChecklistItemStatus.setup,
          order: 2,
        ),
        const ChecklistItem(
          id: '4',
          name: 'D',
          qty: 1,
          status: ChecklistItemStatus.returned,
          order: 3,
        ),
        const ChecklistItem(
          id: '5',
          name: 'E',
          qty: 1,
          status: ChecklistItemStatus.skipped,
          order: 4,
        ),
        const ChecklistItem(
          id: '6',
          name: 'F',
          qty: 1,
          status: ChecklistItemStatus.loaded,
          order: 5,
        ),
      ];
      final before = ChecklistProgress.fromItems(items, eventDayPassed: false);
      expect(before.total, 6);
      expect(before.packed, 4); // packed, setup, returned, loaded
      expect(before.done, 2);
      expect(before.unreturned, 0);

      final after = ChecklistProgress.fromItems(items, eventDayPassed: true);
      expect(after.unreturned, 2); // setup + loaded
    });
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/features/enquiries/data/checklist_repository.dart';
import 'package:we_decor_enquiries/features/enquiries/domain/checklist_item.dart';
import 'package:we_decor_enquiries/features/enquiries/domain/checklist_template.dart';

void main() {
  test('templateItemsMissingFrom skips case-insensitive duplicates', () {
    const existing = [
      ChecklistItem(
        id: '1',
        name: 'Balloon Arch',
        qty: 1,
        status: ChecklistItemStatus.todo,
        order: 0,
      ),
      ChecklistItem(id: '2', name: 'Tape', qty: 1, status: ChecklistItemStatus.todo, order: 1),
    ];
    const template = [
      ChecklistTemplateItem(name: 'balloon arch', qty: 1),
      ChecklistTemplateItem(name: 'LED letters', qty: 1),
      ChecklistTemplateItem(name: 'TAPE', qty: 2),
      ChecklistTemplateItem(name: 'LED letters', qty: 1), // dup in template
      ChecklistTemplateItem(name: '  ', qty: 1),
    ];
    final missing = templateItemsMissingFrom(existing, template);
    expect(missing.map((e) => e.name).toList(), ['LED letters']);
  });
}

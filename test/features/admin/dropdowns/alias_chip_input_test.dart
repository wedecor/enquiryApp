import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/features/admin/dropdowns/domain/dropdown_item.dart';
import 'package:we_decor_enquiries/features/admin/dropdowns/presentation/widgets/alias_chip_input.dart';

void main() {
  test('normalize trims, lowercases, drops duplicates, and caps at 20', () {
    expect(EventTypeAliases.normalize([' Walima ', 'walima', 'WALEEMA', 12]), [
      'walima',
      'waleema',
    ]);
    expect(EventTypeAliases.normalize(List.generate(22, (i) => 'alias-$i')).length, 20);
    expect(EventTypeAliases.validate(['walima', 'walima']), 'Duplicate alias');
    expect(EventTypeAliases.validate(['Walima']), 'Aliases must be lowercase');
  });

  testWidgets('comma or enter adds a chip and delete removes it', (tester) async {
    var aliases = <String>[];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              return AliasChipInput(
                aliases: aliases,
                onChanged: (next) => setState(() => aliases = next),
              );
            },
          ),
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), 'Walima');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(find.widgetWithText(InputChip, 'walima'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'waleema,');
    await tester.pump();
    expect(find.widgetWithText(InputChip, 'waleema'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'walima');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(find.widgetWithText(InputChip, 'walima'), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.widgetWithText(InputChip, 'walima'),
        matching: find.byTooltip('Delete'),
      ),
    );
    await tester.pump();
    expect(find.widgetWithText(InputChip, 'walima'), findsNothing);
    expect(find.widgetWithText(InputChip, 'waleema'), findsOneWidget);
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/features/admin/analytics/domain/analytics_models.dart';
import 'package:we_decor_enquiries/features/admin/analytics/presentation/widgets/date_wise_count_table.dart';

void main() {
  test('labels per bucket', () {
    final d = DateTime(2026, 11, 30);
    expect(DateWiseCountTable.labelFor(d, TimeBucket.day), 'Mon, 30 Nov 2026');
    expect(DateWiseCountTable.labelFor(d, TimeBucket.week), 'Week of 30 Nov 2026');
    expect(DateWiseCountTable.labelFor(d, TimeBucket.month), 'Nov 2026');
  });

  testWidgets('newest first, total, show all', (tester) async {
    final data = [for (var i = 0; i < 20; i++) SeriesPoint(x: DateTime(2026, 11, 1 + i), count: i)];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: DateWiseCountTable(data: data, bucket: TimeBucket.day),
          ),
        ),
      ),
    );
    expect(find.text('190 enquiries in this range'), findsOneWidget);
    expect(find.text('Fri, 20 Nov 2026'), findsOneWidget);
    expect(find.text('Sun, 1 Nov 2026'), findsNothing);
    await tester.ensureVisible(find.text('Show all 20'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show all 20'));
    await tester.pumpAndSettle();
    expect(find.text('Sun, 1 Nov 2026'), findsOneWidget);
  });
}

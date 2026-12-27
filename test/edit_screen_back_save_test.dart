import 'package:daily_inc/src/data/data_manager.dart';
import 'package:daily_inc/src/models/daily_thing.dart';
import 'package:daily_inc/src/models/item_type.dart';
import 'package:daily_inc/src/views/add_edit_daily_item_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeDataManager extends DataManager {
  _FakeDataManager(this.item);
  final DailyThing item;
  int updates = 0;
  int adds = 0;

  @override
  Future<void> addDailyThing(DailyThing added) async => adds++;

  @override
  Future<bool> saveTemplateToBackupLocation() async => true;

  @override
  Future<List<DailyThing>> loadData() async => [item];

  @override
  Future<List<String>> getUniqueCategoriesForType(ItemType type) async => [];

  @override
  Future<void> updateDailyThing(DailyThing updated) async => updates++;
}

void main() {
  final item = DailyThing(
    name: 'Sit',
    itemType: ItemType.minutes,
    startDate: DateTime(2026, 1, 1),
    startValue: 10,
    duration: 30,
    endValue: 20,
  );

  Future<_FakeDataManager> openScreen(WidgetTester tester,
      {DailyThing? editing}) async {
    final data = _FakeDataManager(item);
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => AddEditDailyItemView(
              dataManager: data,
              dailyThing: editing,
              onSubmitCallback: () {},
            ),
          )),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return data;
  }

  Future<_FakeDataManager> openEditScreen(WidgetTester tester) =>
      openScreen(tester, editing: item);

  testWidgets('back with no changes saves nothing', (tester) async {
    final data = await openEditScreen(tester);

    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(data.updates, 0);
    expect(find.byType(AddEditDailyItemView), findsNothing);
  });

  testWidgets('back after a change saves', (tester) async {
    final data = await openEditScreen(tester);

    await tester.enterText(find.widgetWithText(TextFormField, 'Name'), 'Walk');
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(data.updates, 1);
    expect(find.byType(AddEditDailyItemView), findsNothing);
  });

  testWidgets('Cancel after a change saves nothing', (tester) async {
    final data = await openEditScreen(tester);

    await tester.enterText(find.widgetWithText(TextFormField, 'Name'), 'Walk');
    await tester.ensureVisible(find.text('Cancel'));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(data.updates, 0);
    expect(find.byType(AddEditDailyItemView), findsNothing);
  });

  testWidgets('new item: back discards, the Add button stays', (tester) async {
    final data = await openScreen(tester);
    expect(find.text('Add'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextFormField, 'Name'), 'Walk');
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(data.adds, 0);
    expect(find.byType(AddEditDailyItemView), findsNothing);
  });

  testWidgets('back with an invalid field stays open', (tester) async {
    final data = await openEditScreen(tester);

    await tester.enterText(find.widgetWithText(TextFormField, 'Name'), '');
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(data.updates, 0);
    expect(find.byType(AddEditDailyItemView), findsOneWidget);
  });
}

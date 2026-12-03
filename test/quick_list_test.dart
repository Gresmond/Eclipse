import 'package:eclipse/app_state.dart';
import 'package:eclipse/data/store.dart';
import 'package:eclipse/data/sync.dart';
import 'package:eclipse/models.dart';
import 'package:eclipse/smart_add.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final day = DateTime(2026, 11, 25);

  List<TodoSubtask> toggleAt(List<TodoSubtask> items, int index) => [
    for (final (i, s) in items.indexed) i == index ? s.copyWith(done: !s.done) : s,
  ];

  group('Quick List (numbered boxes)', () {
    test('smart add parses trailing and mid-sentence box counts within 2..50', () {
      final trailing = parseQuickTask('Drink water x5', day);
      expect(trailing.name, 'Drink water');
      expect(trailing.count, 5);

      final unicode = parseQuickTask('Pull-ups × 12 tomorrow', day);
      expect(unicode.name, 'Pull-ups');
      expect(unicode.count, 12);
      expect(unicode.day, DateTime(2026, 11, 26));

      final repeat = parseQuickTask('Stretch x3 every day', day);
      expect(repeat.name, 'Stretch');
      expect(repeat.count, 3);
      expect(repeat.repeat, const RepeatRule.every(1));

      // Out-of-range counts stay literal in the task name.
      expect(parseQuickTask('Buy x1 apple', day).count, isNull);
      expect(parseQuickTask('Score x51 points', day).count, isNull);
      expect(parseQuickTask('Room x0', day).count, isNull);
    });

    test('numberedBoxes and resizeNumberedBoxes keep existing ticks and compactNumbered', () {
      final boxes = TodoSubtask.numberedBoxes(4);
      expect(boxes, hasLength(4));
      expect(boxes.every((s) => s.text.isEmpty && s.numbered && !s.done), isTrue);

      final ticked = [
        boxes[0].copyWith(done: true),
        boxes[1],
        boxes[2].copyWith(done: true),
        boxes[3],
      ];

      final grown = TodoSubtask.resizeNumberedBoxes(ticked, 6);
      expect(grown.map((s) => s.done), [true, false, true, false, false, false]);
      expect(grown.every((s) => s.text.isEmpty && s.numbered), isTrue);

      final shrunk = TodoSubtask.resizeNumberedBoxes(ticked, 2);
      expect(shrunk.map((s) => s.done), [true, false]);
    });

    test('adding, ticking, resizing, and reopening a quick list task persists cleanly', () {
      final store = Store.memory();
      addTearDown(store.close);
      store.addHabit(2026, 11, 'Read');
      final state = AppState(store, clock: () => DateTime(2026, 11, 25, 10));
      addTearDown(state.dispose);

      state.quickAddTodo(TodoScope.today, 'Glasses of water x4');
      var item = state.todos[TodoScope.today]!.single;
      expect(item.text, 'Glasses of water');
      expect(item.compactNumbered, isTrue);
      expect(item.subtasks, hasLength(4));

      // Tick boxes 1 and 3.
      state.setTodoSubtasks(TodoScope.today, item, toggleAt(item.subtasks, 0));
      item = state.todos[TodoScope.today]!.single;
      state.setTodoSubtasks(TodoScope.today, item, toggleAt(item.subtasks, 2));
      item = state.todos[TodoScope.today]!.single;
      expect(item.subtasks.map((s) => s.done), [true, false, true, false]);

      // Resize to 5 boxes: existing ticks stay in place.
      state.setTodoSubtasks(TodoScope.today, item, TodoSubtask.resizeNumberedBoxes(item.subtasks, 5));
      item = state.todos[TodoScope.today]!.single;
      expect(item.compactNumbered, isTrue);
      expect(item.subtasks.map((s) => s.done), [true, false, true, false, false]);

      // Reloading from the store preserves the compact numbered list and ticks.
      final reloaded = AppState(store, clock: () => DateTime(2026, 11, 25, 10));
      addTearDown(reloaded.dispose);
      final persisted = reloaded.todos[TodoScope.today]!.single;
      expect(persisted.compactNumbered, isTrue);
      expect(persisted.subtasks.map((s) => s.done), [true, false, true, false, false]);
    });

    test('repeating quick list preserves ticks by position when resized for future occurrences', () {
      final store = Store.memory();
      addTearDown(store.close);
      store.addHabit(2026, 11, 'Read');
      final state = AppState(store, clock: () => DateTime(2026, 11, 25, 10));
      addTearDown(state.dispose);

      state.quickAddTodo(TodoScope.today, 'Deep work blocks x3 every day');
      expect(state.repeats.single.subtasks, hasLength(3));
      expect(state.todos[TodoScope.today]!.single.compactNumbered, isTrue);

      // Tick box 2 on tomorrow's occurrence.
      (TodoScope, TodoItem) occurrenceFor(DateTime d) {
        for (final entry in state.todos.entries) {
          for (final t in entry.value) {
            if (t.repeatDay == d) return (entry.key, t);
          }
        }
        throw StateError('No occurrence for $d');
      }

      final tomorrow = DateTime(2026, 11, 26);
      final (tomorrowScope, tomorrowItem) = occurrenceFor(tomorrow);
      state.setTodoSubtasks(tomorrowScope, tomorrowItem, toggleAt(tomorrowItem.subtasks, 1));
      expect(occurrenceFor(tomorrow).$2.subtasks.map((s) => s.done), [false, true, false]);

      // Resize the repeat from today forward to 5 boxes: tomorrow keeps box 2 ticked.
      final todayItem = state.todos[TodoScope.today]!.single;
      state.setRepeatSubtasks(TodoScope.today, todayItem, state.repeats.single, TodoSubtask.numberedBoxes(5));
      expect(state.repeats.single.subtasks, hasLength(5));
      expect(
        occurrenceFor(tomorrow).$2.subtasks.map((s) => s.done),
        [false, true, false, false, false],
      );
    });

    test('quick list boxes and ticks sync cleanly between devices', () {
      final a = Store.memory(), b = Store.memory();
      addTearDown(a.close);
      addTearDown(b.close);
      a.addHabit(2026, 11, 'Read');
      final syncA = SyncEngine(a, 'a'), syncB = SyncEngine(b, 'b');

      final stateA = AppState(a, clock: () => DateTime(2026, 11, 25, 10));
      addTearDown(stateA.dispose);
      stateA.quickAddTodo(TodoScope.today, 'Pomodoros x4');
      var item = stateA.todos[TodoScope.today]!.single;
      stateA.setTodoSubtasks(TodoScope.today, item, toggleAt(toggleAt(item.subtasks, 0), 3));

      syncA.flush();
      syncB.mergeAll([(syncA.changesSince(0).values.expand((c) => c), 'a')]);

      final stateB = AppState(b, clock: () => DateTime(2026, 11, 25, 10));
      addTearDown(stateB.dispose);
      final synced = stateB.todos[TodoScope.today]!.single;
      expect(synced.text, 'Pomodoros');
      expect(synced.compactNumbered, isTrue);
      expect(synced.subtasks.map((s) => s.done), [true, false, false, true]);
    });
  });
}

import 'package:eclipse/data/store.dart';
import 'package:eclipse/data/sync.dart';
import 'package:eclipse/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a task keeps its time and birthday, and they reach the other computer', () {
    final today = DateTime(2026, 10, 28);
    final first = Store.memory(), second = Store.memory();
    addTearDown(first.close);
    addTearDown(second.close);
    final a = SyncEngine(first, 'first'), b = SyncEngine(second, 'second');
    final item = first.addTodo(TodoScope.month, today, 'Dentist');
    first.editTodo(item.id, 'Dentist', DateTime(2026, 11, 20), today, time: 15 * 60 + 30);
    first.addRepeat('Mum', const RepeatRule.yearly(1), DateTime(2026, 12, 3), time: 9 * 60, birthday: true);
    a.flush();
    b.mergeAll([(a.changesSince(0).values.expand((changes) => changes), 'first')]);

    final there = second.todos(TodoScope.month, '2026-10').single;
    expect((there.dueTime, there.birthday), (15 * 60 + 30, false));
    final repeat = second.repeats().single;
    expect((repeat.time, repeat.birthday), (9 * 60, true));

    // Its times are made with them.
    second.makeOccurrence(repeat, DateTime(2026, 12, 3));
    final made = second.todos(TodoScope.month, '2026-12').singleWhere((t) => t.text == 'Mum');
    expect((made.dueTime, made.birthday), (9 * 60, true));

    // And the history keeps them.
    final lists = second.todoListsOn(today);
    final dentist = lists[TodoScope.month]!.singleWhere((t) => t.text == 'Dentist');
    expect(dentist.dueTime, 15 * 60 + 30);
  });

  test('categories from before birthdays: only Birthday carries over', () {
    final store = Store.memory();
    addTearDown(store.close);
    final today = DateTime(2026, 10, 28);
    final party = store.addTodo(TodoScope.month, today, 'Party');
    final mum = store.addTodo(TodoScope.month, today, 'Mum');
    store.raw.execute("UPDATE todos SET category = 'event' WHERE id = ?", [party.id]);
    store.raw.execute("UPDATE todos SET category = 'birthday' WHERE id = ?", [mum.id]);
    final todos = store.todos(TodoScope.month, '2026-10');
    expect({for (final t in todos) t.text: t.birthday}, {'Party': false, 'Mum': true});
  });

  test('birthdays without subtasks auto-complete at the end of their day', () {
    final store = Store.memory();
    addTearDown(store.close);
    final birthdayDay = DateTime(2026, 12, 3);
    final nextDay = DateTime(2026, 12, 4);

    store.addRepeat("Mum's birthday", const RepeatRule.yearly(1), birthdayDay, birthday: true);
    store.makeRepeats(birthdayDay);
    final onDay = store.startDay(birthdayDay)[TodoScope.today]!;
    expect(onDay.single.text, "Mum’s birthday");
    expect(onDay.single.done, isFalse);

    final after = store.startDay(nextDay)[TodoScope.today]!;
    expect(after, isEmpty);

    final past = store.todoListsOn(birthdayDay)[TodoScope.today]!;
    expect(past.single.text, "Mum’s birthday");
    expect(past.single.done, isTrue);
  });

  test('birthdays with unfinished subtasks carry forward instead of auto-completing', () {
    final store = Store.memory();
    addTearDown(store.close);
    final birthdayDay = DateTime(2026, 12, 3);
    final nextDay = DateTime(2026, 12, 4);

    store.addRepeat(
      "Sam's birthday",
      const RepeatRule.yearly(1),
      birthdayDay,
      birthday: true,
      subtasks: const [TodoSubtask('Buy card')],
    );
    store.makeRepeats(birthdayDay);
    final onDay = store.startDay(birthdayDay)[TodoScope.today]!;
    expect(onDay.single.done, isFalse);

    final after = store.startDay(nextDay)[TodoScope.today]!;
    expect(after.single.text, "Sam’s birthday");
    expect(after.single.done, isFalse);

    // Completing all subtasks marks the birthday done.
    store.setTodoSubtasks(TodoScope.today, after.single, const [TodoSubtask('Buy card', done: true)], nextDay, today: nextDay);
    final finished = store.todos(TodoScope.today, dateKey(nextDay)).single;
    expect(finished.done, isTrue);
  });

  test('missed birthdays without subtasks auto-complete on their own day when reopened later', () {
    final store = Store.memory();
    addTearDown(store.close);
    final earlier = DateTime(2026, 12, 1);
    final birthdayDay = DateTime(2026, 12, 3);
    final reopened = DateTime(2026, 12, 6);

    store.addRepeat("Ana's birthday", const RepeatRule.yearly(1), birthdayDay, birthday: true);
    store.makeRepeats(earlier);
    store.startDay(earlier);

    store.makeRepeats(reopened);
    expect(store.startDay(reopened)[TodoScope.today], isEmpty);
    expect(store.todoListsOn(birthdayDay)[TodoScope.today]!.single.done, isTrue);
    expect(store.todoListsOn(DateTime(2026, 12, 4))[TodoScope.today], isEmpty);
  });

  test('local birthday auto-complete does not overwrite subtasks synced from another device', () {
    final first = Store.memory(), second = Store.memory();
    addTearDown(first.close);
    addTearDown(second.close);
    final a = SyncEngine(first, 'first'), b = SyncEngine(second, 'second');
    final birthdayDay = DateTime(2026, 12, 3);
    final nextDay = DateTime(2026, 12, 4);

    final item = first.addTodo(TodoScope.today, birthdayDay, "Alex's birthday");
    first.editTodo(item.id, "Alex's birthday", birthdayDay, birthdayDay, birthday: true);
    a.flush();
    b.mergeAll([(a.changesSince(0).values.expand((c) => c), 'first')]);
    b.flush();

    // Second device rolls into next day and auto-completes locally.
    second.startDay(nextDay);
    expect(second.todos(TodoScope.today, dateKey(nextDay)), isEmpty);

    // First device adds a subtask on the birthday and syncs.
    final live = first.todos(TodoScope.today, dateKey(birthdayDay)).single;
    first.setTodoSubtasks(TodoScope.today, live, const [TodoSubtask('Call Alex')], birthdayDay, today: birthdayDay);
    a.flush();
    b.mergeAll([(a.changesSince(0).values.expand((c) => c), 'first')]);

    // After re-running startDay, second device keeps it open and carried forward.
    final carried = second.startDay(nextDay)[TodoScope.today]!;
    expect(carried.single.text, "Alex’s birthday");
    expect(carried.single.done, isFalse);
    expect(carried.single.subtasks.single.text, 'Call Alex');
  });

  test('unticking a past task after sync does not resurrect completed past birthdays into Today', () {
    final store = Store.memory();
    addTearDown(store.close);
    final sync = SyncEngine(store, 'local');
    final birthdayDay = DateTime(2026, 12, 7);
    final yesterday = DateTime(2026, 12, 15);
    final today = DateTime(2026, 12, 16);

    // Birthday starts in the month list before its day, and a regular task is ticked yesterday.
    final earlier = DateTime(2026, 12, 2);
    store.addRepeat("Dad's birthday", const RepeatRule.yearly(1), birthdayDay, birthday: true);
    store.makeRepeats(earlier);
    final chore = store.addTodo(TodoScope.today, yesterday, 'Wash clothes');
    final other = store.addTodo(TodoScope.today, yesterday, 'Airport pickup');
    sync.flush();

    // Opening on today auto-completes the past birthday and carries forward open tasks.
    final opened = store.startDay(today)[TodoScope.today]!;
    expect(opened.where((t) => t.birthday), isEmpty);

    // Ticking a carried task marks a locally-moved row edited, then unticking a past task runs setPastTodoDone.
    store.setTodoDone(other.id, true, day: today);
    store.setPastTodoDone(TodoScope.today, yesterday, chore, true, today);
    store.setPastTodoDone(TodoScope.today, yesterday, chore, false, today);

    // The past birthday must stay completed on its own day and not reappear in Today.
    final todayList = store.todos(TodoScope.today, dateKey(today));
    expect(todayList.where((t) => t.birthday), isEmpty);
    expect(todayList.map((t) => t.text), contains('Wash clothes'));
    final onBirthday = store.todoListsOn(birthdayDay)[TodoScope.today]!;
    expect(onBirthday.singleWhere((t) => t.birthday).done, isTrue);
  });
}

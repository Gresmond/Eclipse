import 'dart:io';

import 'package:eclipse/app_state.dart';
import 'package:eclipse/data/journal_files.dart';
import 'package:eclipse/data/store.dart';
import 'package:eclipse/data/sync.dart';
import 'package:eclipse/models.dart';
import 'package:eclipse/util/lru_cache.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Store store;
  late AppState state;
  setUp(() {
    store = Store.memory();
    store.addHabit(2026, 10, 'Review habit');
    state = AppState(store, clock: () => DateTime(2026, 10, 26));
  });
  tearDown(() {
    state.dispose();
    store.close();
  });

  test('historical lists share a day load and invalidate after a correction', () {
    final yesterday = DateTime(2026, 10, 25);
    state.addTodo(TodoScope.today, 'Yesterday task', day: yesterday);
    final before = state.todosOn(TodoScope.today, yesterday);
    state.todosOn(TodoScope.week, yesterday);
    expect(state.todosOn(TodoScope.today, yesterday), same(before));
    state.editTodo(TodoScope.today, before.single, 'Corrected', null, day: yesterday);
    final after = state.todosOn(TodoScope.today, yesterday);
    expect(after, same(state.todosOn(TodoScope.today, yesterday)));
    expect(after.single.text, 'Corrected');
    expect(after, isNot(same(before)));
  });

  test('sparse streak computation preserves weekend and other-day semantics', () {
    final habit = state.habits.first;
    store.setEntry('2010-01-01', habit.id, HabitStatus.done);
    store.setEntry('2026-10-22', habit.id, HabitStatus.done);
    store.setEntry('2026-10-23', habit.id, HabitStatus.other);
    expect(store.streaks(habit.id, DateTime(2026, 10, 26)), (1, 1));
    store.setEntry('2026-10-26', habit.id, HabitStatus.done);
    expect(store.streaks(habit.id, DateTime(2026, 10, 26)), (2, 2));
    // A missed rest weekend is passed over too.
    store.setEntry('2026-10-24', habit.id, HabitStatus.missed);
    expect(store.streaks(habit.id, DateTime(2026, 10, 26)), (2, 2));
  });

  test('LRU eviction and clearing release resources exactly once', () {
    final disposed = <String>[];
    final cache = LruCache<int, String>(2, onEvict: disposed.add);
    cache[1] = 'first';
    cache[2] = 'second';
    expect(cache[1], 'first');
    cache[3] = 'third';
    expect(cache.keys, orderedEquals([1, 3]));
    expect(disposed, ['second']);
    cache.clear();
    expect(disposed, ['second', 'first', 'third']);
    expect(cache, isEmpty);
  });

  test('journal saves are ordered and shutdown flushes the final draft', () async {
    final dir = Directory.systemTemp.createTempSync('eclipse_journal_queue_');
    final disk = Store.memory();
    final files = JournalFiles(dir);
    final local = AppState(disk, journalFiles: files, clock: () => DateTime(2026, 10, 26));
    addTearDown(() {
      local.dispose();
      dir.deleteSync(recursive: true);
    });
    final day = local.today;
    final first = local.setJournal(day, 'First');
    final second = local.setJournal(day, 'Second');
    expect(local.journalOf(day), 'Second', reason: 'SQLite is written immediately');
    await Future.wait([first, second]);
    expect(files.fileFor(day).readAsStringSync(), contains('Second'));
    local.draftJournal(day, 'Final draft');
    await local.shutdown();
    expect(files.fileFor(day).readAsStringSync(), contains('Final draft'));
  });

  test('journal edits during a folder move cannot be overwritten by the copy', () async {
    final dir = Directory.systemTemp.createTempSync('eclipse_journal_move_');
    final disk = Store.memory();
    final files = JournalFiles(Directory('${dir.path}/old'));
    final local = AppState(disk, journalFiles: files, clock: () => DateTime(2026, 10, 26));
    addTearDown(() {
      local.dispose();
      disk.close();
      dir.deleteSync(recursive: true);
    });
    await local.setJournal(local.today, 'Before');
    final moving = local.useJournalFolder(Directory('${dir.path}/new'));
    await Future<void>.delayed(Duration.zero);
    final writing = local.setJournal(local.today, 'After');
    await moving;
    await writing;
    await local.flushFiles();
    expect(files.fileFor(local.today).readAsStringSync(), contains('After'));
  });

  test('async sync preparation saves intervening drafts immediately before merge', () async {
    final dir = Directory.systemTemp.createTempSync('eclipse_sync_prepare_');
    final remote = Store.memory();
    addTearDown(() {
      remote.close();
      dir.deleteSync(recursive: true);
    });
    final theirs = SyncEngine(remote, 'remote');
    final ours = SyncEngine(store, 'local');
    remote.setJournal('2026-10-26', 'Original');
    theirs.claimAll();
    ours.mergeAll([(theirs.changesSince(0).values.expand((rows) => rows), 'Remote')]);
    remote.setJournal('2026-10-26', 'Remote edit');
    theirs.flush();
    await SyncFolder(dir, 'remote', 'Remote').write(theirs, 0);
    var saves = 0;
    final folder = SyncFolder(dir, 'local', 'Local');
    await folder.readAsync(
      ours,
      beforeMerge: () {
        saves++;
        store.setJournal('2026-10-26', 'Local draft');
      },
    );
    expect(saves, 1);
    expect(store.journal('2026-10-26'), contains('Local draft'));
    expect(store.journal('2026-10-26'), contains('Remote edit'));
    await folder.readAsync(ours, canMerge: () => false, beforeMerge: () => fail('stopped sync must not merge'));
  });

  test('AppState caches firstMonth, emits single post-write notifications, keeps habitsFor read-only, and isolates UI state', () {
    final localStore = Store.memory();
    addTearDown(localStore.close);
    localStore.addHabit(2026, 10, 'Read');
    final localState = AppState(localStore, clock: () => DateTime(2026, 10, 23));
    addTearDown(localState.dispose);

    expect(localState.firstMonth, (2026, 10));
    final lookupsBefore = localState.debugFirstMonthLookups;
    localState.setTheme('Lunar Eclipse');
    expect(localState.firstMonth, (2026, 10));
    expect(localState.debugFirstMonthLookups, lookupsBefore);

    localState.setJournal(DateTime(2026, 9, 5), 'Earlier day');
    expect(localState.firstMonth, (2026, 9));
    expect(localState.debugFirstMonthLookups, lookupsBefore + 1);

    final monthsBefore = localStore.raw.select('SELECT year, month FROM habit_months').length;
    final preview = localState.habitsFor(2026, 8);
    expect(preview.map((h) => h.name), ['Read']);
    expect(localState.isPreviewMonth(2026, 8), isTrue);
    expect(localStore.raw.select('SELECT year, month FROM habit_months').length, monthsBefore);

    var notifications = 0;
    late int seenHour;
    late String? seenTheme;
    late bool seenFollow;
    late bool seenJournalFiles;
    localState.addListener(() {
      notifications++;
      seenHour = localState.dayStartHour;
      seenTheme = localState.themeName;
      seenFollow = localState.followNightLight;
      seenJournalFiles = localState.keepsJournalFiles;
    });

    notifications = 0;
    localState.setDayStartHour(4);
    expect(notifications, 1);
    expect(seenHour, 4);

    notifications = 0;
    localState.setTheme('Sunrise');
    expect(notifications, 1);
    expect(seenTheme, 'Sunrise');

    notifications = 0;
    localState.setFollowNightLight(false);
    expect(notifications, 1);
    expect(seenFollow, isFalse);

    notifications = 0;
    localState.setKeepsJournalFiles(false);
    expect(notifications, 1);
    expect(seenJournalFiles, isFalse);

    final store2 = Store.memory();
    addTearDown(store2.close);
    final other = AppState(store2, clock: () => DateTime(2026, 10, 23));
    addTearDown(other.dispose);
    localState.openedTasks.add((TodoScope.today, 42));
    localState.draggingTask.value = true;
    expect(other.openedTasks, isEmpty);
    expect(other.draggingTask.value, isFalse);
  });

  test('checkReminders skips redundant SQLite scans until nextDueAt or task mutation', () {
    var now = DateTime(2026, 10, 26, 9, 0);
    final localStore = Store.memory();
    addTearDown(localStore.close);
    final localState = AppState(localStore, clock: () => now);
    addTearDown(localState.dispose);

    localState.addTodo(TodoScope.today, 'Call', time: 10 * 60, reminders: Reminder.quarterBefore.bit);
    localState.debugReminderQueries = 0;

    localState.checkReminders();
    expect(localState.debugReminderQueries, 1);
    expect(localState.reminderCards, isEmpty);

    now = DateTime(2026, 10, 26, 9, 10);
    localState.checkReminders();
    now = DateTime(2026, 10, 26, 9, 30);
    localState.checkReminders();
    now = DateTime(2026, 10, 26, 9, 44);
    localState.checkReminders();
    expect(localState.debugReminderQueries, 1);
    expect(localState.reminderCards, isEmpty);

    now = DateTime(2026, 10, 26, 9, 45);
    localState.checkReminders();
    expect(localState.debugReminderQueries, 2);
    expect(localState.reminderCards, hasLength(1));

    now = DateTime(2026, 10, 26, 9, 46);
    localState.checkReminders();
    expect(localState.debugReminderQueries, 2);

    localState.addTodo(TodoScope.today, 'Other task');
    localState.checkReminders();
    expect(localState.debugReminderQueries, 3);
  });
}

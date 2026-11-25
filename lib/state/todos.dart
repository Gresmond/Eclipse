part of '../app_state.dart';

/// To-dos in the Today, Tomorrow, week and month lists, past days' lists,
/// and repeating tasks.
mixin _Todos on ChangeNotifier {
  Store get store;
  DateTime get today;
  void _startDay();
  List<Holiday> get holidays;
  void _removed(String label, List<RowsBefore> before);
  void _quietReminders(bool Function(String uid) which);
  void _pruneReminderCards({bool notify = true});
  void _invalidateFirstDay();

  /// Whether a uid is one of repeat [uid]'s times.
  static bool Function(String) _timesOf(String uid) =>
      (other) => other.startsWith('$uid@');

  /// Tasks whose subtasks are expanded in this AppState, and whether any row
  /// or subtask drag is in progress (scoped per AppState rather than static globals).
  final openedTasks = <(TodoScope, int)>{};
  final draggingTask = ValueNotifier<bool>(false);

  int todosRevision = 0;
  final _todoDays = LruCache<String, Map<TodoScope, List<TodoItem>>>(3);
  final _orderedTodos = LruCache<(TodoScope, String?), List<TodoItem>>(16);

  /// The repeats stay: everything that changes one forgets them itself.
  void _todosChanged({bool notify = true}) {
    _todoDays.clear();
    _orderedTodos.clear();
    _invalidateFirstDay();
    todosRevision++;
    _pruneReminderCards(notify: false);
    if (notify) notifyListeners();
  }

  final Map<TodoScope, List<TodoItem>> todos = {};

  /// What's worked out from the lists under [key], kept until they change:
  /// Week ahead and Further ahead both plan the same days from them.
  T fromTodos<T extends Object>(Object key, T Function() build) {
    if (_fromTodosAt != todosRevision) {
      _fromTodos.clear();
      _fromTodosAt = todosRevision;
    }
    return _fromTodos.putIfAbsent(key, build) as T;
  }

  final _fromTodos = <Object, Object>{};
  int? _fromTodosAt;

  /// Today and the preceding calendar day remain editable.
  bool canEditDay(DateTime day) =>
      !dateOnly(day).isAfter(today) && !dateOnly(day).isBefore(DateTime(today.year, today.month, today.day - 1));

  void _reloadTodos([Iterable<TodoScope> scopes = TodoScope.values]) {
    for (final scope in scopes) {
      final next = store.todos(scope, scope.period(today));
      final previous = todos[scope]!;
      if (previous.length != next.length ||
          !Iterable.generate(next.length, (i) => previous[i].sameContent(next[i])).every((same) => same)) {
        todos[scope] = next;
      }
    }
  }

  void quickAddTodo(
    TodoScope scope,
    String text, {
    DateTime? dueDate,
    int? time,
    bool birthday = false,
    int reminders = 0,
    String? location,
    List<TodoSubtask> subtasks = const [],
    bool allowSmart = true,
  }) {
    if (allowSmart) {
      final explicitBirthday = birthday;
      final defaultDay =
          dueDate ?? (scope == TodoScope.tomorrow ? DateTime(today.year, today.month, today.day + 1) : today);
      final parsed = parseQuickTask(text, today, defaultDay: defaultDay, defaultTime: time);
      text = parsed.name;
      if (parsed.day case final day?) {
        if (dueDate == null) (scope, dueDate) = scopeForDay(today, day);
      }
      birthday = birthday || parsed.birthday;
      time = birthday ? null : (time ?? parsed.minutes);
      location ??= parsed.location;
      reminders = Reminder.allowed(reminders | parsed.reminders, birthday: birthday, time: time);
      if (subtasks.isEmpty && parsed.count != null) {
        subtasks = TodoSubtask.numberedBoxes(parsed.count!);
      }
      final rule = parsed.repeat ?? (!explicitBirthday && birthday ? const RepeatRule.yearly(1) : null);
      if (rule != null) {
        addRepeat(
          text,
          rule,
          dueDate ?? parsed.day ?? defaultDay,
          until: parsed.repeat != null ? parsed.until : null,
          time: time,
          birthday: birthday,
          location: location,
          reminders: reminders,
          subtasks: subtasks,
        );
        return;
      }
    }
    addTodo(
      scope,
      text,
      dueDate: dueDate,
      time: time,
      birthday: birthday,
      reminders: reminders,
      location: location,
      subtasks: subtasks,
    );
  }

  void addTodo(
    TodoScope scope,
    String text, {
    DateTime? day,
    DateTime? dueDate,
    int? time,
    bool birthday = false,
    int reminders = 0,
    String? location,
    List<TodoSubtask> subtasks = const [],
  }) {
    final target = day ?? today;
    if (text.trim().isEmpty || !canEditDay(target)) return;
    final value = normaliseNote(text.trim());
    if (target == today) {
      final item = store.addTodo(scope, today, value);
      todos[scope] = [...todos[scope]!, item];
      if (subtasks.isNotEmpty) {
        store.setTodoSubtasks(scope, item, subtasks, today, today: today);
      }
      if (dueDate != null || time != null || birthday || reminders != 0 || location != null) {
        store.editTodo(
          item.id,
          value,
          dueDate,
          today,
          time: time,
          birthday: birthday,
          reminders: reminders,
          location: location,
        );
        _quietReminders((uid) => uid == item.uid);
        store.promoteDueTodos(today, earliest: today);
        store.rollTomorrowToToday(dateKey(today));
        _reloadTodos();
      } else if (subtasks.isNotEmpty) {
        _reloadTodos();
      }
    } else if (scope == TodoScope.tomorrow) {
      final item = store.addPastTomorrowTodo(
        target,
        today,
        value,
        dueDate: dueDate,
        time: time,
        birthday: birthday,
        reminders: reminders,
        location: location,
      );
      if (subtasks.isNotEmpty) {
        store.setTodoSubtasks(scope, item, subtasks, target, today: today);
      }
      if (reminders != 0 || time != null || birthday) {
        _quietReminders((uid) => uid == item.uid);
      }
      _reloadTodos();
    } else {
      store.editPastTodo(
        scope,
        target,
        text: value,
        subtasks: subtasks.isEmpty ? null : TodoSubtask.encode(subtasks),
        dueDate: dueDate,
        time: time,
        birthday: birthday,
        reminders: reminders,
        location: location,
      );
    }
    _todosChanged();
  }

  List<TodoItem> todosOn(TodoScope scope, DateTime day) =>
      _todoDays.putIfAbsent(dateKey(day), () => store.todoListsOn(day))[scope]!;

  List<TodoItem> orderedTodos(TodoScope scope, {DateTime? day}) => _orderedTodos.putIfAbsent((
    scope,
    day == null ? null : dateKey(day),
  ), () => sortTodos(day == null ? todos[scope]! : todosOn(scope, day)));

  void toggleTodo(TodoItem item, {DateTime? day, TodoScope scope = TodoScope.today}) {
    final target = day ?? today;
    if (!canEditDay(target)) return;
    if (target == today) {
      final touched = store.setTodoDone(item.id, !item.done, day: today);
      _reloadTodos(touched);
    } else {
      store.setPastTodoDone(scope, target, item, !item.done, today);
      _reloadTodos();
    }
    _todosChanged();
  }

  static bool _onlySubtaskTicksChanged(List<TodoSubtask> a, List<TodoSubtask> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].text != b[i].text || a[i].numbered != b[i].numbered || a[i].note != b[i].note) return false;
    }
    return true;
  }

  void setTodoSubtasks(TodoScope scope, TodoItem item, List<TodoSubtask> children, {DateTime? day}) {
    final target = day ?? today;
    if (!canEditDay(target)) return;
    if (!_onlySubtaskTicksChanged(item.subtasks, children)) {
      _removed('Changed subtasks of “${item.text}”', _taskSnapshots(item));
    }
    store.setTodoSubtasks(scope, item, children, target, today: today);
    _reloadTodos();
    _todosChanged();
  }

  /// Gives [item] the note [note], or takes its note away for a blank one.
  void setTodoNote(TodoScope scope, TodoItem item, String? note, {DateTime? day}) {
    final target = day ?? today;
    if (!canEditDay(target) || cleanNote(note) == item.note) return;
    final touched = store.setTodoNote(scope, item, note, target, today: today);
    _reloadTodos(touched);
    _todosChanged();
  }

  /// Without a [time], it has none; not a [birthday] unless set, and no
  /// [reminders] or [location].
  void editTodo(
    TodoScope scope,
    TodoItem item,
    String text,
    DateTime? dueDate, {
    DateTime? day,
    int? time,
    bool birthday = false,
    int reminders = 0,
    String? location,
  }) {
    final target = day ?? today;
    if (!canEditDay(target) || text.trim().isEmpty) return;
    final value = normaliseNote(text.trim());
    if (target == today) {
      final anchoredDue =
          !item.done &&
              dueDate != null &&
              dueDate.isBefore(today) &&
              (time != item.dueTime || reminders != item.reminders)
          ? today
          : dueDate;
      store.editTodo(
        item.id,
        value,
        anchoredDue,
        today,
        time: time,
        birthday: birthday,
        reminders: reminders,
        location: location,
      );
      // Given another day, or cleared on a week/month task, it goes where it belongs.
      if (anchoredDue != item.dueDate) {
        if (anchoredDue != null) {
          final (destination, due) = scopeForDay(today, anchoredDue);
          store.moveTodo(item.id, destination, today, due: due);
        } else if (scope == TodoScope.week || scope == TodoScope.month) {
          store.moveTodo(item.id, TodoScope.today, today);
        }
      }
      _quietReminders((uid) => uid == item.uid);
      store.promoteDueTodos(today, earliest: today);
      store.rollTomorrowToToday(dateKey(today));
      _reloadTodos();
    } else {
      store.editPastTodo(
        scope,
        target,
        item: item,
        text: value,
        dueDate: dueDate,
        time: time,
        birthday: birthday,
        reminders: reminders,
        location: location,
      );
    }
    _todosChanged();
  }

  /// Makes [source] a step of [target]; with [future], of every time after
  /// it too, when [target] is a repeat's.
  bool nestTodo(TodoScope sourceScope, TodoItem source, TodoScope targetScope, TodoItem target, {bool future = false}) {
    final from = todos[sourceScope]!.where((item) => item.id == source.id).firstOrNull;
    final into = todos[targetScope]!.where((item) => item.id == target.id).firstOrNull;
    if (from == null || into == null || from.id == into.id || from.done || into.done || from.subtasks.isNotEmpty) {
      return false;
    }
    final repeat = future ? repeatOf(into) : null;
    final snapshots = [
      ..._taskSnapshots(from),
      ..._taskSnapshots(into),
      if (repeat != null) ..._repeatBefore(repeat),
    ];
    store.transaction(() {
      store.nestTodo(targetScope, from, into, today);
      if (repeat != null) {
        store.setRepeatSubtasks(
          repeat.uid,
          [
            for (final s in into.subtasks) TodoSubtask(s.text, numbered: s.numbered),
            TodoSubtask(from.text, numbered: into.numbered, note: from.note),
          ],
          into.repeatDay ?? today,
          today,
        );
      }
    });
    _removed('Nested “${from.text}”', snapshots);
    if (repeat != null) _repeats = null;
    _reloadTodos();
    _todosChanged();
    return true;
  }

  /// Puts [items], open tasks of one of today's day lists, in this order.
  void orderTodos(List<TodoItem> items) {
    store.setTodoPositions([for (final item in items) item.id], today);
    _reloadTodos();
    _todosChanged();
  }

  void moveTodo(TodoScope source, TodoItem item, TodoScope destination) {
    if (source == destination) return;
    final current = todos[source]!.where((t) => t.id == item.id).firstOrNull;
    if (current == null || current.done) return;
    store.moveTodo(current.id, destination, today);
    _quietReminders((uid) => uid == current.uid);
    _reloadTodos();
    _todosChanged();
  }

  /// Moves an open task to [day]: Today, Tomorrow, or due that day.
  void moveTodoTo(TodoScope source, TodoItem item, DateTime day) {
    final current = todos[source]!.where((t) => t.id == item.id).firstOrNull;
    if (current == null || current.done || day.isBefore(today)) return;
    final (scope, due) = scopeForDay(today, day);
    if (due == null) return moveTodo(source, current, scope);
    store.moveTodo(current.id, scope, today, due: due);
    // As after an edit, what it would have reminded of already is past.
    _quietReminders((uid) => uid == current.uid);
    _reloadTodos();
    _todosChanged();
  }

  List<RowsBefore> _taskSnapshots(TodoItem item) => [
    store.rowsBefore('todos', ['uid'], 'uid = ?', [item.uid]),
    store.rowsBefore('todo_history', ['uid', 'day'], 'uid = ?', [item.uid]),
  ];

  void removeTodo(TodoScope scope, TodoItem item, {DateTime? day}) {
    final target = day ?? today;
    if (!canEditDay(target)) return;
    if (item.uid case final uid?) {
      _removed('Removed “${item.text}”', [
        store.rowsBefore('todos', ['uid'], 'uid = ?', [uid]),
        store.rowsBefore('todo_history', ['uid', 'day'], 'uid = ?', [uid]),
      ]);
    }
    if (target == today) {
      store.deleteTodo(item.id, day: today);
      todos[scope] = [
        for (final task in todos[scope]!)
          if (task.id != item.id) task,
      ];
    } else {
      store.editPastTodo(scope, target, item: item, deleted: true);
    }
    _todosChanged();
  }

  // Repeating tasks

  List<Repeat>? _repeats;
  Map<String, Repeat>? _repeatsByUid;
  List<Repeat> get repeats => _repeats ??= store.repeats();

  /// The repeat [item] is a time of, while it still repeats after its day.
  Repeat? repeatOf(TodoItem item) {
    final uid = item.repeatUid, day = item.repeatDay;
    if (uid == null || day == null) return null;
    final all = repeats;
    final byUid = identical(_repeatsOf, all) && _repeatsByUid != null
        ? _repeatsByUid!
        : (_repeatsByUid = {for (final r in _repeatsOf = all) r.uid: r});
    final repeat = byUid[uid];
    if (repeat == null || repeat.next(DateTime(day.year, day.month, day.day + 1)) == null) return null;
    return repeat;
  }

  List<Repeat>? _repeatsOf;

  /// The times each repeat has made from a day on, by day and repeat, as
  /// [comingOccurrence] asks for them. Only making times or taking in
  /// another computer's adds to them, and both go through [_startDay],
  /// which forgets them; ticking, moving or removing a task doesn't.
  final _made = <String, Map<String, Set<String>>>{};

  /// Times the made times were read for [comingOccurrence], for tests.
  @visibleForTesting
  int debugMadeLookups = 0;

  Set<String> _madeFrom(Repeat repeat, DateTime from) =>
      _made.putIfAbsent(dateKey(from), () {
        debugMadeLookups++;
        return store.madeOccurrencesFrom(from);
      })[repeat.uid] ??
      const {};

  /// The first time [repeat] comes round on or after [from] that wasn't
  /// taken away, made or not and done or not: the one time of it shown.
  /// [kept] has the uids of the to-dos still in a list.
  DateTime? comingOccurrence(Repeat repeat, DateTime from, {Set<String> kept = const {}}) {
    final made = _madeFrom(repeat, from);
    for (var day = repeat.next(from); day != null; day = repeat.next(DateTime(day.year, day.month, day.day + 1))) {
      final uid = '${repeat.uid}@${dateKey(day)}';
      if (kept.contains(uid) || (!made.contains(uid) && !StoreTodos.pausedOn(repeat, day, holidays))) return day;
    }
    return null;
  }

  /// The days from [from] to [to] that [repeat] comes round on and hasn't
  /// made a to-do for: one made is listed itself, wherever it's moved to,
  /// and one taken away stays away.
  List<DateTime> unmadeOccurrences(Repeat repeat, DateTime from, DateTime to) {
    final made = _madeFrom(repeat, today);
    return [
      for (
        var day = repeat.next(from);
        day != null && !day.isAfter(to);
        day = repeat.next(DateTime(day.year, day.month, day.day + 1))
      )
        if (!made.contains('${repeat.uid}@${dateKey(day)}') && !StoreTodos.pausedOn(repeat, day, holidays)) day,
    ];
  }

  /// [repeat]'s to-do for [day], made now so it can be changed on its own.
  TodoItem occurrence(Repeat repeat, DateTime day) {
    final item = store.makeOccurrence(repeat, day);
    _startDay();
    _invalidateFirstDay();
    notifyListeners();
    return item;
  }

  void addRepeat(
    String text,
    RepeatRule rule,
    DateTime start, {
    DateTime? until,
    int? time,
    bool birthday = false,
    int reminders = 0,
    String? location,
    List<TodoSubtask> subtasks = const [],
  }) {
    if (text.trim().isEmpty) return;
    final repeat = store.addRepeat(
      normaliseNote(text.trim()),
      rule,
      start,
      until: until,
      time: time,
      birthday: birthday,
      reminders: reminders,
      location: location,
      subtasks: subtasks,
    );
    _startDay();
    _quietReminders(_timesOf(repeat.uid));
    _invalidateFirstDay();
    notifyListeners();
  }

  DateTime? _firstActiveOccurrence(Repeat repeat, DateTime from) {
    for (var d = repeat.next(from); d != null; d = repeat.next(DateTime(d.year, d.month, d.day + 1))) {
      if (!StoreTodos.pausedOn(repeat, d, holidays)) return d;
    }
    return null;
  }

  /// Makes [item] repeat from [start], or its day (or today), on, in place
  /// of it. Its checklist goes with it: every time starts with the steps
  /// unticked, and the first keeps the ticks and notes it had.
  void makeRepeating(
    TodoScope scope,
    TodoItem item,
    String text,
    RepeatRule rule, {
    DateTime? start,
    DateTime? until,
    int? time,
    bool birthday = false,
    int reminders = 0,
    String? location,
    ({String? value})? note,
  }) {
    if (text.trim().isEmpty) return;
    final day =
        start ??
        item.dueDate ??
        (scope == TodoScope.tomorrow ? DateTime(today.year, today.month, today.day + 1) : today);
    final first = day.isBefore(today) ? today : dateOnly(day);
    final keptNote = note != null ? cleanNote(note.value) : item.note;
    final repeat = store.transaction(() {
      final repeat = store.addRepeat(
        normaliseNote(text.trim()),
        rule,
        first,
        until: until,
        time: time,
        birthday: birthday,
        reminders: reminders,
        location: location,
        subtasks: item.subtasks,
      );
      final occDay = _firstActiveOccurrence(repeat, first);
      if (item.done) {
        if (occDay == today) {
          store.deleteTodo(item.id, day: today);
          final occurrence = store.makeOccurrence(repeat, today);
          if (item.subtasks.isNotEmpty) {
            store.setTodoSubtasks(TodoScope.month, occurrence, item.subtasks, today, today: today);
          }
          if (keptNote != null) store.setTodoNote(TodoScope.month, occurrence, keptNote, today, today: today);
          store.setTodoDone(occurrence.id, true, day: today, cascade: false);
        } else if (occDay != null && (keptNote != null || item.subtasks.any((child) => child.note != null))) {
          final occurrence = store.makeOccurrence(repeat, occDay);
          if (item.subtasks.any((child) => child.note != null)) {
            store.setTodoSubtasks(
              TodoScope.month,
              occurrence,
              [for (final child in item.subtasks) child.copyWith(done: false)],
              today,
              today: today,
            );
          }
          if (keptNote != null) store.setTodoNote(TodoScope.month, occurrence, keptNote, today, today: today);
        }
      } else {
        store.deleteTodo(item.id, day: today);
        // The first time keeps its ticks and notes, which the repeat doesn't.
        final kept = keptNote != null || item.subtasks.any((child) => child.done || child.note != null);
        if (kept && occDay != null) {
          final occurrence = store.makeOccurrence(repeat, occDay);
          store.setTodoSubtasks(TodoScope.month, occurrence, item.subtasks, today, today: today);
          if (keptNote != null) store.setTodoNote(TodoScope.month, occurrence, keptNote, today, today: today);
        }
      }
      return repeat;
    });
    _startDay();
    _quietReminders(_timesOf(repeat.uid));
    _invalidateFirstDay();
    notifyListeners();
  }

  /// Renames [repeat] from [from] on, and sets its time, whether it's a
  /// birthday, its reminders and its location.
  void renameRepeat(
    Repeat repeat,
    String text,
    DateTime from, {
    int? time,
    bool birthday = false,
    int reminders = 0,
    String? location,
  }) {
    if (text.trim().isEmpty) return;
    store.renameRepeat(
      repeat.uid,
      normaliseNote(text.trim()),
      from,
      today,
      time: time,
      birthday: birthday,
      reminders: reminders,
      location: location,
    );
    _repeats = null;
    _reloadTodos();
    _quietReminders(_timesOf(repeat.uid));
    _todosChanged();
  }

  /// Gives [item], a time of [repeat], the checklist [children], and every
  /// time of it after this one too.
  void setRepeatSubtasks(TodoScope scope, TodoItem item, Repeat repeat, List<TodoSubtask> children, {DateTime? day}) {
    final target = day ?? today;
    if (!canEditDay(target)) return;
    final snapshots = _repeatBefore(repeat);
    store.transaction(() {
      store.setRepeatSubtasks(repeat.uid, children, item.repeatDay ?? target, today);
      store.setTodoSubtasks(scope, item, children, target, today: today);
    });
    _removed('Changed repeating subtasks', snapshots);
    _repeats = null;
    _reloadTodos();
    _todosChanged();
  }

  List<RowsBefore> _repeatBefore(Repeat repeat) {
    final range = StoreTodos.occurrenceRange(repeat.uid);
    return [
      store.rowsBefore('todo_repeats', ['uid'], 'uid = ?', [repeat.uid]),
      store.rowsBefore('todos', ['uid'], 'uid >= ? AND uid < ?', range),
      store.rowsBefore('todo_history', ['uid', 'day'], 'uid >= ? AND uid < ?', range),
    ];
  }

  /// Stops [repeat] coming round from [from] on.
  void endRepeat(Repeat repeat, DateTime from) {
    const times = 'uid >= ? AND uid < ?';
    final range = StoreTodos.occurrenceRange(repeat.uid);
    _removed('Removed “${repeat.text}” and later ones', [
      store.rowsBefore('todo_repeats', ['uid'], 'uid = ?', [repeat.uid]),
      store.rowsBefore('todos', ['uid'], times, range),
      store.rowsBefore('todo_history', ['uid', 'day'], times, range),
    ]);
    store.endRepeat(repeat.uid, from, today);
    _startDay();
    _invalidateFirstDay();
    notifyListeners();
  }

  /// [repeat] from [from] on, as a new repeat by [rule] (from [start], when
  /// given); or, without one,
  /// no more after [from], whose to-do stays.
  void changeRepeat(
    Repeat repeat,
    DateTime from,
    String text,
    RepeatRule? rule, {
    DateTime? start,
    DateTime? until,
    int? time,
    bool birthday = false,
    int reminders = 0,
    String? location,
    ({String? value})? note,
  }) {
    if (text.trim().isEmpty) return;
    final value = normaliseNote(text.trim());
    from = dateOnly(from);
    // A new start ends the old rule there, if it's sooner.
    final first = dateOnly(start ?? from);
    final end = first.isBefore(from) ? first : from;
    final changed = store.transaction(() {
      final existing = store.openOccurrence(repeat.uid, from);
      final keptNote = note != null ? cleanNote(note.value) : existing?.note;
      final keptSubtasks = existing?.subtasks ?? repeat.subtasks;
      if (rule == null) {
        if (existing == null && repeat.on(from)) store.makeOccurrence(repeat, from);
        store.endRepeat(repeat.uid, DateTime(from.year, from.month, from.day + 1), today);
        if ((value, time, birthday, reminders, location) !=
            (repeat.text, repeat.time, repeat.birthday, repeat.reminders, repeat.location)) {
          store.renameRepeat(
            repeat.uid,
            value,
            from,
            today,
            time: time,
            birthday: birthday,
            reminders: reminders,
            location: location,
          );
        }
        final remaining = store.openOccurrence(repeat.uid, from);
        if (remaining != null && keptNote != remaining.note) {
          store.setTodoNote(TodoScope.month, remaining, keptNote, today, today: today);
        }
        return repeat.uid;
      } else {
        // Carried-over occurrences before today stay open; only occurrences
        // from today (or later) are handed over to the new repeat rule.
        final stopAt = end.isBefore(today) ? today : end;
        store.endRepeat(repeat.uid, stopAt, today);
        final added = store.addRepeat(
          value,
          rule,
          first.isBefore(today) ? today : first,
          until: until,
          time: time,
          birthday: birthday,
          reminders: reminders,
          location: location,
          subtasks: keptSubtasks,
        );
        if (from.isBefore(today)) {
          if (existing != null && note != null && keptNote != existing.note) {
            store.setTodoNote(TodoScope.month, existing, keptNote, today, today: today);
          }
        } else if (keptNote != null || keptSubtasks.any((child) => child.done || child.note != null)) {
          final occDay = _firstActiveOccurrence(added, added.start);
          if (occDay != null) {
            final occurrence = store.makeOccurrence(added, occDay);
            if (keptSubtasks.any((child) => child.done || child.note != null)) {
              store.setTodoSubtasks(TodoScope.month, occurrence, keptSubtasks, today, today: today);
            }
            if (keptNote != null) store.setTodoNote(TodoScope.month, occurrence, keptNote, today, today: today);
          }
        }
        return added.uid;
      }
    });
    _startDay();
    _quietReminders(_timesOf(changed));
    _invalidateFirstDay();
    notifyListeners();
  }
}

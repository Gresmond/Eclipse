part of 'todo_panel.dart';

/// A task in one of a day's lists.
typedef _Task = (TodoScope, TodoItem);

/// One thing further ahead than the week: a task, or the next time a
/// repeating task comes round, not made yet.
typedef _Later = ({TodoScope? scope, TodoItem? item, Repeat? repeat});

/// A day's lists sorted by day: the week card's [days] (that day and the
/// [WeekCard.span] after it), and [later] by date, only days with tasks.
class _Planned {
  _Planned(AppState state, DateTime day, {required bool past}) {
    final lists = {
      for (final scope in [TodoScope.today, TodoScope.tomorrow, TodoScope.week, TodoScope.month])
        scope: state.orderedTodos(scope, day: past ? day : null),
    };
    for (final item in lists[TodoScope.today]!) {
      days[0].add((TodoScope.today, item));
    }
    for (final item in lists[TodoScope.tomorrow]!) {
      days[1].add((TodoScope.tomorrow, item));
    }
    // Further ahead has a repeat only at its next time not yet passed, and
    // not at all while that's in the week; a later time made already waits.
    final kept = {
      for (final items in lists.values)
        for (final item in items) ?item.uid,
    };
    final coming = {
      if (!past)
        for (final repeat in state.repeats) repeat.uid: ?state.comingOccurrence(repeat, day, kept: kept),
    };
    bool waits(TodoItem item) => switch (state.repeatOf(item)) {
      final repeat? when !past => coming[repeat.uid] != item.repeatDay,
      _ => false,
    };
    final byDay = <String, List<_Later>>{};
    for (final scope in [TodoScope.week, TodoScope.month]) {
      for (final item in lists[scope]!) {
        final due = item.dueDate;
        if (due == null) {
          // Only a past day's lists still have tasks without a day.
          if (!item.done) undated.add((scope: scope, item: item, repeat: null));
          continue;
        }
        final i = daysBetween(day, due);
        if (i <= WeekCard.span) {
          days[i < 0 ? 0 : i].add((scope, item));
        } else if (!waits(item)) {
          (byDay[dateKey(due)] ??= []).add((scope: scope, item: item, repeat: null));
        }
      }
    }
    for (final repeat in state.repeats) {
      final next = coming[repeat.uid];
      if (next == null || daysBetween(day, next) <= WeekCard.span) continue;
      if (kept.contains('${repeat.uid}@${dateKey(next)}')) continue;
      (byDay[dateKey(next)] ??= []).add((scope: null, item: null, repeat: repeat));
    }
    final start = state.dayStartHour;
    later = [
      for (final key in byDay.keys.toList()..sort()) (DateTime.parse(key), _byTime(byDay[key]!, (l) => l.item, start)),
    ];
    for (var i = 0; i < days.length; i++) {
      days[i] = _byTime(days[i], (t) => t.$2, start);
    }
  }

  /// [tasks] with the open ones at a time first, earliest first, those in
  /// the small hours after a day starting at [startHour] last; the rest
  /// keep their order.
  static List<T> _byTime<T>(List<T> tasks, TodoItem? Function(T) item, int startHour) {
    int? time(T t) => switch (item(t)) {
      final i? when !i.done && i.dueTime != null => i.dueTime! + (afterMidnight(i.dueTime, startHour) ? 24 * 60 : 0),
      _ => null,
    };
    if (!tasks.any((t) => time(t) != null)) return tasks;
    final indexed = tasks.indexed.toList()
      ..sort((a, b) {
        final (x, y) = (time(a.$2), time(b.$2));
        if (x != null && y != null && x != y) return x.compareTo(y);
        if ((x == null) != (y == null)) return x == null ? 1 : -1;
        return a.$1.compareTo(b.$1);
      });
    return [for (final (_, t) in indexed) t];
  }

  final days = List.generate(WeekCard.span + 1, (_) => <_Task>[]);
  late final List<(DateTime, List<_Later>)> later;
  final undated = <_Later>[];
}

/// For a lazy task list: when search (or a reminder) opens one of its
/// tasks whose row isn't built yet, scrolls down through the list until
/// it is, when it lights itself and comes into view.
mixin _RevealsFound<T extends StatefulWidget> on State<T> {
  /// The list's scroll, from its [SmoothTaskScroll].
  ScrollController? _scroll;
  DateTime? _sought;

  /// Call in build with the uids the list holds.
  void _reveal(Iterable<String?> uids) {
    final found = AppScope.watch(context, (s) => s.found).found;
    if (found == null || found.at == _sought) return;
    final uid = found.target.split('#').first;
    if (!uids.contains(uid)) return;
    _sought = found.at;
    WidgetsBinding.instance.addPostFrameCallback((_) => _step(uid, 0));
  }

  void _step(String uid, int tries) {
    final scroll = _scroll;
    if (!mounted || scroll == null || !scroll.hasClients || SearchGlow.isBuilt(uid)) return;
    final position = scroll.position;
    // From the top, a screenful at a time, building each in turn.
    if (tries > 40 || position.viewportDimension <= 0 || (tries > 0 && position.pixels >= position.maxScrollExtent)) {
      return;
    }
    final next = tries == 0 ? 0.0 : position.pixels + position.viewportDimension * 0.8;
    position.jumpTo(next.clamp(position.minScrollExtent, position.maxScrollExtent));
    WidgetsBinding.instance.addPostFrameCallback((_) => _step(uid, tries + 1));
    WidgetsBinding.instance.scheduleFrame();
  }
}

/// Remembers the tasks a list has shown, so one added since fades in.
mixin _NewTasks<T extends StatefulWidget> on State<T> {
  Set<int>? _seen;
  String? _seenDay;

  /// Those of [ids] not shown before for [day].
  Set<int> _added(DateTime day, Iterable<int> ids) {
    final now = ids.toSet(), key = dateKey(day);
    final added = _seenDay == key ? now.difference(_seen ?? now) : const <int>{};
    _seen = now;
    _seenDay = key;
    return added;
  }
}

/// What [task] can be dragged into order among in its day's list: the
/// open tasks of its own list and group, due the same day and at no time.
/// Null for one that keeps its place.
Object? _orderKey(_Task task) {
  final (scope, item) = task;
  if (item.done || item.id < 0 || item.dueTime != null || item.birthday) return null;
  return (scope, todoGroup(item), item.dueDate);
}

/// A task as a day's list draws it: [arriving] from another day, or
/// [leaving] once removed.
typedef _Shown = ({_Task task, bool arriving, bool leaving});

/// The comings and goings of one day's lists, for a list state made per
/// day: a task come from another day (ticked from Tomorrow, or moved
/// here) shows unticked at the bottom of its day before it settles into
/// place; a newly added one fades in straight in its place (above any
/// ticked ones); and a removed one closes up where it was.
mixin _DayMotion<T extends StatefulWidget> on State<T> {
  /// Each day's tasks as last drawn, by its group.
  final _drawn = <String, List<int>>{};
  bool _started = false;
  final _arriving = <int>{};
  final _timers = <Timer>{};
  final _departing = <int, ({String group, int index, _Task task})>{};

  /// While a task is dragged among its day's others: the day's group and
  /// the order they're shown in. Each group's tasks as last given.
  ({String group, List<int> ids})? _ordering;
  final _given = <String, List<_Task>>{};

  @override
  void dispose() {
    for (final timer in _timers) {
      timer.cancel();
    }
    super.dispose();
  }

  void _after(VoidCallback done) {
    late final Timer timer;
    timer = Timer(Motion.morph, () {
      _timers.remove(timer);
      if (mounted) setState(done);
    });
    _timers.add(timer);
  }

  /// [tasks], [group]'s list in order, as it's drawn now; those in [fresh]
  /// were just added, not come from another day. Call once per group per
  /// build, after [_settle] for the build before.
  List<_Shown> _shown(String group, List<_Task> tasks, {Set<int> fresh = const {}}) {
    tasks = _given[group] = _inOrder(group, tasks);
    final ids = [for (final (_, item) in tasks) item.id];
    // Everything there when the list first shows is simply there.
    final before = _drawn[group] ?? (_started ? const <int>[] : ids);
    final added = ids.toSet().difference(before.toSet()).difference(fresh);
    if (added.isNotEmpty) {
      _arriving.addAll(added);
      _after(() => _arriving.removeAll(added));
    }
    final shown = <_Shown>[
      for (final task in tasks)
        if (!_arriving.contains(task.$2.id)) (task: task, arriving: false, leaving: false),
      for (final task in tasks)
        if (_arriving.contains(task.$2.id)) (task: task, arriving: true, leaving: false),
    ];
    for (final departure in _departing.values.where((d) => d.group == group)) {
      if (ids.contains(departure.task.$2.id)) continue;
      shown.insert(departure.index.clamp(0, shown.length), (task: departure.task, arriving: false, leaving: true));
    }
    _drawn[group] = [for (final s in shown) s.task.$2.id];
    return shown;
  }

  /// [tasks] with those being dragged into order as they're shown.
  List<_Task> _inOrder(String group, List<_Task> tasks) {
    final ordering = _ordering;
    if (ordering == null || ordering.group != group) return tasks;
    final byId = {for (final t in tasks) t.$2.id: t};
    final queue = [for (final id in ordering.ids) ?byId[id]];
    final moving = {for (final t in queue) t.$2.id};
    var next = 0;
    return [for (final t in tasks) moving.contains(t.$2.id) ? queue[next++] : t];
  }

  /// For [group]'s rows: its open tasks glide aside as one is dragged over
  /// them, and it's kept where it's let go.
  TaskOrder _order(String group) {
    final list = (this, group);
    void clear() {
      if (!mounted) return;
      if (_ordering?.group == group) setState(() => _ordering = null);
    }

    return TaskOrder._(
      list: list,
      canPlace: (drag, next) {
        final key = _orderKey((drag.scope, drag.item));
        return drag.list == list && drag.item.id != next.$2.id && key != null && key == _orderKey(next);
      },
      place: (drag, next, {required after}) {
        if (!mounted) return;
        final key = _orderKey((drag.scope, drag.item));
        final shown = [
          for (final t in _given[group] ?? const <_Task>[])
            if (_orderKey(t) == key) t.$2.id,
        ];
        final ids = [...shown]..remove(drag.item.id);
        final at = ids.indexOf(next.$2.id);
        if (at < 0) return;
        ids.insert(after ? at + 1 : at, drag.item.id);
        if (!listEquals(ids, shown)) setState(() => _ordering = (group: group, ids: ids));
      },
      keep: () {
        if (!mounted) return;
        final ordering = _ordering;
        if (ordering == null || ordering.group != group) return;
        final byId = {for (final t in _given[group] ?? const <_Task>[]) t.$2.id: t.$2};
        AppScope.read(context).orderTodos([for (final id in ordering.ids) ?byId[id]]);
        clear();
      },
      discard: clear,
    );
  }

  /// After a build: every group is now drawn, so later ones are new.
  void _settle() {
    _started = true;
    _rows.removeWhere((k, _) => !_seenRows.contains(k));
    _seenRows.clear();
  }

  /// Removes [task] from [group], closing it up.
  void _remove(String group, _Task task, VoidCallback remove) {
    final id = task.$2.id;
    if (_departing.containsKey(id)) return;
    _departing[id] = (group: group, index: (_drawn[group] ?? const []).indexOf(id), task: task);
    remove();
    _after(() => _departing.remove(id));
    setState(() {});
  }

  bool _hasDeparting(String group) => _departing.values.any((d) => d.group == group);

  /// Each row as last built, with what it was built from.
  final _rows = <Object, ({TodoItem? item, Object? from, Widget row})>{};
  final _seenRows = <Object>{};

  /// The row for [key], the last one's very widget while [item] has the same
  /// content and [from] (what else it's built from) is the same, so a
  /// change to one task rebuilds that task's row, not the whole list's.
  Widget _row(Object key, TodoItem? item, Object? from, Widget Function() build) {
    _seenRows.add(key);
    final last = _rows[key];
    if (last != null &&
        last.from == from &&
        (identical(last.item, item) || (last.item != null && item != null && last.item!.sameContent(item)))) {
      return last.row;
    }
    final row = build();
    _rows[key] = (item: item, from: from, row: row);
    return row;
  }
}

/// Adds [text] as a task due on [day], in the list it belongs to now.
void _addDue(
  AppState state,
  String text,
  DateTime day, {
  int? time,
  bool birthday = false,
  int reminders = 0,
  String? location,
  List<TodoSubtask> subtasks = const [],
  bool allowSmart = true,
}) {
  // Due later this week files under This week, anything after under This
  // month; both move into Tomorrow and Today as the day nears.
  final (scope, due) = scopeForDay(state.today, day);
  state.quickAddTodo(
    scope,
    text,
    dueDate: due,
    time: time,
    birthday: birthday,
    reminders: reminders,
    location: location,
    subtasks: subtasks,
    allowSmart: allowSmart,
  );
}

/// Adds [text] on [day] as [choice] says: a task, or a repeating one.
/// When [allowSmart] is true, any unset details are filled from natural
/// language parsing of [text], preserving explicit [choice] values (and [day]
/// when [keepDay] is true).
void _addChosen(
  AppState state,
  String text,
  DateTime day,
  _DayChoice choice, {
  bool allowSmart = false,
  bool keepDay = false,
}) {
  if (!allowSmart) {
    final (time, birthday, reminders, location) = (choice.time, choice.birthday, choice.reminders, choice.location);
    if (choice.repeat case final repeat?) {
      state.addRepeat(
        text,
        repeat.rule,
        day,
        until: repeat.until,
        time: time,
        birthday: birthday,
        reminders: reminders,
        location: location,
      );
    } else {
      _addDue(
        state,
        text,
        day,
        time: time,
        birthday: birthday,
        reminders: reminders,
        location: location,
        allowSmart: false,
      );
    }
    return;
  }

  final parsed = parseQuickTask(text, state.today, defaultDay: day, defaultTime: choice.time);
  final name = parsed.name;
  final targetDay = keepDay ? day : (parsed.day ?? day);
  final birthday = choice.birthday || parsed.birthday;
  final time = birthday ? null : (choice.time ?? parsed.minutes);
  final location = choice.location ?? parsed.location;
  final reminders = Reminder.allowed(choice.reminders | parsed.reminders, birthday: birthday, time: time);
  final rule = choice.repeat?.rule ?? parsed.repeat ?? (birthday ? const RepeatRule.yearly(1) : null);
  final until = choice.repeat != null ? choice.repeat!.until : (parsed.repeat != null ? parsed.until : null);
  final subtasks = parsed.count != null ? TodoSubtask.numberedBoxes(parsed.count!) : const <TodoSubtask>[];

  if (rule != null) {
    state.addRepeat(
      name,
      rule,
      targetDay,
      until: until,
      time: time,
      birthday: birthday,
      reminders: reminders,
      location: location,
      subtasks: subtasks,
    );
  } else {
    _addDue(
      state,
      name,
      targetDay,
      time: time,
      birthday: birthday,
      reminders: reminders,
      location: location,
      subtasks: subtasks,
      allowSmart: false,
    );
  }
}

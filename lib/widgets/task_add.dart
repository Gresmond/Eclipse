part of 'todo_panel.dart';

/// A new task from anywhere, for Ctrl+N: its name, day (today to start with)
/// and details in one dialog; saved, you stay where you were.
Future<void> addTaskAnywhere(BuildContext context) async {
  final state = AppScope.read(context);
  var name = '';
  var keepDay = false;
  final choice = await showAppDialog<_DayChoice>(
    context: context,
    builder: (_) => _DueDateDialog(
      first: state.today,
      birthdays: true,
      onName: (text, pickedDay) {
        name = text;
        keepDay = pickedDay;
      },
    ),
  );
  if (choice == null || !context.mounted) return;
  _addChosen(state, name, choice.day, choice, allowSmart: true, keepDay: keepDay);
}

/// The field at a card's foot for a new task on a day between [first] and
/// [last]. The calendar button picks the day, its time, how it repeats and,
/// with [birthdays], whether it's a birthday; Enter without a day asks for
/// one.
class _DatedAdd extends StatefulWidget {
  const _DatedAdd({required this.first, this.last, this.birthdays = false, required this.onAdd});

  final DateTime first;
  final DateTime? last;
  final bool birthdays;
  final void Function(String text, _DayChoice choice) onAdd;

  @override
  State<_DatedAdd> createState() => _DatedAddState();
}

class _DatedAddState extends State<_DatedAdd> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  _DayChoice? _choice;
  String _text = '';

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onText);
  }

  void _onText() {
    if (_controller.text == _text || !mounted) return;
    setState(() => _text = _controller.text);
  }

  @override
  void dispose() {
    _controller.removeListener(_onText);
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<_DayChoice?> _pick() async {
    final (choice, typing, selection) = (_choice, _focus.hasFocus, _controller.selection);
    final state = AppScope.read(context);
    QuickTask? parsed;
    if (choice == null && _controller.text.trim().isNotEmpty) {
      parsed = parseQuickTask(_controller.text, state.today, defaultDay: widget.first);
    }
    final preRepeat =
        choice?.repeat ?? (parsed?.repeat == null ? null : (rule: parsed!.repeat!, until: parsed.until));
    final preBirthday = choice?.birthday ?? (widget.birthdays && (parsed?.birthday ?? false));
    final picked = await _pickDayAndRepeat(
      context,
      first: widget.first,
      last: widget.last,
      selected: choice?.day ?? parsed?.day,
      repeat: preRepeat,
      time: choice?.time ?? (preBirthday ? null : parsed?.minutes),
      birthday: preBirthday,
      birthdays: widget.birthdays,
      reminders: choice?.reminders ?? parsed?.reminders ?? 0,
      location: choice?.location ?? parsed?.location,
    );
    if (!mounted) return null;
    final renamed = picked != null && parsed != null && parsed.name != _controller.text.trim();
    if (renamed) {
      _controller.text = parsed.name;
      _text = parsed.name;
    }
    // Cancelling clears all that was set up, back to the plain field.
    setState(() => _choice = picked);
    if (picked != null || typing) {
      final targetSelection = renamed ? TextSelection.collapsed(offset: _controller.text.length) : selection;
      _refocus(_focus, _controller, targetSelection);
    }
    return picked;
  }

  Future<void> _submit() async {
    if (_controller.text.trim().isEmpty) return;
    final state = AppScope.read(context);
    if (_choice == null) {
      final parsed = parseQuickTask(_controller.text, state.today, defaultDay: widget.first);
      final isBirthday = widget.birthdays && parsed.birthday;
      final rule = parsed.repeat ?? (isBirthday && parsed.day != null ? const RepeatRule.yearly(1) : null);
      final subtasks = parsed.count != null ? TodoSubtask.numberedBoxes(parsed.count!) : const <TodoSubtask>[];
      if (rule != null) {
        final effectiveTime = isBirthday ? null : parsed.minutes;
        state.addRepeat(
          parsed.name,
          rule,
          parsed.day ?? widget.first,
          until: parsed.repeat != null ? parsed.until : null,
          time: effectiveTime,
          birthday: isBirthday,
          location: parsed.location,
          reminders: Reminder.allowed(parsed.reminders, birthday: isBirthday, time: effectiveTime),
          subtasks: subtasks,
        );
        _controller.clear();
        _focus.requestFocus();
        return;
      }
      if (parsed.day case final day?) {
        final (scope, due) = scopeForDay(state.today, day);
        state.addTodo(
          scope,
          parsed.name,
          dueDate: due,
          time: parsed.minutes,
          location: parsed.location,
          reminders: parsed.reminders,
          subtasks: subtasks,
        );
        _controller.clear();
        _focus.requestFocus();
        return;
      }
    }
    final choice = _choice ?? await _pick();
    if (choice == null || !mounted) return;
    widget.onAdd(_controller.text, choice);
    setState(() => _choice = null);
    _controller.clear();
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.watch(context, (s) => s.today);
    final today = state.today;
    final choice = _choice, due = choice?.day;
    final preview = _text.trim().isEmpty
        ? null
        : _SmartAddPreview(
            parsed: _remainingPreviewTask(
              parseQuickTask(_text, today, defaultDay: choice?.day ?? widget.first, defaultTime: choice?.time),
              choice,
            ),
            today: today,
            raw: _text,
          );
    return Padding(
      padding: const EdgeInsets.only(top: 6, right: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Field(
            controller: _controller,
            focus: _focus,
            leading: _TaskAction(
              tooltip: due == null ? 'Pick a day' : 'Due ${dayAndMonth(due)}, click to change',
              icon: due == null ? Icons.calendar_today_rounded : Icons.event_available_rounded,
              onPressed: _pick,
            ),
            details: choice == null ? null : _ChosenDetails(choice: choice, today: today),
            onSubmitted: _submit,
          ),
          if (preview != null && preview.hasTags) preview,
        ],
      ),
    );
  }
}

/// "+ Add task" under a day, which opens into a field: Enter adds and keeps
/// it open for the next, Escape or clicking away closes it. The calendar
/// button picks the next one's day (this one to start), time and repeat,
/// as at the card's foot.
class _AddTask extends StatefulWidget {
  const _AddTask({required this.day, required this.today, this.past});

  final DateTime day, today;

  /// The past day whose lists it adds to; [day] is that day or the next.
  final DateTime? past;

  @override
  State<_AddTask> createState() => _AddTaskState();
}

class _AddTaskState extends State<_AddTask> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  bool _hover = false;
  _DayChoice? _choice;
  String _text = '';

  /// While the calendar is open, what it picked stays though the field is
  /// empty.
  bool _picking = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onText);
    _focus.addListener(() {
      setState(() {
        if (!_focus.hasFocus && !_picking && _controller.text.trim().isEmpty) _choice = null;
      });
    });
  }

  void _onText() {
    if (_controller.text == _text || !mounted) return;
    setState(() => _text = _controller.text);
  }

  @override
  void dispose() {
    _controller.removeListener(_onText);
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _submit(AppState state) {
    final text = _controller.text;
    if (text.trim().isEmpty) return _focus.requestFocus();
    if (widget.past case final past?) {
      final parsed = parseQuickTask(text, past, defaultDay: widget.day);
      final day = parsed.day ?? widget.day;
      final effectiveTime = parsed.birthday ? null : parsed.minutes;
      final rule = parsed.repeat ?? (parsed.birthday ? const RepeatRule.yearly(1) : null);
      final reminders = Reminder.allowed(parsed.reminders, birthday: parsed.birthday, time: effectiveTime);
      final subtasks = parsed.count != null ? TodoSubtask.numberedBoxes(parsed.count!) : const <TodoSubtask>[];
      if (rule != null) {
        final repeatStart = day.isBefore(state.today) ? state.today : day;
        state.addRepeat(
          parsed.name,
          rule,
          repeatStart,
          until: parsed.repeat != null ? parsed.until : null,
          time: effectiveTime,
          birthday: parsed.birthday,
          location: parsed.location,
          reminders: reminders,
          subtasks: subtasks,
        );
      } else if (parsed.day != null && day.isAfter(state.today)) {
        final (scope, due) = scopeForDay(state.today, day);
        state.addTodo(
          scope,
          parsed.name,
          dueDate: due,
          time: effectiveTime,
          birthday: parsed.birthday,
          location: parsed.location,
          reminders: reminders,
          subtasks: subtasks,
        );
      } else {
        state.addTodo(
          day == past ? TodoScope.today : TodoScope.tomorrow,
          parsed.name,
          day: past,
          time: effectiveTime,
          birthday: parsed.birthday,
          location: parsed.location,
          reminders: reminders,
          subtasks: subtasks,
        );
      }
    } else {
      switch (_choice) {
        case final choice?:
          _addChosen(state, text, choice.day, choice, allowSmart: true, keepDay: true);
        case null:
          _addDue(state, text, widget.day);
      }
      setState(() => _choice = null);
    }
    _controller.clear();
    _focus.requestFocus();
  }

  Future<void> _pick() async {
    setState(() => _picking = true);
    final (choice, selection, today) = (_choice, _controller.selection, widget.today);
    final state = AppScope.read(context);
    QuickTask? parsed;
    if (choice == null && _controller.text.trim().isNotEmpty) {
      parsed = parseQuickTask(_controller.text, widget.past ?? state.today, defaultDay: widget.day);
    }
    final preRepeat =
        choice?.repeat ?? (parsed?.repeat == null ? null : (rule: parsed!.repeat!, until: parsed.until));
    final preBirthday = choice?.birthday ?? (parsed?.birthday ?? false);
    final picked = await _pickDayAndRepeat(
      context,
      first: today,
      last: DateTime(today.year, today.month, today.day + WeekCard.span),
      selected: choice?.day ?? parsed?.day ?? widget.day,
      repeat: preRepeat,
      time: choice?.time ?? (preBirthday ? null : parsed?.minutes),
      birthday: preBirthday,
      birthdays: true,
      reminders: choice?.reminders ?? parsed?.reminders ?? 0,
      location: choice?.location ?? parsed?.location,
    );
    _picking = false;
    if (!mounted) return;
    final renamed = picked != null && parsed != null && parsed.name != _controller.text.trim();
    if (renamed) {
      _controller.text = parsed.name;
      _text = parsed.name;
    }
    setState(() => _choice = picked);
    final targetSelection = renamed ? TextSelection.collapsed(offset: _controller.text.length) : selection;
    _refocus(_focus, _controller, targetSelection);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final state = AppScope.watch(context, (s) => s.today);
    final choice = _choice;
    final moved = choice != null && choice.day != widget.day;
    // Its calendar only once it's been clicked, or while a day is picked.
    final timed = widget.past == null && (_focus.hasFocus || _picking || choice != null);
    final preview = _text.trim().isEmpty
        ? null
        : _SmartAddPreview(
            parsed: _remainingPreviewTask(
              parseQuickTask(
                _text,
                widget.past ?? state.today,
                defaultDay: choice?.day ?? widget.day,
                defaultTime: choice?.time,
              ),
              choice,
            ),
            today: widget.today,
            raw: _text,
          );
    return Padding(
      padding: const EdgeInsets.only(left: 18, top: 2, bottom: 2),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): () {
                _controller.clear();
                _focus.unfocus();
              },
            },
            // Tinted as a task is under the pointer, and while it's typed in.
            child: MouseRegion(
              cursor: SystemMouseCursors.text,
              onEnter: (_) => setState(() => _hover = true),
              onExit: (_) => setState(() => _hover = false),
              // Anywhere on the line puts the cursor in, as a text box, not a
              // button.
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: (_) => _focus.requestFocus(),
                child: HoverFill(
                  hover: _hover || _focus.hasFocus || _picking,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final width = constraints.maxWidth;
                        // A task's height, so the line sits a task's distance below the last.
                        return ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 43),
                          child: Row(
                            children: [
                              // Its buttons leave the cursor in the field; the + lines
                              // up with the tick boxes above.
                              TextFieldTapRegion(
                                child: SizedBox(
                                  width: 20,
                                  height: _TaskAction.size,
                                  child: OverflowBox(
                                    maxWidth: _TaskAction.size,
                                    child: _TaskAction(icon: Icons.add_rounded, onPressed: () => _submit(state)),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: TextField(
                                  controller: _controller,
                                  focusNode: _focus,
                                  textCapitalization: TextCapitalization.sentences,
                                  inputFormatters: const [NoteInputFormatter()],
                                  // As a task's name, so the line is a task's height.
                                  style: _taskInputStyle(p),
                                  cursorColor: p.accent,
                                  decoration: InputDecoration(
                                    isDense: true,
                                    border: InputBorder.none,
                                    hintText: 'Add task',
                                    hintStyle: _taskInputStyle(p).copyWith(color: p.inkMuted),
                                    contentPadding: EdgeInsets.zero,
                                  ),
                                  onSubmitted: (_) => _submit(state),
                                ),
                              ),
                              if (timed)
                                TextFieldTapRegion(
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (choice != null)
                                        ConstrainedBox(
                                          constraints: BoxConstraints(
                                            maxWidth: _detailsRoom(width - 32 - _TaskAction.size),
                                          ),
                                          child: _ChosenDetails(choice: choice, today: widget.today, showDay: moved),
                                        ),
                                      _TaskAction(
                                        tooltip: choice == null
                                            ? 'Pick a day'
                                            : 'Due ${dayAndMonth(choice.day)}, click to change',
                                        icon: choice == null
                                            ? Icons.calendar_today_rounded
                                            : Icons.event_available_rounded,
                                        onPressed: _pick,
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (preview != null && preview.hasTags) preview,
        ],
      ),
    );
  }
}

/// How wide a field's details may be when [width] is left beside its
/// buttons: the name gives way to them, keeping enough to read what's typed.
double _detailsRoom(double width) => (width - 120).clamp(0, double.infinity);

/// What's chosen for a new task, all of it on one line: its day, unless
/// [showDay] is off, its time, where it is and how it repeats. It shrinks
/// rather than cut any of them off when the field can't hold them.
class _ChosenDetails extends StatelessWidget {
  const _ChosenDetails({required this.choice, required this.today, this.showDay = true});

  final _DayChoice choice;
  final DateTime today;
  final bool showDay;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final note = TextStyle(fontFamily: Fonts.body, fontSize: 12, color: p.inkMuted);
    final (time, location, repeat) = (choice.time, choice.location, choice.repeat);
    Widget label(IconData icon, String text, Color color) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 12, color: color),
        const SizedBox(width: 4),
        Text(text, style: note.copyWith(color: color)),
      ],
    );
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          if (showDay) Text(dayAndMonth(choice.day, today: today), style: note),
          if (time != null) Text(clockLabel(time), style: _taskTimeStyle(p)),
          if (location != null) label(Icons.place_rounded, location, p.inkMuted),
          if (repeat != null)
            label(
              choice.birthday ? _birthdayIcon : Icons.repeat_rounded,
              choice.birthday ? 'Birthday' : _repeatLabel(repeat),
              p.accent,
            ),
        ],
      ),
    );
  }
}

/// A subtask's number, in the sleep schedule's semi-mono.
TextStyle _timeStyle(Palette p) => SleepName.timeStyle(p);

/// A task's time.
TextStyle _taskTimeStyle(Palette p) =>
    TextStyle(fontFamily: Fonts.taskTime, fontSize: 12, color: p.inkMuted, decoration: TextDecoration.none);

/// Both task-entry fields use the same typography as the tasks they create.
TextStyle _taskInputStyle(Palette p) => TextStyle(fontFamily: Fonts.body, fontSize: 15, height: 1.35, color: p.ink);

/// Masks out natural language preview tags already set in [choice], so the
/// live preview only shows additional details parsed from typed text.
QuickTask _remainingPreviewTask(QuickTask parsed, _DayChoice? choice) {
  if (choice == null) return parsed;
  final birthday = choice.birthday ? false : parsed.birthday;
  final effectiveBirthday = choice.birthday || parsed.birthday;
  final effectiveTime = effectiveBirthday ? null : (choice.time ?? parsed.minutes);
  return (
    name: parsed.name,
    day: null,
    minutes: (choice.birthday || choice.time != null) ? null : parsed.minutes,
    location: choice.location != null ? null : parsed.location,
    repeat: choice.repeat != null ? null : parsed.repeat,
    until: choice.repeat != null ? null : parsed.until,
    reminders: choice.reminders != 0
        ? 0
        : Reminder.allowed(parsed.reminders, birthday: effectiveBirthday, time: effectiveTime),
    birthday: birthday,
    count: parsed.count,
  );
}

/// Compact live Quick Add preview pill shown under an active task entry field
/// when natural language scheduling tags were recognized.
class _SmartAddPreview extends StatelessWidget {
  const _SmartAddPreview({required this.parsed, required this.today, this.raw});

  final QuickTask parsed;
  final DateTime today;
  final String? raw;

  bool get hasTags =>
      parsed.day != null ||
      parsed.minutes != null ||
      parsed.repeat != null ||
      parsed.location != null ||
      parsed.reminders != 0 ||
      parsed.birthday ||
      parsed.count != null;

  bool get _showCleanedTitle {
    if (raw == null) return false;
    final trimmed = raw!.trim();
    if (trimmed.isEmpty || parsed.name == trimmed) return false;
    return !trimmed.toLowerCase().startsWith(parsed.name.toLowerCase());
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final style = TextStyle(fontFamily: Fonts.body, fontSize: 12, color: p.inkMuted);
    Widget tag(IconData icon, String text, {Color? color}) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: p.empty.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color ?? p.inkMuted),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: color == null ? style : style.copyWith(color: color),
            ),
          ),
        ],
      ),
    );

    return Padding(
      padding: const EdgeInsets.only(top: 6, left: 4),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          if (_showCleanedTitle) tag(Icons.short_text_rounded, '“${parsed.name}”'),
          if (parsed.day case final d?) tag(Icons.event_rounded, dayAndMonth(d, today: today)),
          if (parsed.minutes case final m?) tag(Icons.schedule_rounded, clockLabel(m)),
          if (parsed.location case final loc?) tag(Icons.place_rounded, loc),
          if (parsed.birthday)
            tag(_birthdayIcon, 'Birthday', color: p.accent)
          else if (parsed.repeat case final rule?)
            tag(
              Icons.repeat_rounded,
              _repeatLabel((rule: rule, until: parsed.until)),
              color: p.accent,
            ),
          if (parsed.reminders != 0)
            tag(
              Icons.notifications_rounded,
              _NotifyRow._label(Reminder.of(parsed.reminders), parsed.birthday),
            ),
          if (parsed.count case final count?) tag(Icons.format_list_numbered_rounded, '$count boxes', color: p.accent),
        ],
      ),
    );
  }
}

/// A rounded field for a new task's name, as at the foot of a to-do card.
class _Field extends StatelessWidget {
  const _Field({
    required this.controller,
    required this.focus,
    required this.leading,
    this.details,
    required this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode focus;
  final Widget leading;
  final Widget? details;
  final VoidCallback onSubmitted;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListenableBuilder(
      listenable: focus,
      builder: (context, _) => Container(
        padding: const EdgeInsets.fromLTRB(11, 1, 5, 1),
        decoration: BoxDecoration(
          color: p.empty.withValues(alpha: focus.hasFocus ? 0.65 : 0.45),
          borderRadius: BorderRadius.circular(16),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) => Row(
            children: [
              // Its buttons leave the cursor in the field.
              TextFieldTapRegion(child: leading),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: controller,
                  focusNode: focus,
                  textCapitalization: TextCapitalization.sentences,
                  inputFormatters: const [NoteInputFormatter()],
                  style: _taskInputStyle(p),
                  cursorColor: p.accent,
                  decoration: InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    hintText: 'Add task',
                    hintStyle: _taskInputStyle(p).copyWith(color: p.inkMuted),
                    contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  ),
                  onSubmitted: (_) => onSubmitted(),
                ),
              ),
              // Its details keep to the end, the name taking the rest.
              if (details case final details?)
                TextFieldTapRegion(
                  child: Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: _detailsRoom(constraints.maxWidth - _TaskAction.size - 16)),
                      child: details,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A birthday's mark, in place of the repeat arrows in Further ahead.
const _birthdayIcon = Icons.cake_rounded;

/// A card's button that shows or hides something: lit while it shows.
class _ShowToggle extends StatelessWidget {
  const _ShowToggle({required this.icon, required this.what, required this.shown, required this.onPressed});

  final IconData icon;

  /// What it shows, as in "Show [what]".
  final String what;
  final bool shown;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => HeaderIconButton(
    tooltip: shown ? 'Hide $what' : 'Show $what',
    icon: icon,
    active: shown,
    onPressed: onPressed,
  );
}

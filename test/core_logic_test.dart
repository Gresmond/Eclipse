import 'dart:convert';
import 'dart:io';

import 'package:eclipse/app_state.dart';
import 'package:eclipse/data/backups.dart';
import 'package:eclipse/data/data_folder.dart';
import 'package:eclipse/data/journal_files.dart';
import 'package:eclipse/data/night_light.dart';
import 'package:eclipse/data/store.dart';
import 'package:eclipse/data/updates.dart';
import 'package:eclipse/models.dart';
import 'package:eclipse/theme/app_theme.dart';
import 'package:eclipse/theme/oklch.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

Store _testStore() => _fillTestStore(Store.memory());

Store _fillTestStore(Store store) {
  if (!store.isEmpty) return store;
  const names = [
    'Sort cards',
    'Label folders',
    'Check labels',
    'Sort stamps',
    'Review sample checklist',
    'File notes',
    'Sort sample cards, labels, folders, and spare supplies',
    'Sketch',
  ];
  for (final (i, name) in names.indexed) {
    final h = store.addHabit(2026, 10, name);
    store.setEntry('2026-10-01', h.id, i.isEven ? HabitStatus.done : HabitStatus.missed);
  }
  return store;
}

void main() {
  group('persistence', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('productivity_test'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('habits, notes, to-dos and journal survive a reopen', () async {
      final path = '${dir.path}/test.db';
      final day = DateTime(2026, 10, 23);

      var store = _fillTestStore(Store.open(path));
      var state = AppState(store, clock: () => day);
      final meditate = state.habits.firstWhere((h) => h.name == 'Sketch');
      state.selectStatus(day, meditate, HabitStatus.done);
      state.selectStatus(day, meditate, HabitStatus.missed);
      state.selectStatus(day, meditate, HabitStatus.other);
      state.setNote(day, meditate, 'Sick');
      state.addTodo(TodoScope.week, 'Book dentist', dueDate: DateTime(day.year, day.month, day.day + 5));
      await state.setJournal(day, 'A good day.');
      state.setTheme('Sunset');
      store.close();

      store = Store.open(path);
      state = AppState(store, clock: () => day);
      final again = state.habits.firstWhere((h) => h.name == 'Sketch');
      expect(state.habits, hasLength(8), reason: 'seed runs only once');
      expect(state.sleepHabits.map((h) => h.name), ['Rise Early', 'Unwind', 'Screen Curfew', 'Sleep Early']);
      expect(state.statusOf(day, again), HabitStatus.other);
      expect(state.noteOf(day, again), 'Sick');
      expect(state.statusOf(DateTime(2026, 10, 1), state.habits[1]), HabitStatus.missed);
      expect(state.todos[TodoScope.week]!.map((t) => t.text), ['Book dentist']);
      expect(state.journalOf(day), 'A good day.');
      expect(state.themeName, 'Sunset');
      store.close();
    });
  });

  group('themes', () {
    test('old theme names move to the new ones once', () {
      for (final (old, now) in [
        ('Main', 'Solar Eclipse'),
        ('Dark', 'Lunar Eclipse'),
        ('Eclipse', 'Lunar Eclipse'),
        ('Soft Pastel', 'Morning Pastel'),
        ('Sage & Sunset', 'Solar Eclipse'),
        ('Sunset', 'Sunrise'),
        ('Citrus', 'Solar Eclipse'),
        ('Pastel', 'Morning Pastel'),
      ]) {
        final store = _testStore()..setSetting('theme', old);
        expect(AppState(store).themeName, now, reason: old);
        // The new dark Sunset is kept once the names are current.
        store.setSetting('theme', 'Sunset');
        expect(AppState(store).themeName, 'Sunset');
        store.close();
      }
    });

    test('every theme has a partner of the other brightness', () {
      expect(palettes.map((p) => p.name), [
        'Solar Eclipse',
        'Lunar Eclipse',
        'Aurora Dawn',
        'Aurora Night',
        'Summer Solstice',
        'Winter Solstice',
        'Morning Pastel',
        'Evening Pastel',
        'Sunrise',
        'Sunset',
        'Orchard Dawn',
        'Orchard Dusk',
        'Pluto’s Heartbreak',
        'Pluto’s Revenge',
      ]);
      for (final p in palettes) {
        expect(partnerOf(p.name, dark: true).brightness, Brightness.dark);
        expect(partnerOf(p.name, dark: false).brightness, Brightness.light);
      }
      expect(partnerOf('Aurora Dawn', dark: true).name, 'Aurora Night');
      expect(partnerOf('Sunrise', dark: true).name, 'Sunset');
      expect(partnerOf('Evening Pastel', dark: false).name, 'Morning Pastel');
      expect(partnerOf('Orchard Dawn', dark: true).name, 'Orchard Dusk');
      expect(partnerOf('Pluto’s Heartbreak', dark: true).name, 'Pluto’s Revenge');
      expect(partnerOf('Pluto’s Revenge', dark: false).name, 'Pluto’s Heartbreak');
    });

    test('pastel status colours exchange their exact shades', () {
      for (final (p, lightness, chroma) in [(morningPastelPalette, 0.78, 0.095), (eveningPastelPalette, 0.76, 0.09)]) {
        expect(p.done, Oklch(lightness, chroma, 145).toColor());
        expect(p.other, Oklch(lightness + 0.06, chroma, 265).toColor());
      }
    });

    test('OKLCH round-trips, and keeps out-of-gamut colours in sRGB', () {
      for (final c in [const Color(0xFF3B66F5), const Color(0xFFE85372), const Color(0xFF808080)]) {
        final back = Oklch.of(c).toColor();
        expect(deltaE(c, back), lessThan(1e-4));
      }
      final clipped = Oklch.of(const Oklch(0.7, 0.4, 145).toColor());
      expect(clipped.l, closeTo(0.7, 0.002), reason: 'lightness is kept, chroma gives way');
      expect(clipped.h, closeTo(145, 2));
    });

    test('every theme meets contrast and status separation checks', () {
      for (final p in palettes) {
        final statuses = [p.done, p.missed, p.other];
        expect(contrast(p.ink, p.tile), greaterThanOrEqualTo(7), reason: '${p.name} text');
        expect(contrast(p.inkMuted, p.tile), greaterThanOrEqualTo(4.5), reason: '${p.name} muted text');
        expect(contrast(p.accent, p.tile), greaterThanOrEqualTo(4.5), reason: '${p.name} accent text');
        expect(contrast(p.onToday, p.today), greaterThanOrEqualTo(4.5), reason: "${p.name} today's number");
        for (final c in statuses) {
          expect(contrast(p.onAccent, c), greaterThanOrEqualTo(3), reason: '${p.name} marks on statuses');
        }
        // The requested exact pastel swap brings green and red closer under
        // red/green colour blindness; their check/cross marks also distinguish them.
        final pastel = p == morningPastelPalette || p == eveningPastelPalette;
        for (final type in ColourBlindness.values) {
          expect(
            deltaE(simulate(p.done, type), simulate(p.missed, type)),
            greaterThanOrEqualTo(pastel ? 0.05 : 0.08),
            reason: '${p.name} done vs missed, ${type.name}',
          );
        }
      }
    });

    test('follows night light, and a manual pick holds until it changes', () {
      final store = _testStore();
      var state = AppState(store)..setTheme('Morning Pastel');
      state.nightLightIs(true);
      expect(state.themeName, 'Evening Pastel');
      state.nightLightIs(true);
      state.setTheme('Sunrise');
      state.nightLightIs(true);
      expect(state.themeName, 'Sunrise', reason: 'held until night light changes');
      state.nightLightIs(false);
      expect(state.themeName, 'Sunrise');

      // A restart alone doesn't switch; a change while closed does.
      state = AppState(store)..nightLightIs(false);
      expect(state.themeName, 'Sunrise');
      state = AppState(store)..nightLightIs(true);
      expect(state.themeName, 'Sunset');

      state.setFollowNightLight(false);
      state.nightLightIs(false);
      expect(state.themeName, 'Sunset');
      state.setFollowNightLight(true);
      expect(state.themeName, 'Sunrise', reason: 'turning it on matches night light now');
      expect(AppState(store).followNightLight, isTrue);
      store.close();
    });

    test('reads night light from the hyprsunset socket', () async {
      final dir = Directory.systemTemp.createTempSync('night_light');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/.hyprsunset.sock';
      var temperature = '2371';
      final server = await ServerSocket.bind(InternetAddress(path, type: InternetAddressType.unix), 0);
      addTearDown(server.close);
      server.listen((client) {
        client.listen((request) {
          expect(utf8.decode(request), 'temperature');
          client
            ..write(temperature)
            ..close();
        });
      });

      final nightLight = NightLight(path);
      expect(await nightLight.isOn(), isTrue);
      temperature = '6000';
      expect(await nightLight.isOn(), isFalse);
      expect(await NightLight('${dir.path}/missing.sock').isOn(), isNull);
    });
  });

  group('journal files', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('productivity_journal'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('entries are Markdown files, and old ones are exported once', () async {
      final store = Store.open('${dir.path}/app.db');
      store.setJournal('2026-10-01', 'Written before files.');
      final files = JournalFiles(Directory('${dir.path}/Eclipse Journal'));
      final day = DateTime(2026, 10, 23);
      var state = AppState(store, journalFiles: files, clock: () => day);

      await state.flushFiles();
      final old = File('${dir.path}/Eclipse Journal/2026/2026-10-01.md');
      expect(old.readAsStringSync(), '# Thursday 1 October 2026\n\nWritten before files.\n');

      await state.setJournal(day, 'Line one\n\nLine two');
      final file = File('${dir.path}/Eclipse Journal/2026/2026-10-23.md');
      expect(file.readAsStringSync(), '# Friday 23 October 2026\n\nLine one\n\nLine two\n');
      expect(state.journalOf(day), 'Line one\n\nLine two');
      expect(store.journal('2026-10-23'), 'Line one\n\nLine two', reason: 'kept in the database for backups');

      // The files are a copy: edits to them aren't read back, and the
      // next save replaces them.
      file.writeAsStringSync('# Friday 23 October 2026\n\nEdited in a text editor\n');
      expect(state.journalOf(day), 'Line one\n\nLine two');

      // A deleted file stays deleted, but the entry is still there.
      old.deleteSync();
      state = AppState(store, journalFiles: files, clock: () => day);
      expect(old.existsSync(), isFalse);
      expect(state.journalOf(DateTime(2026, 10, 1)), 'Written before files.');

      await state.setJournal(day, '  ');
      expect(file.existsSync(), isFalse, reason: 'an emptied entry leaves no file');
      store.close();
    });

    test("files that can't be saved don't lose the entry, and say why", () async {
      final store = Store.open('${dir.path}/app.db');
      // A file where the year's folder should be: nothing can go in it.
      final blocked = File('${dir.path}/Eclipse Journal/2026')..createSync(recursive: true);
      final day = DateTime(2026, 10, 23);
      final state = AppState(
        store,
        journalFiles: JournalFiles(Directory('${dir.path}/Eclipse Journal')),
        clock: () => day,
      );

      await state.setJournal(day, 'Still kept');
      expect(state.journalOf(day), 'Still kept');
      expect(state.journalFileProblem, contains('couldn’t be saved'));

      blocked.deleteSync();
      await state.setJournal(day, 'Kept, and saved');
      expect(state.journalFileProblem, isNull);
      expect(File('${dir.path}/Eclipse Journal/2026/2026-10-23.md').readAsStringSync(), contains('Kept, and saved'));
      store.close();
    });

    test('restoring a backup brings the files in line with it', () async {
      final store = Store.open('${dir.path}/app.db');
      final files = JournalFiles(Directory('${dir.path}/Eclipse Journal'));
      final backups = Backups(Directory('${dir.path}/backups'));
      var now = DateTime(2026, 10, 22);
      final state = AppState(store, journalFiles: files, backups: backups, clock: () => now);
      await state.backedUp;
      await state.setJournal(now, 'The 22nd, as first written');

      now = DateTime(2026, 10, 23);
      state.checkDate(); // the 23rd's copy has the 22nd's entry
      await state.backedUp;
      await state.setJournal(DateTime(2026, 10, 22), 'The 22nd, rewritten');
      await state.setJournal(now, 'The 23rd');

      await state.restore(backups.list().firstWhere((b) => b.day == now));
      final the22nd = files.fileFor(DateTime(2026, 10, 22)).readAsStringSync();
      expect(the22nd, allOf(contains('The 22nd, as first written'), contains('The 22nd, rewritten')));
      expect(files.fileFor(now).readAsStringSync(), contains('The 23rd'), reason: 'a restore never removes writing');
      store.close();
    });
  });

  test('versions compare by number, across months and years', () {
    expect(isNewer('1.10.2', '1.10.1'), isTrue);
    expect(isNewer('1.11.1', '1.10.12'), isTrue);
    expect(isNewer('2.1.1', '1.12.9'), isTrue);
    expect(isNewer('1.10.1', '1.10.1'), isFalse);
    expect(isNewer('1.9.5', '1.10.1'), isFalse);
    expect(pubspecVersion('name: eclipse\nversion: 1.10.1+2\n'), '1.10.1');
  });

  group('updates', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('productivity_updates'));
    tearDown(() => dir.deleteSync(recursive: true));

    String git(List<String> args) {
      final r = Process.runSync('git', [
        '-C',
        dir.path,
        '-c',
        'user.name=Test',
        '-c',
        'user.email=test@example.com',
        ...args, //
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      return (r.stdout as String).trim();
    }

    test('offers newer commits from the folder the app was built from', () async {
      git(['init', '-q']);
      Directory('${dir.path}/linux').createSync();
      File('${dir.path}/linux/install.sh')
          .writeAsStringSync('echo "Building"\necho "Error: no space left" >&2\nexit 1\n');
      git(['add', '-A']);
      git(['commit', '-qm', 'First']);
      final built = git(['rev-parse', 'HEAD']);

      final app = Directory('${dir.path}/installed')..createSync();
      expect(
        GitUpdater.forExecutable('${app.path}/eclipse'),
        isNull,
        reason: 'no build-info: not installed by the script',
      );
      File('${app.path}/build-info').writeAsStringSync('repo=${dir.path}\ncommit=$built\n');
      final updater = GitUpdater.forExecutable('${app.path}/eclipse')!;

      await updater.check();
      expect(updater.status, UpdateStatus.none, reason: 'up to date');

      git(['commit', '-q', '--allow-empty', '-m', 'Second']);
      File('${dir.path}/pubspec.yaml').writeAsStringSync('name: eclipse\nversion: 1.10.2+3\n');
      git(['add', '-A']);
      git(['commit', '-qm', 'Add an update banner']);
      await updater.check();
      expect(updater.status, UpdateStatus.available);
      expect(updater.newCommits, 2);
      expect(updater.newVersion, '1.10.2');

      updater.dismiss();
      await updater.check();
      expect(updater.status, UpdateStatus.none, reason: 'Later hides it until there is something newer');
      git(['commit', '-q', '--allow-empty', '-m', 'Third']);
      await updater.check();
      expect(updater.status, UpdateStatus.available);

      await updater.update();
      expect(updater.status, UpdateStatus.failed);
      expect(updater.error, 'Error: no space left');
      await updater.check();
      expect(updater.status, UpdateStatus.failed, reason: 'the error stays until there is something new');
    });
  });

  test('the journal folders Eclipse named are renamed Eclipse Journals, with what was in them', () {
    final tmp = Directory.systemTemp.createTempSync('productivity_rename');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final home = Directory('${tmp.path}/home')..createSync();
    final docs = Directory('${tmp.path}/docs')..createSync();
    File('${docs.path}/Eclipse Journal/2026/2026-10-24.md').createSync(recursive: true);
    expect(DataFolder.load(home, docs).journal.path, path.join(docs.path, 'Eclipse Journals'));
    expect(File('${docs.path}/Eclipse Journals/2026/2026-10-24.md').existsSync(), isTrue);
    expect(Directory('${docs.path}/Eclipse Journal').existsSync(), isFalse);

    final chosen = Directory('${tmp.path}/Synced')..createSync();
    File('${home.path}/data-folder').writeAsStringSync(chosen.path);
    File('${chosen.path}/Journal/2026/2026-10-24.md').createSync(recursive: true);
    expect(DataFolder.load(home, docs).journal.path, path.join(chosen.path, 'Eclipse Journals'));
    expect(File('${chosen.path}/Eclipse Journals/2026/2026-10-24.md').existsSync(), isTrue);

    // A folder you picked yourself stays as it is.
    final picked = Directory('${tmp.path}/Mine/Eclipse Journal')..createSync(recursive: true);
    File('${home.path}/journal-folder').writeAsStringSync(picked.path);
    expect(DataFolder.load(home, docs).journal.path, picked.path);
  });

  test('choosing a journal folder moves the entries there, on this computer only', () async {
    final tmp = Directory.systemTemp.createTempSync('productivity_journal');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final home = Directory('${tmp.path}/home')..createSync();
    final docs = Directory('${tmp.path}/docs')..createSync();
    final data = DataFolder.load(home, docs);
    final old = data.journal;
    final state = AppState(
      Store.memory(),
      journalFiles: JournalFiles(old),
      dataFolder: data,
      clock: () => DateTime(2026, 10, 25),
    );
    await state.setJournal(DateTime(2026, 10, 23), 'Friday.');
    await state.setJournal(DateTime(2026, 10, 24), 'Saturday.');
    File('${old.path}/notes.txt').writeAsStringSync('mine');

    final chosen = Directory('${tmp.path}/Notes/Journal');
    await state.useJournalFolder(chosen);
    expect(File('${chosen.path}/2026/2026-10-23.md').readAsStringSync(), contains('Friday.'));
    expect(File('${old.path}/2026').existsSync(), isFalse, reason: 'moved, not copied');
    expect(File('${old.path}/notes.txt').readAsStringSync(), 'mine', reason: 'other files stay put');

    await state.setJournal(DateTime(2026, 10, 25), 'Sunday.');
    expect(File('${chosen.path}/2026/2026-10-25.md').existsSync(), isTrue);
    expect(DataFolder.load(home, docs).journal.path, chosen.path, reason: 'remembered for next time');
    expect(
      DataFolder.load(Directory('${tmp.path}/home2')..createSync(), docs).journal.path,
      old.path,
      reason: 'another computer keeps its own',
    );
  });

  group('carry-forward', () {
    test('unfinished to-dos roll into the new day, week and month', () {
      var now = DateTime(2026, 10, 23, 22); // Friday
      final state = AppState(_testStore(), clock: () => now);
      state.todos[TodoScope.today]!.toList().forEach((t) => state.removeTodo(TodoScope.today, t));

      state.addTodo(TodoScope.today, 'Unfinished');
      state.addTodo(TodoScope.today, 'Finished');
      state.toggleTodo(state.todos[TodoScope.today]!.last);
      state.addTodo(TodoScope.week, 'Weekly', dueDate: DateTime(2026, 12, 20));
      state.addTodo(TodoScope.month, 'Monthly', dueDate: DateTime(2026, 12, 30));

      now = DateTime(2026, 10, 24, 0, 1); // Saturday
      state.checkDate();
      expect(state.todos[TodoScope.today]!.map((t) => (t.text, t.carried)), [('Unfinished', 1)]);
      expect(state.todos[TodoScope.week]!.single.carried, 0, reason: 'same week');

      now = DateTime(2026, 10, 26); // Monday
      state.checkDate();
      expect(state.todos[TodoScope.today]!.single.carried, 2);
      expect(state.todos[TodoScope.week]!.map((t) => (t.text, t.carried)), [('Weekly', 1)]);
      expect(state.todos[TodoScope.month]!.single.carried, 0, reason: 'same month');

      now = DateTime(2026, 11, 2);
      state.checkDate();
      expect(state.todos[TodoScope.month]!.map((t) => (t.text, t.carried)), [('Monthly', 1)]);
    });

    test('a past day keeps its list as it stood, ticked and unticked', () {
      var now = DateTime(2026, 10, 22, 12); // Thursday
      final state = AppState(_testStore(), clock: () => now);
      state.todos[TodoScope.today]!.toList().forEach((t) => state.removeTodo(TodoScope.today, t));
      state.addTodo(TodoScope.today, 'collect prescription');
      state.addTodo(TodoScope.today, 'Finished');
      state.toggleTodo(state.todos[TodoScope.today]!.last);
      expect(state.todos[TodoScope.today]!.first.text, 'Collect prescription', reason: 'capitalised');

      now = DateTime(2026, 10, 24, 9); // Saturday: carried twice
      state.checkDate();
      state.toggleTodo(state.todos[TodoScope.today]!.single);

      String list(DateTime day) =>
          state.todosOn(TodoScope.today, day).map((t) => '${t.text}${t.done ? ' ✓' : ''}').join(', ');
      expect(list(DateTime(2026, 10, 22)), 'Collect prescription, Finished ✓');
      expect(list(DateTime(2026, 10, 23)), 'Collect prescription', reason: 'carried through, still open then');
      expect(list(DateTime(2026, 10, 24)), 'Collect prescription ✓');
      expect(state.todos[TodoScope.today]!.single.since, DateTime(2026, 10, 22));
    });

    test('nothing vanishes when the clock goes back over midnight', () {
      var now = DateTime(2026, 10, 24, 0, 30); // flew in from further east
      final state = AppState(_testStore(), clock: () => now);
      state.todos[TodoScope.today]!.toList().forEach((t) => state.removeTodo(TodoScope.today, t));
      state.addTodo(TodoScope.today, 'Unpack');

      now = DateTime(2026, 10, 23, 23); // landed, an hour and a half behind
      state.checkDate();
      expect(state.today, DateTime(2026, 10, 23));
      expect(state.todos[TodoScope.today]!.map((t) => (t.text, t.carried)), [('Unpack', 0)]);

      now = DateTime(2026, 10, 24, 0, 1);
      state.checkDate();
      expect(state.todos[TodoScope.today]!.map((t) => (t.text, t.carried)), [('Unpack', 1)]);
    });

    test('unfinished to-dos in tomorrow roll into today on the new day', () {
      var now = DateTime(2026, 10, 23, 20); // Friday
      final state = AppState(_testStore(), clock: () => now);
      state.todos[TodoScope.today]!.toList().forEach((t) => state.removeTodo(TodoScope.today, t));
      state.todos[TodoScope.tomorrow]!.toList().forEach((t) => state.removeTodo(TodoScope.tomorrow, t));

      state.addTodo(TodoScope.today, 'Today task');
      state.addTodo(TodoScope.tomorrow, 'Call doctor tomorrow');
      state.addTodo(TodoScope.tomorrow, 'Done tomorrow early');
      state.toggleTodo(state.todos[TodoScope.tomorrow]!.last);

      expect(state.todos[TodoScope.tomorrow]!.map((t) => t.text), ['Call doctor tomorrow']);
      expect(state.todos[TodoScope.today]!.last.done, isTrue);

      now = DateTime(2026, 10, 24, 0, 1); // Saturday
      state.checkDate();

      expect(state.todos[TodoScope.today]!.map((t) => (t.text, t.carried)), [
        ('Today task', 1),
        ('Call doctor tomorrow', 0),
      ]);
      expect(state.todos[TodoScope.tomorrow]!, isEmpty);
    });
  });

  group('day start', () {
    test('a day can run on past midnight', () {
      expect(dayOf(DateTime(2026, 10, 24, 1, 30), 4), DateTime(2026, 10, 23));
      expect(dayOf(DateTime(2026, 10, 24, 4), 4), DateTime(2026, 10, 24));
      expect(dayOf(DateTime(2026, 10, 24, 1, 30), 0), DateTime(2026, 10, 24));
      expect(dayOf(DateTime(2026, 11, 1, 2), 3), DateTime(2026, 10, 31), reason: 'across a month');
      expect(nextDayStart(DateTime(2026, 10, 24, 1, 30), 4), DateTime(2026, 10, 24, 4));
      expect(nextDayStart(DateTime(2026, 10, 24, 22), 4), DateTime(2026, 10, 25, 4));
      expect(nextDayStart(DateTime(2026, 10, 24, 22), 0), DateTime(2026, 10, 25));
    });

    test('late-night ticks count for the day before', () {
      final store = _testStore();
      var now = DateTime(2026, 10, 23, 23); // Friday night
      var state = AppState(store, clock: () => now);
      state.setDayStartHour(4);
      state.todos[TodoScope.today]!.toList().forEach((t) => state.removeTodo(TodoScope.today, t));
      state.addTodo(TodoScope.today, 'Unfinished');

      now = DateTime(2026, 10, 24, 1, 30);
      state.checkDate();
      expect(state.today, DateTime(2026, 10, 23));
      expect(state.lateNight, isTrue);
      final journal = state.sleepHabits.firstWhere((h) => h.name == 'Unwind');
      state.selectStatus(state.today, journal, HabitStatus.done);
      expect(state.statusOf(DateTime(2026, 10, 23), journal), HabitStatus.done);
      expect(state.todos[TodoScope.today]!.single.carried, 0, reason: 'still Friday');

      now = DateTime(2026, 10, 24, 4, 0, 1);
      state.checkDate();
      expect(state.today, DateTime(2026, 10, 24));
      expect(state.lateNight, isFalse);
      expect(state.todos[TodoScope.today]!.single.carried, 1);

      state = AppState(store, clock: () => now);
      expect(state.dayStartHour, 4, reason: 'remembered');
    });

    test('changing it after midnight moves today back, losing nothing', () {
      var now = DateTime(2026, 10, 24, 1); // Saturday, 1am, days start at midnight
      final state = AppState(_testStore(), clock: () => now);
      state.todos[TodoScope.today]!.toList().forEach((t) => state.removeTodo(TodoScope.today, t));
      state.addTodo(TodoScope.today, 'Added just after midnight');

      state.setDayStartHour(4);
      expect(state.today, DateTime(2026, 10, 23));
      expect(state.todos[TodoScope.today]!.map((t) => t.text), ['Added just after midnight']);

      state.setDayStartHour(0);
      expect(state.today, DateTime(2026, 10, 24));
      expect(state.lateNight, isFalse);
    });
  });

  group('streaks', () {
    // Daylight saving starts on 4 October 2026 in south-east Australia, making
    // it 23 hours long. Run with TZ=Australia/Sydney to check stepping over it.
    test('step by calendar day over a clock change', () {
      final state = AppState(_testStore(), clock: () => DateTime(2026, 10, 6));
      final h = state.habits.first;
      for (final d in [3, 4, 6]) {
        state.selectStatus(DateTime(2026, 10, d), h, HabitStatus.done);
      }
      expect(state.currentStreak(h), 1, reason: 'the blank 5th breaks it');
      expect(state.bestStreak(h), 2);
    });

    test('a blank or missed weekend is always excused as a rest day', () {
      final store = _testStore();
      var state = AppState(store, clock: () => DateTime(2026, 10, 27)); // Tuesday
      final h = state.habits.first;
      for (final d in [22, 23, 26, 27]) {
        state.selectStatus(DateTime(2026, 10, d), h, HabitStatus.done); // Thu, Fri, then Mon, Tue
      }
      expect(state.isRestDay(DateTime(2026, 10, 24)), isTrue);
      expect(state.isRestDay(DateTime(2026, 10, 23)), isFalse);
      expect(state.currentStreak(h), 4, reason: 'Saturday and Sunday neither break nor add');
      expect(state.bestStreak(h), 4);

      state.selectStatus(DateTime(2026, 10, 25), h, HabitStatus.done);
      expect(state.currentStreak(h), 5, reason: 'a ritual done on a rest day still counts');
      state.selectStatus(DateTime(2026, 10, 25), h, HabitStatus.missed);
      expect(state.currentStreak(h), 4, reason: 'marked not done on a rest day, it neither breaks nor adds');
    });
  });

  group('per-month rituals', () {
    test('a new month copies the last one, and edits stay in their month', () {
      var now = DateTime(2026, 10, 31);
      final state = AppState(_testStore(), clock: () => now);

      // Future months preview the latest list without saving it.
      expect(state.habitsFor(2026, 12), hasLength(8));
      state.addHabit(2026, 10, 'Stretch');
      expect(state.habitsFor(2026, 12), hasLength(9));

      now = DateTime(2026, 11, 1);
      state.checkDate();
      final nov = state.habitsFor(2026, 11);
      expect(nov.map((h) => h.name), state.habitsFor(2026, 10).map((h) => h.name));
      expect(state.habits, same(nov));

      state.renameHabit(2026, 11, nov.first, 'Tidy room');
      state.removeHabit(2026, 11, nov.last);
      state.reorderHabit(2026, 11, 0, 2); // move first to third place
      expect(nov.take(3).map((h) => h.name), ['Label folders', 'Check labels', 'Tidy room']);
      expect(nov, hasLength(8));

      final oct = state.store.monthHabits(2026, 10);
      expect(oct.first.name, 'Sort cards');
      expect(oct, hasLength(9));

      // Same ritual id across months keeps streaks going.
      final getUp = oct.first;
      state.selectStatus(DateTime(2026, 10, 31), getUp, HabitStatus.done);
      state.selectStatus(DateTime(2026, 11, 1), nov[2], HabitStatus.done);
      expect(state.currentStreak(nov[2]), 2);
    });
  });

  test('sleep times belong to their month, and a new month starts with the last', () {
    final state = AppState(_testStore(), clock: () => DateTime(2026, 10, 24));
    int? time(int month) => state.sleepHabitsFor(2026, month).first.minutes;
    expect(time(10), 8 * 60 + 30);

    state.setSleepTime(2026, 10, state.sleepHabitsFor(2026, 10).first, 8 * 60);
    expect(time(10), 8 * 60);
    expect(time(9), 8 * 60 + 30, reason: 'earlier months keep theirs');
    expect(time(11), 8 * 60, reason: 'a new month copies the last');

    state.setSleepTime(2026, 9, state.sleepHabitsFor(2026, 9).first, null);
    expect(time(9), isNull, reason: 'cleared shows just the name');
    expect(time(10), 8 * 60, reason: 'a change stays in its month');

    state.setSleepTime(2026, 8, state.sleepHabitsFor(2026, 8).first, 7 * 60 + 45);
    expect(time(9), isNull);
    expect(time(10), 8 * 60);
    expect(state.sleepHabitsFor(2026, 10)[1].minutes, 21 * 60, reason: 'others untouched');
  });

  test('times are read from notes written before times were picked', () {
    expect(parseClock('Awaken at 8:30 am'), 8 * 60 + 30);
    expect(parseClock('Complete daily tasks, journal, shower, brush teeth, and meditate at 9 pm'), 21 * 60);
    expect(parseClock('Lights out by 11'), isNull);
    expect(parseClock('12 am'), 0);
    expect(parseClock('12:15 PM'), 12 * 60 + 15);
    expect(parseClock('22:00'), 22 * 60);
    expect(parseClock(''), isNull);
    expect(clockLabel(8 * 60 + 30), '8:30 am');
    expect(clockLabel(21 * 60), '9:00 pm');
    expect(clockLabel(0), '12:00 am');
    expect(clockLabel(12 * 60 + 5), '12:05 pm');

    final store = Store.memory();
    final state = AppState(store, clock: () => DateTime(2026, 10, 24));
    store.setSleepNote(2026, 10, SleepItem.unwind, 'Wind down at 9:15 pm');
    expect(state.sleepHabitsFor(2026, 10)[1].minutes, 21 * 60 + 15);
  });

  group('ritual notes', () {
    test("a note belongs to its month: copied into a new one, then edited apart", () {
      final dir = Directory.systemTemp.createTempSync('productivity_notes');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/app.db';
      var now = DateTime(2026, 10, 31);
      var state = AppState(_fillTestStore(Store.open(path)), clock: () => now);
      final read = state.habits.firstWhere((h) => h.name == 'Sketch');
      state.setHabitNote(2026, 10, read, '  20 pages before bed ');
      expect(state.habits.firstWhere((h) => h.name == 'Sketch').description, '20 pages before bed');

      now = DateTime(2026, 11, 1);
      state.checkDate();
      final nov = state.habits.firstWhere((h) => h.name == 'Sketch');
      expect(nov.description, '20 pages before bed', reason: 'a new month copies the one before');

      state.setHabitNote(2026, 11, nov, '30 pages');
      expect(state.habitsFor(2026, 10).firstWhere((h) => h.name == 'Sketch').description, '20 pages before bed');
      state.store.close();

      state = AppState(Store.open(path), clock: () => now);
      expect(state.habits.firstWhere((h) => h.name == 'Sketch').description, '30 pages');
      expect(state.habitsFor(2026, 10).firstWhere((h) => h.name == 'Sketch').description, '20 pages before bed');
      state.setHabitNote(2026, 11, state.habits.firstWhere((h) => h.name == 'Sketch'), '  ');
      expect(state.habits.firstWhere((h) => h.name == 'Sketch').description, isNull, reason: 'blank removes it');
      state.store.close();
    });
  });

  group('preview months', () {
    test('months before the first list are saved only when ticked or edited', () {
      final state = AppState(_testStore(), clock: () => DateTime(2026, 10, 23));

      // Browsing back a year shows October's rituals but saves nothing.
      final preview = state.habitsFor(2025, 10);
      expect(preview, hasLength(8));
      expect(state.isPreviewMonth(2025, 10), isTrue);
      expect(state.store.monthHabits(2025, 10), isEmpty);

      // Ticking a ritual saves the month.
      state.selectStatus(DateTime(2025, 10, 5), preview.first, HabitStatus.done);
      expect(state.store.monthHabits(2025, 10), hasLength(8));
      expect(state.isPreviewMonth(2025, 10), isFalse);
      expect(state.statusOf(DateTime(2025, 10, 5), state.habitsFor(2025, 10).first), HabitStatus.done);

      // Editing (with a habit from the preview list) saves it too, and
      // leaves the months it was copied from alone.
      final sep = state.habitsFor(2026, 9);
      expect(state.isPreviewMonth(2026, 9), isFalse, reason: 'between first list and today');
      final aug = state.habitsFor(2025, 8);
      expect(state.isPreviewMonth(2025, 8), isTrue);
      state.renameHabit(2025, 8, aug.first, 'Get up at 9');
      expect(state.store.monthHabits(2025, 8).first.name, 'Get up at 9');
      expect(state.habitsFor(2025, 8).first.name, 'Get up at 9');
      expect(sep.first.name, 'Sort cards');
    });

    test('adding a ritual works in a database with no lists at all', () {
      final store = _testStore();
      final state = AppState(store, clock: () => DateTime(2026, 10, 23));
      for (final h in state.habits.toList()) {
        state.removeHabit(2026, 10, h);
      }
      expect(state.habitsFor(2026, 11), isEmpty);
      state.addHabit(2026, 10, 'Stretch');
      expect(state.habits.map((h) => h.name), ['Stretch']);
    });
  });

  group('backups', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('productivity_backups'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('one copy a day, the newest 30 kept', () async {
      final backups = Backups(Directory('${dir.path}/backups'));
      var now = DateTime(2026, 10, 23);
      final state = AppState(_fillTestStore(Store.open('${dir.path}/app.db')), backups: backups, clock: () => now);
      await state.backedUp;
      expect(backups.list().map((b) => b.day), [DateTime(2026, 10, 23)]);

      state.checkDate(); // same day: nothing new
      await state.backedUp;
      expect(backups.list(), hasLength(1));

      for (var i = 1; i <= 40; i++) {
        now = DateTime(2026, 10, 23 + i); // crosses into November and over the clock change
        state.checkDate();
      }
      await state.backedUp;
      final days = backups.list().map((b) => b.day!).toList();
      expect(days, hasLength(30));
      expect(days.first, DateTime(2026, 12, 2));
      expect(days.last, DateTime(2026, 11, 3));
      state.store.close();
    });

    test('restore brings back old data and can itself be undone', () async {
      final backups = Backups(Directory('${dir.path}/backups'));
      var now = DateTime(2026, 10, 23);
      final state = AppState(_fillTestStore(Store.open('${dir.path}/app.db')), backups: backups, clock: () => now);
      await state.backedUp;
      final weights = state.habits.firstWhere((h) => h.name == 'File notes');
      state.selectStatus(now, weights, HabitStatus.done); // after the 23rd's copy was taken
      state.setTheme('Sunset');

      now = DateTime(2026, 10, 24);
      state.checkDate(); // the 24th's copy has File notes done
      await state.backedUp;
      state.selectStatus(DateTime(2026, 10, 23), weights, HabitStatus.missed);
      state.addTodo(TodoScope.today, 'After the backup');

      final oct24 = backups.list().firstWhere((b) => b.day == DateTime(2026, 10, 24));
      await state.restore(oct24);
      expect(state.statusOf(DateTime(2026, 10, 23), weights), HabitStatus.done);
      expect(state.todos[TodoScope.today]!.map((t) => t.text), isNot(contains('After the backup')));
      expect(state.themeName, 'Sunset');

      final before = backups.list().first;
      expect(before.isBeforeRestore, isTrue);
      await state.restore(before); // undo
      expect(state.statusOf(DateTime(2026, 10, 23), weights), HabitStatus.missed);
      expect(state.todos[TodoScope.today]!.map((t) => t.text), contains('After the backup'));

      // Undoing again swaps back: the before-restore copy is never lost.
      await state.restore(backups.list().first);
      expect(state.statusOf(DateTime(2026, 10, 23), weights), HabitStatus.done);
      state.store.close();
    });

    test('a damaged copy is refused and changes nothing', () async {
      final backups = Backups(Directory('${dir.path}/backups'));
      final day = DateTime(2026, 10, 23);
      final state = AppState(_fillTestStore(Store.open('${dir.path}/app.db')), backups: backups, clock: () => day);
      await state.backedUp;
      final copy = backups.list().single;
      copy.file.writeAsStringSync('not a database');
      final weights = state.habits.firstWhere((h) => h.name == 'File notes');
      state.selectStatus(day, weights, HabitStatus.done);

      await expectLater(state.restore(copy), throwsA(anything));
      expect(state.statusOf(day, weights), HabitStatus.done);
      expect(state.store.monthHabits(2026, 10), hasLength(8));
      state.store.close();
    });
  });
}

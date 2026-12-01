import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:pamnot/data/store.dart';
import 'package:pamnot/features/overdue/overdue_notice.dart';
import 'package:pamnot/features/sharing/assignment.dart';
import 'package:pamnot/features/sharing/share_models.dart';
import 'package:pamnot/l10n/strings.dart';
import 'package:pamnot/models/settings.dart';
import 'package:pamnot/models/task.dart';
import 'package:pamnot/services/reminder_scheduler.dart';
import 'package:pamnot/state/app_controller.dart';

import '../support/overdue_harness.dart';

/// A directory where the lists in [owners] are shared, each with its owner.
class _Directory implements ShareDirectory {
  _Directory(this.me, [Map<String, String>? owners]) : owners = {...?owners};

  @override
  String me;
  final Map<String, String> owners;

  @override
  ShareInfo? infoFor(String listId) => owners.containsKey(listId)
      ? ShareInfo(listId: listId, isOwner: owners[listId] == me, participants: const [])
      : null;

  @override
  bool isShared(String listId) => owners.containsKey(listId);

  @override
  String ownerOf(String listId) => owners[listId] ?? me;
}

/// Records what [showNow] shows.
class _ShowScheduler extends NoopScheduler {
  final List<(String, String)> shown = [];

  @override
  Future<void> showNow(String title, String body) async => shown.add((title, body));
}

const shared = 'shared:_o:work';

String settingsJson(AppSettings s) => jsonEncode(s.toJson());

TaskItem task(
  String id, {
  String list = shared,
  String? assignee,
  String? by,
  String? creator,
  bool done = false,
  String? completedBy,
}) => TaskItem(
  id: id,
  title: 'T$id',
  createdAt: DateTime(2026),
  listId: list,
  assigneeId: assignee,
  assignedBy: by,
  createdBy: creator,
  done: done,
  completedBy: completedBy,
);

void main() {
  setUpAll(() => initializeDateFormatting());

  group('SharedTaskPolicy.alertsHere', () {
    test('paylaşılmayan listede alertsHere her zaman true', () {
      final p = SharedTaskPolicy()..directory = _Directory('_me', {shared: '_o'});
      expect(p.alertsHere(task('a', list: 'work', assignee: '_b', creator: '_c')), isTrue);
      expect(p.alertsHere(task('b', list: 'work')), isTrue);
      // Without a directory it is LocalTaskPolicy.
      expect(SharedTaskPolicy().alertsHere(task('c', assignee: '_b')), isTrue);
    });

    test('paylaşılan liste: atanan ben → true; atanan başkası → false (kuran ben olsam da)', () {
      final p = SharedTaskPolicy()..directory = _Directory('_me', {shared: '_o'});
      expect(p.me, '_me');
      expect(p.alertsHere(task('a', assignee: '_me', creator: '_b')), isTrue);
      expect(p.alertsHere(task('b', assignee: '_b', creator: '_me')), isFalse);
    });

    test('paylaşılan liste, atama yok: kuran ben → true; kuran başkası → false; createdBy boş → yalnız liste sahibinde true', () {
      final mine = SharedTaskPolicy()..directory = _Directory('_me', {shared: '_o'});
      expect(mine.alertsHere(task('a', creator: '_me')), isTrue);
      expect(mine.alertsHere(task('b', creator: '_b')), isFalse);
      expect(mine.alertsHere(task('c')), isFalse);
      final owner = SharedTaskPolicy()..directory = _Directory('_o', {shared: '_o'});
      expect(owner.alertsHere(task('c')), isTrue);
    });

    test('me bilinmiyorken paylaşılan listede false', () {
      final p = SharedTaskPolicy()..directory = _Directory('', {shared: '_o'});
      expect(p.alertsHere(task('a')), isFalse);
      expect(p.alertsHere(task('b', assignee: '', creator: '')), isFalse);
      expect(p.alertsHere(task('c', list: 'work')), isTrue);
    });
  });

  group('uyarılar', () {
    final h = OverdueHarness();
    setUp(() => h.now = DateTime(2026, 11, 27, 9));
    tearDown(h.disposeAll);

    test(
      'RF5: son uyarı (overdueAlerts) paylaşılan listede yalnız atananın, atama yoksa kuranın cihazında üretilir',
      () async {
        final dir = _Directory('_me');
        final c = await h.boot(policy: SharedTaskPolicy()..directory = dir);
        // upsertTask keeps a task only in a list the controller knows.
        final list = c.addList('İş');
        dir.owners[list.id] = '_o';
        final due = DateTime(2026, 11, 27, 14);
        TaskItem put(String title, {String? assignee, String? creator}) {
          final t = c.draftTask().copyWith(
            title: title,
            due: () => due,
            listId: list.id,
            assigneeId: () => assignee,
            createdBy: () => creator,
          );
          c.upsertTask(t);
          return t;
        }

        final toMe = put('Bana', assignee: '_me', creator: '_b');
        put('Başkasına', assignee: '_b', creator: '_me');
        final myOwn = put('Benim', creator: '_me');
        put('Onun', creator: '_b');
        put('Sahibin');
        expect(overdueAlerts(c).map((a) => a.key).toSet(), {'o:${toMe.id}', 'o:${myOwn.id}'});

        dir.me = '_o';
        expect(overdueAlerts(c).map((a) => a.title), [S.tr.overdueTitle('Sahibin')]);
      },
    );

    test(
      'RF5: atama başkasına geçince benim cihazımdaki "t:" ve "o:" uyarıları bir sonraki syncAlerts\'te kalkar',
      () async {
        final scheduler = NoopScheduler();
        final dir = _Directory('_me');
        final settings = AppSettings(language: AppLanguage.tr, seeded: true);
        final c = AppController(
          store: MemoryStore({'settings': settingsJson(settings)}),
          scheduler: scheduler,
          clock: () => h.now,
          saveDelay: const Duration(hours: 1),
          policy: SharedTaskPolicy()..directory = dir,
          alertProviders: const [overdueAlerts],
        );
        addTearDown(c.dispose);
        await c.load();
        final list = c.addList('İş');
        dir.owners[list.id] = '_o';
        final t = c.draftTask().copyWith(
          title: 'Rapor',
          due: () => DateTime(2026, 11, 27, 14),
          remindAt: () => DateTime(2026, 11, 27, 13),
          listId: list.id,
          assigneeId: () => '_me',
          createdBy: () => '_me',
        );
        c.upsertTask(t);
        await c.syncAlerts();
        expect(scheduler.synced.last.map((a) => a.key).toSet(), {'t:${t.id}', 'o:${t.id}'});

        c.upsertTask(withAssignee(c.tasks.firstWhere((x) => x.id == t.id), '_b', '_me'));
        await c.syncAlerts();
        expect(scheduler.synced.last.where((a) => a.key.endsWith(t.id)), isEmpty);
      },
    );
  });

  group('assignmentNotes', () {
    test('assignmentNotes: bana atandı → assignedToMe; kendime atadım → yok; zaten bana atanmıştı → yok', () {
      final notes = assignmentNotes(
        before: [
          task('1'),
          task('2'),
          task('3', assignee: '_me', by: '_b'),
        ],
        after: [
          task('1', assignee: '_me', by: '_b'),
          task('2', assignee: '_me', by: '_me'),
          task('3', assignee: '_me', by: '_b'),
          task('4', assignee: '_me', by: '_b'), // new from another device
          task('4', assignee: '_me', by: '_b'), // same batch: once
        ],
        me: '_me',
      );
      expect(
        [for (final n in notes) (n.kind, n.taskId, n.title)],
        [(AssignmentNoteKind.assignedToMe, '1', 'T1'), (AssignmentNoteKind.assignedToMe, '4', 'T4')],
      );
      expect(
        assignmentNotes(
          before: [task('1')],
          after: [task('1', assignee: '', by: '_b')],
          me: '',
        ),
        isEmpty,
      );
    });

    test('assignmentNotes: atadığım görevi başkası tamamladı → myAssignmentDone; ben tamamladım → yok', () {
      final open1 = task('1', assignee: '_b', by: '_me');
      final open2 = task('2', assignee: '_b', by: '_me');
      final open3 = task('3', assignee: '_me', by: '_b');
      final notes = assignmentNotes(
        before: [open1, open2, open3],
        after: [
          open1.copyWith(done: true, completedBy: () => '_b'),
          open2.copyWith(done: true, completedBy: () => '_me'),
          open3.copyWith(done: true, completedBy: () => '_b'), // someone else assigned it
        ],
        me: '_me',
      );
      expect([for (final n in notes) (n.kind, n.taskId)], [(AssignmentNoteKind.myAssignmentDone, '1')]);
      // Already done before: nothing again.
      final done = open1.copyWith(done: true, completedBy: () => '_b');
      expect(assignmentNotes(before: [done], after: [done], me: '_me'), isEmpty);
    });
  });

  test('notifyAssignments: ayar kapalıyken showNow çağrılmaz; izin yokken izin istenmez', () async {
    Future<(AppController, _ShowScheduler)> boot({required bool on, required bool granted}) async {
      final scheduler = _ShowScheduler()..granted = granted;
      final settings = AppSettings(language: AppLanguage.tr, seeded: true, assignNotifications: on);
      final c = AppController(store: MemoryStore({'settings': settingsJson(settings)}), scheduler: scheduler);
      addTearDown(c.dispose);
      await c.load();
      return (c, scheduler);
    }

    const notes = [
      AssignmentNote(kind: AssignmentNoteKind.assignedToMe, taskId: '1', title: 'Rapor'),
      AssignmentNote(kind: AssignmentNoteKind.myAssignmentDone, taskId: '2', title: 'Sunum'),
    ];

    final (off, offS) = await boot(on: false, granted: true);
    await notifyAssignments(off, notes);
    expect(offS.shown, isEmpty);

    final (denied, deniedS) = await boot(on: true, granted: false);
    await notifyAssignments(denied, notes);
    expect(deniedS.shown, isEmpty);
    expect(deniedS.permissionRequests, 0);

    final (on, onS) = await boot(on: true, granted: true);
    await notifyAssignments(on, notes);
    expect(onS.shown.map((s) => s.$1), [S.tr.assignedNotice('Rapor'), S.tr.assignedDoneNotice('Sunum')]);
    expect(onS.permissionRequests, 0);
  });

  test('withAssignee: atama assignedBy\'ı ben yapar; "Kimse" ikisini de siler', () {
    final t = withAssignee(task('1', assignee: '_x', by: '_y'), '_b', '_me');
    expect((t.assigneeId, t.assignedBy), ('_b', '_me'));
    final none = withAssignee(t, null, '_me');
    expect((none.assigneeId, none.assignedBy), (null, null));
    expect(none.title, 'T1');
  });

  test('assignedToMe: yalnız bana atanmış açık görevler', () {
    final tasks = [
      task('1', assignee: '_me'),
      task('2', assignee: '_me', done: true),
      task('3', assignee: '_b'),
      task('4'),
    ];
    expect(assignedToMe(tasks, '_me').map((t) => t.id), ['1']);
    expect(assignedToMe([task('5', assignee: '')], ''), isEmpty);
  });
}

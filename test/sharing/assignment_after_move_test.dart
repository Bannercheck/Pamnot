import 'package:flutter_test/flutter_test.dart';
import 'package:pamnot/features/sharing/assignee_picker.dart';
import 'package:pamnot/features/sharing/share_models.dart';
import 'package:pamnot/models/task.dart';

/// Lists in [people] are shared; each maps to its participants.
class _Directory implements ShareDirectory {
  _Directory(this.people);

  final Map<String, List<Participant>> people;

  @override
  String get me => '_me';

  @override
  ShareInfo? infoFor(String listId) =>
      people.containsKey(listId) ? ShareInfo(listId: listId, isOwner: true, participants: people[listId]!) : null;

  @override
  bool isShared(String listId) => people.containsKey(listId);

  @override
  String ownerOf(String listId) => me;
}

Participant p(String id, [ParticipantStatus s = ParticipantStatus.accepted]) =>
    Participant(id: id, name: 'N$id', status: s);

TaskItem task({String? assignee, String? by}) => TaskItem(
  id: 't',
  title: 'T',
  createdAt: DateTime(2026),
  listId: 'shared:_o:a',
  assigneeId: assignee,
  assignedBy: by,
);

void main() {
  final dir = _Directory({
    'shared:_o:b': [p('_me'), p('_bob'), p('_pen', ParticipantStatus.pending)],
  });

  test('paylaşımsız listeye taşınınca atama temizlenir', () {
    final t = assignmentAfterMove(task(assignee: '_bob', by: '_me'), 'work', dir);
    expect(t.assigneeId, isNull);
    expect(t.assignedBy, isNull);
  });

  test('hedef paylaşımlı listede kabul etmiş katılımcıya atama kalır', () {
    final t = assignmentAfterMove(task(assignee: '_bob', by: '_me'), 'shared:_o:b', dir);
    expect(t.assigneeId, '_bob');
    expect(t.assignedBy, '_me');
  });

  test('hedef paylaşımlı listede katılımcı olmayan kişiye atama temizlenir', () {
    final t = assignmentAfterMove(task(assignee: '_eve', by: '_me'), 'shared:_o:b', dir);
    expect(t.assigneeId, isNull);
    expect(t.assignedBy, isNull);
  });

  test('hedef listede yalnız davetli (kabul etmemiş) kişiye atama temizlenir', () {
    final t = assignmentAfterMove(task(assignee: '_pen', by: '_me'), 'shared:_o:b', dir);
    expect(t.assigneeId, isNull);
    expect(t.assignedBy, isNull);
  });

  test('atamasız görev aynen kalır', () {
    final before = task();
    expect(identical(assignmentAfterMove(before, 'shared:_o:b', dir), before), isTrue);
    expect(identical(assignmentAfterMove(before, 'work', dir), before), isTrue);
  });
}

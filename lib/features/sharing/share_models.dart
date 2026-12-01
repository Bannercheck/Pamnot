import '../../core/turkish_text.dart';
import '../../theme/pamnot_theme.dart' show pastels;

/// Where a person stands in a shared list.
enum ParticipantStatus { accepted, pending, removed }

/// A person in a shared list, as CloudKit reports them.
class Participant {
  const Participant({
    required this.id,
    required this.name,
    required this.status,
    this.isOwner = false,
    this.isMe = false,
  });

  /// The CloudKit user record name; '' for a pending invitee CloudKit has
  /// not matched to an account yet.
  final String id;
  final String name;
  final ParticipantStatus status;
  final bool isOwner, isMe;

  /// The first letters of the first and last word of [name]: "Ayşe Yılmaz"
  /// → "AY", "Ali" → "A"; '?' without a name.
  String get initials {
    final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return '?';
    String first(String w) => upper(String.fromCharCode(w.runes.first));
    return words.length == 1 ? first(words.first) : '${first(words.first)}${first(words.last)}';
  }

  /// A colour in [pastels] that stays the same for the same person on every
  /// device and launch: a stable digest of [id], or of [name] when the id is
  /// not known yet.
  int get colorIndex {
    // FNV-1a over the code units; String.hashCode is not promised to be
    // stable between runs.
    var h = 0x811c9dc5;
    for (final c in (id.isNotEmpty ? id : name).codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xffffffff;
    }
    return h % pastels.length;
  }

  /// Reads the channel form `{id, name, status, isOwner, isMe}`; null when
  /// the id, name or status is missing or of the wrong kind.
  static Participant? fromWire(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'], name = raw['name'], status = raw['status'];
    if (id is! String || name is! String || status is! String) return null;
    final known = ParticipantStatus.values.where((s) => s.name == status);
    if (known.isEmpty) return null;
    return Participant(
      id: id,
      name: name,
      status: known.first,
      isOwner: raw['isOwner'] == true,
      isMe: raw['isMe'] == true,
    );
  }

  /// The inverse of [fromWire].
  Map<String, Object?> toWire() => {'id': id, 'name': name, 'status': status.name, 'isOwner': isOwner, 'isMe': isMe};
}

/// What this device knows about one shared list.
class ShareInfo {
  const ShareInfo({required this.listId, required this.isOwner, required this.participants});

  /// The local list id.
  final String listId;

  /// This device's user owns the list.
  final bool isOwner;
  final List<Participant> participants;

  /// The people a task can be assigned to: those who accepted, the owner
  /// included.
  Iterable<Participant> get assignable => participants.where((p) => p.status == ParticipantStatus.accepted);
}

/// A person in a [ShareGroup]: an invitation goes to their e-mail address or
/// phone number, so at least one of them is set.
class GroupMember {
  const GroupMember({required this.name, this.email, this.phone});

  final String name;
  final String? email, phone;

  /// An invitation can reach this person.
  bool get isReachable => (email?.trim().isNotEmpty ?? false) || (phone?.trim().isNotEmpty ?? false);

  /// Without the name: an invitation carries only the address.
  Map<String, Object?> toInvite() => {
    if (email?.trim().isNotEmpty ?? false) 'email': email!.trim(),
    if (phone?.trim().isNotEmpty ?? false) 'phone': phone!.trim(),
  };

  Map<String, Object?> toJson() => {'name': name, ...toInvite()};

  /// Reads `{name, email?, phone?}`; null when it is not a reachable member.
  static GroupMember? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name'], email = raw['email'], phone = raw['phone'];
    if (name is! String) return null;
    final m = GroupMember(name: name, email: email is String ? email : null, phone: phone is String ? phone : null);
    return m.isReachable ? m : null;
  }
}

/// People the user shares lists with together, kept on this device only.
class ShareGroup {
  const ShareGroup({required this.id, required this.name, this.members = const []});

  final String id;
  final String name;
  final List<GroupMember> members;

  ShareGroup copyWith({String? name, List<GroupMember>? members}) =>
      ShareGroup(id: id, name: name ?? this.name, members: members ?? this.members);

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'members': [for (final m in members) m.toJson()],
  };

  /// Reads `{id, name, members}`; null without a string id and name. A
  /// member that cannot be read is skipped.
  static ShareGroup? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'], name = raw['name'], members = raw['members'];
    if (id is! String || id.isEmpty || name is! String) return null;
    return ShareGroup(
      id: id,
      name: name,
      members: List.unmodifiable([
        if (members is List)
          for (final m in members) ?GroupMember.fromJson(m),
      ]),
    );
  }
}

/// Who owns which list and who shares it; [ShareController] answers it.
abstract class ShareDirectory {
  /// This device's user record name; '' when unknown.
  String get me;

  /// The sharing of [listId]; null when it is not shared.
  ShareInfo? infoFor(String listId);
  bool isShared(String listId);

  /// The owner's user record name; [me] for a list that is not shared.
  String ownerOf(String listId);
}

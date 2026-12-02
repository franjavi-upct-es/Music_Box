// Family members, invitations and the permission table (spec §2.5).
// With a backend, row-level security enforces the same rules on the server.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/family.dart';
import 'backend/backend.dart';
import 'stores.dart';

extension on Ref {
  bool get hasSamples => read(useSampleDataProvider) && !read(backendProvider).isRemote;
  String? get familyId => read(sessionProvider).familyId;
}

class FamilyStore extends Notifier<List<FamilyMember>> {
  @override
  List<FamilyMember> build() => !ref.hasSamples
      ? const []
      : const [
          FamilyMember(
            id: 'u-anna',
            name: 'Anna',
            relation: 'Daughter',
            role: MemberRole.administrator,
            email: 'anna@example.com',
            isYou: true,
          ),
          FamilyMember(
            id: 'u-javier',
            name: 'Javier',
            relation: 'Son',
            role: MemberRole.family,
            email: 'javier@example.com',
          ),
          FamilyMember(
            id: 'u-lucia',
            name: 'Lucía',
            relation: 'Granddaughter',
            role: MemberRole.family,
            email: 'lucia@example.com',
          ),
          FamilyMember(id: 'u-rosa', name: 'Rosa', relation: 'Carer · weekday mornings', role: MemberRole.caregiver),
        ];

  void hydrate(List<FamilyMember> members) => state = members;

  int get adminCount => state.where((m) => m.role == MemberRole.administrator).length;

  /// Returns an error message, or null on success. Keeps at least one admin.
  String? setRole(String id, MemberRole role) {
    final m = state.firstWhere((x) => x.id == id);
    if (m.role == MemberRole.administrator && role != MemberRole.administrator && adminCount == 1) {
      return 'There must always be at least one administrator.';
    }
    state = [
      for (final x in state)
        if (x.id == id) x.copyWith(role: role) else x,
    ];
    final familyId = ref.familyId;
    if (familyId != null) ref.remote((b) => b.setMemberRole(familyId: familyId, userId: id, role: role));
    return null;
  }

  void remove(String id) {
    state = state.where((m) => m.id != id || m.isYou).toList();
    final familyId = ref.familyId;
    if (familyId != null) ref.remote((b) => b.removeMember(familyId: familyId, userId: id));
  }
}

final familyProvider = NotifierProvider<FamilyStore, List<FamilyMember>>(FamilyStore.new);

/// The signed-in member (an administrator in the demo).
final currentMemberProvider = Provider<FamilyMember>((ref) {
  final session = ref.watch(sessionProvider);
  return ref.watch(familyProvider).where((m) => m.isYou).firstOrNull ??
      FamilyMember(
        id: '',
        name: session.userName,
        relation: '',
        role: MemberRole.administrator,
        email: session.email,
        isYou: true,
      );
});

class InvitationsStore extends Notifier<List<Invitation>> {
  @override
  List<Invitation> build() {
    if (!ref.hasSamples) return const [];
    final now = ref.read(clockProvider)();
    return [
      Invitation(
        email: 'carlos@example.com',
        role: MemberRole.family,
        sentAt: now.subtract(const Duration(days: 2)),
        deviceIds: const {'box-maria'},
      ),
    ];
  }

  void hydrate(List<Invitation> invitations) => state = invitations;

  /// Returns an error message, or null when the invitation was sent.
  String? invite({required String email, required MemberRole role, required Set<String> deviceIds}) {
    final e = email.trim().toLowerCase();
    if (ref.read(familyProvider).any((m) => m.email?.toLowerCase() == e)) {
      return 'This person is already in the family.';
    }
    if (state.any((i) => i.email.toLowerCase() == e)) return 'An invitation was already sent to this address.';
    final invitation = Invitation(
      email: email.trim(),
      role: role,
      sentAt: ref.read(clockProvider)(),
      deviceIds: deviceIds,
    );
    state = [...state, invitation];
    final familyId = ref.familyId;
    if (familyId != null) ref.remote((b) => b.invite(familyId: familyId, invitation: invitation));
    return null;
  }

  void resend(String email) {
    final now = ref.read(clockProvider)();
    final old = state.firstWhere((i) => i.email == email);
    state = [
      for (final i in state)
        if (i.email == email) i.resent(now) else i,
    ];
    final familyId = ref.familyId;
    if (familyId != null) {
      ref.remote((b) async {
        await b.cancelInvitation(familyId: familyId, email: email);
        await b.invite(familyId: familyId, invitation: old.resent(now));
      });
    }
  }

  void cancel(String email) {
    state = state.where((i) => i.email != email).toList();
    final familyId = ref.familyId;
    if (familyId != null) ref.remote((b) => b.cancelInvitation(familyId: familyId, email: email));
  }
}

final invitationsProvider = NotifierProvider<InvitationsStore, List<Invitation>>(InvitationsStore.new);

/// Administrator overrides for the switchable ([Optional]) cells of the table.
class PermissionsStore extends Notifier<Map<(MemberRole, PermissionAction), bool>> {
  @override
  Map<(MemberRole, PermissionAction), bool> build() => const {};

  void hydrate(Map<(MemberRole, PermissionAction), bool> overrides) => state = overrides;

  bool isAllowed(MemberRole role, PermissionAction action) => switch (PermissionPolicy.ruleFor(role, action)) {
    Always() || OwnOnly() => true,
    Never() => false,
    Optional(:final defaultValue) => state[(role, action)] ?? defaultValue,
  };

  void set(MemberRole role, PermissionAction action, bool value) {
    assert(PermissionPolicy.ruleFor(role, action) is Optional, 'Only optional permissions can change');
    state = {...state, (role, action): value};
    final familyId = ref.familyId;
    if (familyId != null) {
      ref.remote((b) => b.setPermission(familyId: familyId, role: role, action: action, allowed: value));
    }
  }
}

final permissionsProvider = NotifierProvider<PermissionsStore, Map<(MemberRole, PermissionAction), bool>>(
  PermissionsStore.new,
);

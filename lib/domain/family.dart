import 'package:flutter/foundation.dart';

/// Roles of spec §2.5. Administrators keep critical changes.
enum MemberRole {
  administrator('Administrator', 'Full control, including people and settings.'),
  family('Family member', "Sends messages and adds music. Can't change box settings."),
  caregiver('Caregiver', 'Only the permissions you turn on.');

  const MemberRole(this.label, this.description);
  final String label;
  final String description;

  String get short => switch (this) {
    MemberRole.administrator => 'Admin',
    MemberRole.family => 'Family',
    MemberRole.caregiver => 'Caregiver',
  };
}

/// Actions from the permissions table (spec §2.5 screen 03).
enum PermissionAction {
  addMessages('Add messages', 'Record and send to the box'),
  deleteMessages('Delete messages', 'Remove messages from the box'),
  manageMusic('Manage music', 'Add, remove and organise songs'),
  changeRoutines('Change routines', 'Create, edit and pause routines'),
  addPeople('Add people', 'Invite or remove family members'),
  changeSettings('Change box settings', 'Volume, quiet hours, Wi-Fi');

  const PermissionAction(this.label, this.hint);
  final String label;
  final String hint;
}

/// How a role relates to an action: fixed, or switchable by an administrator.
sealed class PermissionRule {
  const PermissionRule();
}

class Always extends PermissionRule {
  const Always();
}

class OwnOnly extends PermissionRule {
  const OwnOnly();
}

class Never extends PermissionRule {
  const Never();
}

class Optional extends PermissionRule {
  const Optional(this.defaultValue);
  final bool defaultValue;
}

/// The policy table. Critical actions (people, settings) are never open to
/// family members, and adding people is admin-only for everyone else.
abstract final class PermissionPolicy {
  static PermissionRule ruleFor(MemberRole role, PermissionAction action) => switch ((role, action)) {
    (MemberRole.administrator, _) => const Always(),
    (MemberRole.family, PermissionAction.addMessages) => const Always(),
    (MemberRole.family, PermissionAction.deleteMessages) => const OwnOnly(),
    (MemberRole.family, PermissionAction.manageMusic) => const Always(),
    (MemberRole.family, PermissionAction.changeRoutines) => const Optional(false),
    (MemberRole.family, PermissionAction.addPeople) => const Never(),
    (MemberRole.family, PermissionAction.changeSettings) => const Never(),
    (MemberRole.caregiver, PermissionAction.addPeople) => const Never(),
    (MemberRole.caregiver, PermissionAction.addMessages) => const Optional(true),
    (MemberRole.caregiver, PermissionAction.manageMusic) => const Optional(true),
    (MemberRole.caregiver, PermissionAction.changeRoutines) => const Optional(true),
    (MemberRole.caregiver, _) => const Optional(false),
  };
}

@immutable
class FamilyMember {
  const FamilyMember({
    required this.id,
    required this.name,
    required this.relation,
    required this.role,
    this.email,
    this.isYou = false,
  });

  final String id;
  final String name;
  final String relation;
  final MemberRole role;
  final String? email;
  final bool isYou;

  String get initial => name.isEmpty ? '?' : name.substring(0, 1).toUpperCase();

  FamilyMember copyWith({MemberRole? role, String? name}) => FamilyMember(
    id: id,
    name: name ?? this.name,
    relation: relation,
    role: role ?? this.role,
    email: email,
    isYou: isYou,
  );
}

@immutable
class Invitation {
  const Invitation({required this.email, required this.role, required this.sentAt, required this.deviceIds});

  final String email;
  final MemberRole role;
  final DateTime sentAt;
  final Set<String> deviceIds;

  Invitation resent(DateTime now) => Invitation(email: email, role: role, sentAt: now, deviceIds: deviceIds);
}

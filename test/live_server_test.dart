// Runs the app's real SupabaseBackend against a running Music Box server
// (sandbox/server.sh up). Skipped unless asked for:
//
//   flutter test --run-skipped --tags live \
//     --dart-define-from-file=config/supabase_lan.json
//
// Uses the same config file as `flutter run`, so it checks the exact address
// a phone on the Wi-Fi would use. Every run signs up a new demo account.
@Tags(['live'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:music_box/core/config.dart';
import 'package:music_box/data/backend/backend.dart';
import 'package:music_box/data/backend/supabase_backend.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient, AuthClientOptions, AuthFlowType;

SupabaseBackend connect([String? url]) => SupabaseBackend(
  SupabaseClient(
    url ?? AppConfig.supabaseUrl,
    AppConfig.supabaseKey,
    // No PKCE: that needs the app's secure storage, which plain tests lack.
    authOptions: const AuthClientOptions(autoRefreshToken: false, authFlowType: AuthFlowType.implicit),
  ),
);

Future<Object?> errorOf(Future<void> Function() run) async {
  try {
    await run();
  } on Object catch (e) {
    return e;
  }
  return null;
}

void main() {
  if (!AppConfig.hasBackend) {
    test('live server', () {}, skip: 'Pass --dart-define-from-file=config/supabase_lan.json');
    return;
  }

  final stamp = DateTime.now().millisecondsSinceEpoch;
  final email = 'demo.$stamp@musicbox.test';
  const password = 'demo-pass-123';
  const name = 'Demo Carer';
  late String familyId;

  test('signing up with email and password opens a session straight away (no email check)', () async {
    final app = connect();
    await app.signUp(email: email, password: password, name: name);
    expect(app.hasSession, isTrue);
    expect(app.currentUserEmail, email);
    expect(app.currentUserName, name);
  });

  test('the new login has its own profile row in the database', () async {
    final app = connect();
    await app.signIn(email: email, password: password);
    final rows = await app.client.from('accounts').select();
    expect(rows, hasLength(1), reason: 'each person sees only their own account');
    expect(rows.single['email'], email);
    expect(rows.single['display_name'], name);
    expect(rows.single['user_id'], app.currentUserId);
  });

  test('the profile is linked to the family the account creates', () async {
    final app = connect();
    await app.signIn(email: email, password: password);
    expect(await app.loadSnapshot(), isNull, reason: 'no family yet → onboarding');
    final created = await app.createFamily(
      displayName: 'Demo',
      profileName: 'Grandma Lola',
      language: 'Español',
      genres: const ['Boleros'],
    );
    familyId = created.familyId;
    final snap = await app.loadSnapshot();
    expect(snap!.familyId, familyId);
    expect(snap.me.email, email);
    expect(snap.profiles.single.name, 'Grandma Lola');
    await app.signOut();
    expect(app.hasSession, isFalse);
  });

  test('signing in again on another phone reopens the same family', () async {
    final otherPhone = connect();
    await otherPhone.signIn(email: email, password: password);
    final snap = await otherPhone.loadSnapshot();
    expect(snap!.familyId, familyId);
    expect(snap.me.role.name, 'administrator');
  });

  test('a wrong password, a reused email and a short password are refused', () async {
    final app = connect();
    expect(
      (await errorOf(() => app.signIn(email: email, password: 'not-the-password'))).toString(),
      'Wrong email or password.',
    );
    expect(app.hasSession, isFalse);
    expect(
      (await errorOf(() => app.signUp(email: email, password: password, name: 'Someone'))).toString(),
      contains('already an account'),
    );
    expect(
      (await errorOf(() => app.signUp(email: 'short.$stamp@musicbox.test', password: 'short', name: 'X'))).toString(),
      contains('8 characters'),
    );
  });

  test('when the server is off, the message says so', () async {
    final offline = connect('http://127.0.0.1:9');
    final error = await errorOf(() => offline.signIn(email: email, password: password));
    expect(error, isA<BackendException>());
    expect(error.toString(), SupabaseBackend.unreachable);
  });
}

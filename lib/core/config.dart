/// Build-time configuration, passed with `--dart-define`:
///
/// ```bash
/// flutter run \
///   --dart-define=SUPABASE_URL=https://<project>.supabase.co \
///   --dart-define=SUPABASE_PUBLISHABLE_KEY=<publishable (anon) key>
/// ```
///
/// Without these values, the app opens a local workspace.
abstract final class AppConfig {
  static const supabaseUrl = String.fromEnvironment('SUPABASE_URL');

  /// The project's publishable key (called "anon key" in older projects).
  static const supabaseKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
    defaultValue: String.fromEnvironment('SUPABASE_ANON_KEY'),
  );

  static bool get hasBackend => supabaseUrl.isNotEmpty && supabaseKey.isNotEmpty;

  /// Deep link used in invitation emails (configure the same in Supabase Auth).
  static const inviteLink = 'musicbox://app/join';

  /// Where Supabase email links (e.g. confirmation, when turned on) bring the
  /// person back into the app. Listed in Authentication → URL Configuration.
  static const authCallbackLink = 'musicbox://app/login-callback';
}

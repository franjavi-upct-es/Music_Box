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

  static bool get hasBackend => !demo && supabaseUrl.isNotEmpty && supabaseKey.isNotEmpty;

  /// `--dart-define=DEMO=true` (`make demo`): a public walkthrough with sample
  /// data and simulated hardware. It never contacts a server, even if one is
  /// configured, and nothing is saved: reloading the page starts over.
  static const demo = bool.fromEnvironment('DEMO');

  /// The server address as the box sees it, sent to the box during setup.
  /// Usually the same as [supabaseUrl], but not when the phone reaches the
  /// server differently from the box: the Android emulator (10.0.2.2), an SSH
  /// tunnel or `adb reverse` (127.0.0.1). sandbox/server.sh writes the
  /// laptop's Wi-Fi address here.
  static const boxServerUrl = String.fromEnvironment('BOX_SERVER_URL', defaultValue: supabaseUrl);

  /// Deep link used in invitation emails (configure the same in Supabase Auth).
  static const inviteLink = 'musicbox://app/join';

  /// Where Supabase email links (e.g. confirmation, when turned on) bring the
  /// person back into the app. Listed in Authentication → URL Configuration.
  static const authCallbackLink = 'musicbox://app/login-callback';
}

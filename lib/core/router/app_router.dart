import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/library.dart';
import '../../features/home/dashboard_screen.dart';
import '../../features/library/audio_detail_screen.dart';
import '../../features/library/category_screen.dart';
import '../../features/library/library_screen.dart';
import '../../features/library/record_memory_screen.dart';
import '../../features/library/save_memory_screen.dart';
import '../../features/library/upload_audio_screen.dart';
import '../../features/messages/message_delivery_screen.dart';
import '../../features/messages/message_preview_screen.dart';
import '../../features/messages/messages_screen.dart';
import '../../features/messages/record_message_screen.dart';
import '../../features/recording/recorder_controller.dart';
import '../../data/stores.dart';
import '../../data/backend/backend.dart';
import '../../features/onboarding/connect_device_screen.dart';
import '../../features/onboarding/create_account_screen.dart';
import '../../features/onboarding/create_profile_screen.dart';
import '../../features/onboarding/join_screen.dart';
import '../../features/onboarding/auth_callback_screen.dart';
import '../../features/onboarding/setup_done_screen.dart';
import '../../features/onboarding/sign_in_screen.dart';
import '../../features/onboarding/welcome_screen.dart';
import '../../features/device/box_terminal_screen.dart';
import '../../features/device/connection_screen.dart';
import '../../features/device/device_screen.dart';
import '../../features/device/device_settings_screen.dart';
import '../../features/device/dial_screen.dart';
import '../../features/device/nfc_cards_screen.dart';
import '../../features/more/family_screen.dart';
import '../../features/more/invite_screen.dart';
import '../../features/more/more_screen.dart';
import '../../features/more/permissions_screen.dart';
import '../../features/routines/routine_detail_screen.dart';
import '../../features/routines/routine_editor_screen.dart';
import '../../features/routines/routines_screen.dart';
import '../../features/shell/app_shell.dart';

/// All paths in one place. Tabs live in a [StatefulShellRoute] so each tab
/// keeps its own stack; flows (compose, routine editor, invite, onboarding) are
/// full-screen on the root navigator (no tab bar).
abstract final class AppRoutes {
  static const home = '/home';
  static const library = '/library';
  static String category(LibraryCategory c) => '/library/${c.name}';
  static String audio(LibraryCategory c, String id) => '/library/${c.name}/$id';
  static const messages = '/messages';
  static const routines = '/routines';
  static String routine(String id) => '/routines/$id';

  /// Full-screen editor: new routine, or edit when [id] is given.
  static String routineEditor([String? id]) => id == null ? '/routine-editor' : '/routine-editor/$id';
  static const more = '/more';
  static const family = '/more/family';
  static const permissions = '/more/permissions';
  static const device = '/more/device';
  static const nfcCards = '/more/device/cards';
  static const dial = '/more/device/dial';
  static const deviceSettings = '/more/device/settings';
  static const pairBox = '/pair-box';
  static const connection = '/more/device/connection';
  static const boxTerminal = '/more/device/terminal';
  static const invite = '/invite';

  /// Library upload (full screen), optionally with a preselected category.
  static String uploadAudio([LibraryCategory? c]) => c == null ? '/upload' : '/upload?category=${c.name}';

  // Memory flow: Record → Save to the Memories category of the library.
  static const recordMemory = '/memory/record';

  /// Expects the finished recording as `extra` (a [RecordedAudio]).
  static const saveMemory = '/memory/save';

  // Compose flow (spec flow A): Record → Preview → Delivery
  static const record = '/compose/record';
  static const preview = '/compose/preview';
  static const delivery = '/compose/delivery';

  // First-run setup (spec §2.1)
  static const welcome = '/welcome';
  static const onboardingAccount = '/onboarding/account';
  static const onboardingProfile = '/onboarding/profile';
  static const onboardingConnect = '/onboarding/connect';
  static const onboardingDone = '/onboarding/done';

  static const signIn = '/sign-in';

  /// Invitation link: musicbox://app/join?token=…
  static const join = '/join';

  /// Return address of browser sign-ins: musicbox://app/login-callback
  static const authCallback = '/login-callback';

  static bool isOnboarding(String location) =>
      location == welcome || location == signIn || location.startsWith('/onboarding');
}

final _rootKey = GlobalKey<NavigatorState>(debugLabel: 'root');

final routerProvider = Provider<GoRouter>((ref) {
  final router = GoRouter(
    navigatorKey: _rootKey,
    initialLocation: AppRoutes.home,
    // Until setup is complete, every location leads to the Welcome screen.
    redirect: (_, state) {
      if (ref.read(standaloneProvider)) {
        final location = state.matchedLocation;
        return AppRoutes.isOnboarding(location) ||
                const {
                  AppRoutes.authCallback,
                  AppRoutes.join,
                  AppRoutes.family,
                  AppRoutes.permissions,
                  AppRoutes.invite,
                }.contains(location)
            ? AppRoutes.home
            : null;
      }
      // Invitations and sign-in callbacks work whether signed in or not.
      if (state.matchedLocation == AppRoutes.join || state.matchedLocation == AppRoutes.authCallback) return null;
      final onboarded = ref.read(sessionProvider).onboarded;
      final inOnboarding = AppRoutes.isOnboarding(state.matchedLocation);
      if (!onboarded && !inOnboarding) return AppRoutes.welcome;
      if (onboarded && inOnboarding) return AppRoutes.home;
      return null;
    },
    routes: [
      StatefulShellRoute.indexedStack(
        builder: (context, state, shell) => AppShell(shell: shell),
        branches: [
          StatefulShellBranch(
            routes: [GoRoute(path: AppRoutes.home, builder: (_, _) => const DashboardScreen())],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: AppRoutes.library,
                builder: (_, _) => const LibraryScreen(),
                routes: [
                  GoRoute(
                    path: ':category',
                    redirect: (_, state) =>
                        LibraryCategory.fromName(state.pathParameters['category']!) == null ? AppRoutes.library : null,
                    builder: (_, state) =>
                        CategoryScreen(category: LibraryCategory.fromName(state.pathParameters['category']!)!),
                    routes: [
                      GoRoute(
                        path: ':audioId',
                        builder: (_, state) => AudioDetailScreen(audioId: state.pathParameters['audioId']!),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [GoRoute(path: AppRoutes.messages, builder: (_, _) => const MessagesScreen())],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: AppRoutes.routines,
                builder: (_, _) => const RoutinesScreen(),
                routes: [
                  GoRoute(
                    path: ':id',
                    builder: (_, state) => RoutineDetailScreen(routineId: state.pathParameters['id']!),
                  ),
                ],
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: AppRoutes.more,
                builder: (_, _) => const MoreScreen(),
                routes: [
                  GoRoute(path: 'family', builder: (_, _) => const FamilyScreen()),
                  GoRoute(path: 'permissions', builder: (_, _) => const PermissionsScreen()),
                  GoRoute(
                    path: 'device',
                    builder: (_, _) => const DeviceScreen(),
                    routes: [
                      GoRoute(path: 'cards', builder: (_, _) => const NfcCardsScreen()),
                      GoRoute(path: 'dial', builder: (_, _) => const DialScreen()),
                      GoRoute(path: 'settings', builder: (_, _) => const DeviceSettingsScreen()),
                      GoRoute(path: 'connection', builder: (_, _) => const ConnectionScreen()),
                      // Full screen (no tab bar): the log and the keyboard need the room.
                      GoRoute(
                        path: 'terminal',
                        parentNavigatorKey: _rootKey,
                        builder: (_, _) => const BoxTerminalScreen(),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      ),

      // Compose flow: full screen, above the tab bar.
      GoRoute(
        path: AppRoutes.record,
        parentNavigatorKey: _rootKey,
        pageBuilder: (_, state) =>
            MaterialPage(key: state.pageKey, fullscreenDialog: true, child: const RecordMessageScreen()),
      ),
      GoRoute(path: AppRoutes.preview, parentNavigatorKey: _rootKey, builder: (_, _) => const MessagePreviewScreen()),
      GoRoute(path: AppRoutes.delivery, parentNavigatorKey: _rootKey, builder: (_, _) => const MessageDeliveryScreen()),

      // Routine editor: full screen (new, or edit with an id).
      GoRoute(
        path: '/routine-editor',
        parentNavigatorKey: _rootKey,
        pageBuilder: (_, state) =>
            MaterialPage(key: state.pageKey, fullscreenDialog: true, child: const RoutineEditorScreen()),
        routes: [
          GoRoute(
            path: ':id',
            parentNavigatorKey: _rootKey,
            pageBuilder: (_, state) => MaterialPage(
              key: state.pageKey,
              fullscreenDialog: true,
              child: RoutineEditorScreen(routineId: state.pathParameters['id']),
            ),
          ),
        ],
      ),

      GoRoute(
        path: '/upload',
        parentNavigatorKey: _rootKey,
        pageBuilder: (_, state) => MaterialPage(
          key: state.pageKey,
          fullscreenDialog: true,
          child: UploadAudioScreen(category: LibraryCategory.fromName(state.uri.queryParameters['category'] ?? '')),
        ),
      ),
      GoRoute(
        path: AppRoutes.recordMemory,
        parentNavigatorKey: _rootKey,
        pageBuilder: (_, state) =>
            MaterialPage(key: state.pageKey, fullscreenDialog: true, child: const RecordMemoryScreen()),
      ),
      GoRoute(
        path: AppRoutes.saveMemory,
        parentNavigatorKey: _rootKey,
        builder: (_, state) =>
            SaveMemoryScreen(recording: state.extra is RecordedAudio ? state.extra as RecordedAudio : null),
      ),
      GoRoute(
        path: AppRoutes.invite,
        parentNavigatorKey: _rootKey,
        pageBuilder: (_, state) =>
            MaterialPage(key: state.pageKey, fullscreenDialog: true, child: const InviteScreen()),
      ),

      GoRoute(
        path: AppRoutes.pairBox,
        parentNavigatorKey: _rootKey,
        builder: (_, _) => const ConnectDeviceScreen(fromDevice: true),
      ),

      // First-run setup, sign-in and invitations.
      GoRoute(path: AppRoutes.signIn, parentNavigatorKey: _rootKey, builder: (_, _) => const SignInScreen()),
      GoRoute(
        path: AppRoutes.join,
        parentNavigatorKey: _rootKey,
        builder: (_, state) => JoinScreen(token: state.uri.queryParameters['token'] ?? ''),
      ),
      GoRoute(
        path: AppRoutes.authCallback,
        parentNavigatorKey: _rootKey,
        builder: (_, state) => AuthCallbackScreen(error: state.uri.queryParameters['error_description']),
      ),
      GoRoute(path: AppRoutes.welcome, parentNavigatorKey: _rootKey, builder: (_, _) => const WelcomeScreen()),
      GoRoute(
        path: AppRoutes.onboardingAccount,
        parentNavigatorKey: _rootKey,
        builder: (_, _) => const CreateAccountScreen(),
      ),
      GoRoute(
        path: AppRoutes.onboardingProfile,
        parentNavigatorKey: _rootKey,
        builder: (_, _) => const CreateProfileScreen(),
      ),
      GoRoute(
        path: AppRoutes.onboardingConnect,
        parentNavigatorKey: _rootKey,
        builder: (_, _) => const ConnectDeviceScreen(),
      ),
      GoRoute(
        path: AppRoutes.onboardingDone,
        parentNavigatorKey: _rootKey,
        builder: (_, state) => SetupDoneScreen(wifiName: state.extra as String?),
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Supabase;

import 'core/config.dart';
import 'core/router/app_router.dart';
import 'core/theme/app_theme.dart';
import 'data/backend/backend.dart';
import 'data/backend/supabase_backend.dart';
import 'data/local_workspace.dart';
import 'data/remote_sync.dart';
import 'data/stores.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final container = await _openWorkspace();
  runApp(UncontrolledProviderScope(container: container, child: const MusicBoxApp()));
}

/// A build with a server (`--dart-define-from-file=config/supabase_*.json`)
/// always opens the cloud workspace: Home when the stored session has a
/// family, otherwise Welcome, where people sign in or create an account with
/// email and password. Builds without a server open the local workspace.
Future<ProviderContainer> _openWorkspace() async {
  if (AppConfig.hasBackend) {
    await Supabase.initialize(url: AppConfig.supabaseUrl, publishableKey: AppConfig.supabaseKey);
    final backend = SupabaseBackend(Supabase.instance.client);
    final cloud = ProviderContainer(overrides: [backendProvider.overrideWithValue(backend)]);
    if (backend.hasSession) {
      try {
        if (await cloud.read(remoteSyncProvider.notifier).load().timeout(const Duration(seconds: 10))) {
          cloud.read(sessionProvider.notifier).completeOnboarding();
        }
      } on Object catch (error) {
        // Server unreachable (laptop off, other network…): Welcome lets them
        // sign in again once it's back.
        debugPrint('Could not load the cloud workspace: ${error.runtimeType}');
      }
    }
    return cloud;
  }
  final local = ProviderContainer();
  await openLocalWorkspace(local);
  return local;
}

/// App-wide messenger, so server errors can be shown on any screen.
final rootMessengerKey = GlobalKey<ScaffoldMessengerState>();

class MusicBoxApp extends ConsumerWidget {
  const MusicBoxApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen<String?>(syncIssuesProvider, (_, message) {
      if (message == null) return;
      rootMessengerKey.currentState
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
      ref.read(syncIssuesProvider.notifier).clear();
    });
    return MaterialApp.router(
      title: 'Music Box',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(),
      scaffoldMessengerKey: rootMessengerKey,
      routerConfig: ref.watch(routerProvider),
      // Follows the phone's text size (iOS Dynamic Type, Android font size) up
      // to 200 %, the largest size test/layout_test.dart checks every screen at.
      builder: (context, child) => MediaQuery.withClampedTextScaling(maxScaleFactor: 2, child: child!),
    );
  }
}

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/router/app_router.dart';
import '../../data/stores.dart';
import '../recording/recorder_controller.dart';
import '../recording/recorder_view.dart';

/// Record message (spec §2.4 screen 02). Full screen, no tab bar.
class RecordMessageScreen extends ConsumerWidget {
  const RecordMessageScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final boxName = ref.watch(currentProfileProvider).boxName;
    return RecorderView(
      title: 'New message',
      subtitle: 'To $boxName',
      tip: 'The box has no screen, so start by saying who’s speaking: “Hi Mum, it’s Anna.”',
      limit: RecorderController.messageLimit,
      onFinish: (r) {
        ref.read(messageDraftProvider.notifier).setRecording(r.duration, path: r.path);
        context.pushReplacement(AppRoutes.preview);
      },
    );
  }
}

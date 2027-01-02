import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../features/translation/application/translation_dashboard_controller.dart';
import '../localization/app_strings.dart';
import '../platform/android_service_bridge.dart';
import '../localization/background_task_strings.dart';

enum _Choice { stay, background, stop }

/// Belongs on the outer ShellRoute. The inner navigator still handles pushed
/// pages, bottom sheets and the chapter drawer before a root back can get here.
class AndroidBackGuard extends ConsumerStatefulWidget {
  const AndroidBackGuard({
    super.key,
    required this.atHome,
    required this.child,
  });

  final bool atHome;
  final Widget child;

  @override
  ConsumerState<AndroidBackGuard> createState() => _AndroidBackGuardState();
}

class _AndroidBackGuardState extends ConsumerState<AndroidBackGuard> {
  bool _prompting = false;

  @override
  Widget build(BuildContext context) {
    final active = ref.watch(
      translationDashboardProvider.select((s) => s.isRunActive),
    );
    final batch = ref.watch(translationDashboardProvider.notifier).batch;
    return ListenableBuilder(
      listenable: batch,
      builder: (context, child) => PopScope<Object?>(
        canPop: widget.atHome && !active && !batch.running,
        onPopInvokedWithResult: (popped, _) {
          if (popped || _prompting) return;
          if (!widget.atHome) {
            context.go('/');
          } else {
            _onRootBack();
          }
        },
        child: child!,
      ),
      child: widget.child,
    );
  }

  Future<void> _onRootBack() async {
    final controller = ref.read(translationDashboardProvider.notifier);
    final batch = controller.batch;
    final wasBatch = batch.running;
    final original = ref.read(translationDashboardProvider);
    bool stillActive() {
      if (!mounted ||
          !widget.atHome ||
          ref.read(translationDashboardProvider.notifier) != controller) {
        return false;
      }
      final state = ref.read(translationDashboardProvider);
      return wasBatch
          ? batch.running
          : !batch.running &&
                state.isRunActive &&
                original.job?.id == state.job?.id &&
                original.job?.runStartedAt == state.job?.runStartedAt;
    }

    if (!stillActive()) return;
    _prompting = true;
    try {
      final service = await AndroidServiceBridge.isTranslationServiceRunning();
      if (!mounted ||
          !stillActive() ||
          ModalRoute.isCurrentOf(context) == false) {
        return;
      }
      final zh = ref.read(appStringsProvider).isChinese;
      final paused = original.isPaused || batch.pauseRequested;
      final choice = await showDialog<_Choice>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          title: Text(BackgroundTaskStrings(zh).taskActive),
          content: Text(
            !service
                ? (BackgroundTaskStrings(zh).serviceUnavailable)
                : paused
                ? (BackgroundTaskStrings(zh).staysPaused)
                : (BackgroundTaskStrings(zh).backgroundTranslation),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, _Choice.stop),
              child: Text(BackgroundTaskStrings(zh).stopAndKeep),
            ),
            if (service)
              OutlinedButton(
                onPressed: () => Navigator.pop(ctx, _Choice.background),
                child: Text(BackgroundTaskStrings(zh).moveToBackground(paused)),
              ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, _Choice.stay),
              child: Text(BackgroundTaskStrings(zh).stay),
            ),
          ],
        ),
      );
      if (!stillActive()) return;
      if (choice == _Choice.background) {
        final moved = await AndroidServiceBridge.moveTranslationToBackground();
        if (!moved && mounted && stillActive()) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(BackgroundTaskStrings(zh).serviceUnavailableAction),
            ),
          );
        }
      } else if (choice == _Choice.stop) {
        if (wasBatch) {
          await batch.stop();
        } else {
          await controller.requestCancel();
        }
      }
    } finally {
      _prompting = false;
    }
  }
}

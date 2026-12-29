import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../features/translation/application/translation_dashboard_controller.dart';
import '../localization/app_strings.dart';
import '../platform/android_service_bridge.dart';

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
          title: Text(zh ? '当前任务还没结束' : 'A task is still in progress'),
          content: Text(
            !service
                ? (zh
                      ? '前台服务暂不可用。请留在这里，或停止任务并保留已缓存的内容。'
                      : 'Background service unavailable. Stay here or stop and keep cached work.')
                : paused
                ? (zh
                      ? '转到后台后任务仍会保持暂停。可在通知栏或应用内继续或停止翻译。'
                      : 'The task stays paused in the background. Resume or stop it from the notification or in the app.')
                : (zh
                      ? '后台翻译会继续调用接口，可能产生费用。可在通知栏或应用内暂停或停止。如果系统中断任务，需手动续译。'
                      : 'Translation continues in the background and may incur API charges. Pause or stop from the notification or in the app. If Android interrupts the task, resume it manually.'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, _Choice.stop),
              child: Text(zh ? '停止并保存进度' : 'Stop and keep progress'),
            ),
            if (service)
              OutlinedButton(
                onPressed: () => Navigator.pop(ctx, _Choice.background),
                child: Text(
                  zh
                      ? '转到后台'
                      : paused
                      ? 'Move to background'
                      : 'Keep translating in background',
                ),
              ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, _Choice.stay),
              child: Text(zh ? '留在这里' : 'Stay here'),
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
              content: Text(
                zh
                    ? '前台服务不可用，已留在当前页面。'
                    : 'Background service unavailable. Staying here.',
              ),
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

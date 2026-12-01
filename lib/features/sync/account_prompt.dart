import 'package:flutter/material.dart';

import '../../l10n/strings.dart';
import 'sync_controller.dart';

/// Asks "upload this device's data to the new account?" once, wherever the
/// user is in the app, whenever [sync] waits for that answer. No is the
/// default; tapping outside or going back does not close the dialog. When
/// the answer cannot be carried out, the dialog closes and is not shown
/// again until the next launch (sync keeps waiting for the answer).
class SyncAccountPrompt extends StatefulWidget {
  const SyncAccountPrompt({super.key, required this.sync, required this.navigatorKey, required this.child});

  final SyncController sync;

  /// The app's navigator, which shows the dialog.
  final GlobalKey<NavigatorState> navigatorKey;

  final Widget child;

  @override
  State<SyncAccountPrompt> createState() => _SyncAccountPromptState();
}

class _SyncAccountPromptState extends State<SyncAccountPrompt> {
  /// True from the moment the dialog is due until its answer is handled.
  bool _open = false;

  /// An answer failed: asked again at the next launch, not now (an answer
  /// that keeps failing must not keep the app behind the dialog).
  bool _deferred = false;

  @override
  void initState() {
    super.initState();
    widget.sync.addListener(_check);
    _check();
  }

  @override
  void didUpdateWidget(SyncAccountPrompt oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.sync, widget.sync)) {
      oldWidget.sync.removeListener(_check);
      widget.sync.addListener(_check);
      _check();
    }
  }

  @override
  void dispose() {
    widget.sync.removeListener(_check);
    super.dispose();
  }

  void _check() {
    if (_open || _deferred || !widget.sync.accountPrompt) return;
    _open = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _ask())
      ..scheduleFrame();
  }

  Future<void> _ask() async {
    final context = widget.navigatorKey.currentContext;
    if (!mounted || context == null || !widget.sync.accountPrompt) {
      _open = false;
      return;
    }
    final s = S.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final upload = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(s.syncAccountChangedTitle),
          content: Text(s.syncAccountChangedBody),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, true), child: Text(s.yes)),
            FilledButton(autofocus: true, onPressed: () => Navigator.pop(context, false), child: Text(s.no)),
          ],
        ),
      ),
    );
    try {
      if (upload == null) return;
      await widget.sync.answerAccountPrompt(upload: upload);
      if (!upload) messenger?.showSnackBar(SnackBar(content: Text(s.syncArchived)));
    } catch (e) {
      // The question stays and sync waits for it; it is asked again at the
      // next launch.
      debugPrint('Account answer failed: ${e.runtimeType}');
      _deferred = true;
      messenger?.showSnackBar(SnackBar(content: Text(s.syncAccountAnswerFailed)));
    } finally {
      _open = false;
      if (mounted) _check();
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

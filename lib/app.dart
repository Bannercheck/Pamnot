import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'features/features.dart';
import 'features/overdue/overdue_inbox.dart';
import 'features/sync/account_prompt.dart';
import 'services/launch_actions.dart';
import 'state/app_controller.dart';
import 'state/app_scope.dart';
import 'theme/pamnot_theme.dart';
import 'ui/home_shell.dart';

class PamnotApp extends StatefulWidget {
  const PamnotApp({super.key, required this.controller, this.features, this.overdueInbox, this.syncReady});

  final AppController controller;

  /// The v3 features; null means [Features.local] for [controller].
  final Features? features;

  /// Tasks closed from a final notice in the background; applied on every
  /// resume. Null (tests) applies nothing.
  final OverdueInbox? overdueInbox;

  /// Completes with whether the documents sync reads (the meetings) were
  /// loaded; sync is not resumed before, nor at all when false. Null means
  /// ready.
  final Future<bool>? syncReady;

  @override
  State<PamnotApp> createState() => _PamnotAppState();
}

class _PamnotAppState extends State<PamnotApp> with WidgetsBindingObserver {
  late final AppLifecycleListener _lifecycle;
  late Features _features = _resolveFeatures();
  final _navigatorKey = GlobalKey<NavigatorState>();

  Features _resolveFeatures() => widget.features ?? Features.local(widget.controller);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lifecycle = AppLifecycleListener(
      // Save before the OS may suspend or kill the app.
      onInactive: () => unawaited(widget.controller.flush()),
      onHide: () {
        unawaited(widget.controller.flush());
        // Changes still gathering for iCloud go now, not after the delay.
        unawaited(_features.sync.flush());
      },
      onResume: () {
        widget.controller.refreshDay();
        // Alarm permission may have changed in the system Settings.
        unawaited(widget.controller.refreshAlarmAccess());
        // Calendar access may have been turned off, or events changed.
        unawaited(widget.controller.refreshCalendar());
        // A shortcut run while the app was in the background left a request.
        unawaited(LaunchActionsBridge.pull());
        // Tasks ticked on the list widget meanwhile.
        unawaited(widget.controller.applyWidgetCompletions());
        // Tasks closed from a final notice meanwhile.
        final inbox = widget.overdueInbox;
        if (inbox != null) unawaited(applyOverdueInbox(widget.controller, inbox));
        // iCloud: send and take what changed meanwhile.
        unawaited(_resumeSync());
      },
    );
  }

  Future<void> _resumeSync() async {
    final ready = widget.syncReady;
    if (ready != null && !await ready) return;
    if (mounted) await _features.sync.onResume();
  }

  @override
  void didUpdateWidget(PamnotApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.features != oldWidget.features || widget.controller != oldWidget.controller) {
      _features = _resolveFeatures();
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeLocales(List<Locale>? locales) => setState(() {});

  /// pamnot:// links stop here. This observer is registered before
  /// MaterialApp's, so they never become Navigator routes (which would push
  /// a second HomeShell or fail to find a route). Only `ses` and `voice` ask
  /// for the voice screen, which opens paused: any app or page can open a
  /// link, so listening needs a tap inside Pamnot. Nothing else in the link
  /// is read, so a link never writes a task.
  @override
  Future<bool> didPushRouteInformation(RouteInformation routeInformation) async {
    final uri = routeInformation.uri;
    if (uri.scheme != 'pamnot') return false;
    if (uri.host == 'ses' || uri.host == 'voice') voiceRequests.value = VoiceRequest.link;
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      controller: widget.controller,
      child: FeaturesScope(
        features: _features,
        child: Builder(builder: (context) {
          final app = AppScope.of(context, {Slice.settings});
          return MaterialApp(
            title: 'Pamnot',
            navigatorKey: _navigatorKey,
            debugShowCheckedModeBanner: false,
            theme: PamnotTheme.light(),
            darkTheme: PamnotTheme.dark(),
            themeMode: app.settings.themeMode,
            locale: Locale(app.isTurkish ? 'tr' : 'en'),
            supportedLocales: const [Locale('tr'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            // iOS Bold Text does not reach a bundled font on its own.
            builder: (context, child) => SyncAccountPrompt(
              sync: _features.sync,
              navigatorKey: _navigatorKey,
              child: MediaQuery.boldTextOf(context)
                  ? Theme(data: PamnotTheme.bolder(Theme.of(context)), child: child!)
                  : child!,
            ),
            home: const HomeShell(),
          );
        }),
      ),
    );
  }
}

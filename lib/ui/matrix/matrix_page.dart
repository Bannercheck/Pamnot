import 'package:flutter/material.dart';

import '../../features/features.dart';
import '../../features/sharing/matrix_filter.dart';
import '../../models/task_list.dart';
import '../../state/app_controller.dart';
import '../../state/app_scope.dart';
import '../common/glass.dart';
import '../common/glass_nav_bar.dart';
import 'list_tabs.dart';
import 'quadrant_box.dart';

/// The Matrix tab (design §3.3): the list tabs on a glass strip, then the
/// four boxes of the selected list.
///
/// Phone width (≥ 360 pt) with text at most 130 %: a 2×2 grid of equal boxes
/// whose cards scroll inside each box. Narrower, larger text, or too short
/// for two rows of boxes (a phone on its side): one column, the four boxes
/// under each other as sliver sections whose cards are built only on screen,
/// and the page scrolls.
///
/// Keys: `list-tab-<id>`, `list-add`, `box-<quadrant>`, `box-add-<quadrant>`,
/// `matrix-card-<taskId>`, `box-finished-<quadrant>`.
class MatrixPage extends StatefulWidget {
  const MatrixPage({super.key});

  @override
  State<MatrixPage> createState() => _MatrixPageState();
}

/// Turns "Assigned to me" ([assignedToMeOnly]) off when another list is
/// selected.
class _MatrixPageState extends State<MatrixPage> {
  static const _gap = 10.0;

  /// The smallest box height the 2×2 grid accepts (header plus a card).
  static const _minGridBox = 150.0;

  AppController? _app;
  String? _listId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = AppScope.of(context);
    if (identical(app, _app)) return;
    _app?.removeListener(_onApp);
    _app = app..addListener(_onApp);
    _listId = app.currentListId;
  }

  void _onApp() {
    final listId = _app?.currentListId;
    if (listId == _listId) return;
    _listId = listId;
    assignedToMeOnly.value = false;
  }

  @override
  void dispose() {
    _app?.removeListener(_onApp);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context, {Slice.tasks, Slice.lists, Slice.settings});
    final shares = Features.of(context).shares;
    return ListenableBuilder(
      listenable: Listenable.merge([shares, assignedToMeOnly]),
      builder: (context, _) {
        final listId = app.currentListId;
        final shared = shares.isShared(listId);
        return _page(
          context,
          app,
          listId,
          shared: shared,
          onlyAssignedTo: shared && assignedToMeOnly.value ? shares.me : null,
        );
      },
    );
  }

  /// The page for [listId]; with [onlyAssignedTo] the boxes show only the
  /// tasks assigned to that user.
  Widget _page(BuildContext context, AppController app, String listId, {required bool shared, String? onlyAssignedTo}) {
    final bottom = scrollEndSpace(context);

    // In the single column the box is a sliver; its header row carries `box-<quadrant>`.
    Widget box(Quadrant q, {required bool scrollable}) => QuadrantBox(
          key: scrollable ? Key('box-${q.name}') : Key('box-sliver-${q.name}'),
          app: app,
          listId: listId,
          quadrant: q,
          scrollable: scrollable,
          onlyAssignedTo: onlyAssignedTo,
        );

    return Scaffold(
      body: GlassScope(
        child: SafeArea(
          bottom: false,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, _gap),
                child: ListTabs(app: app),
              ),
              // "Assigned to me", only while a shared list is selected.
              if (shared)
                const Padding(
                  padding: EdgeInsets.fromLTRB(12, 0, 12, _gap),
                  child: Align(alignment: AlignmentDirectional.centerStart, child: AssignedToMeChip()),
                ),
              Expanded(
                child: LayoutBuilder(builder: (context, constraints) {
                  // The height check keeps a landscape phone from squeezing
                  // the boxes below their header.
                  final grid = constraints.maxWidth >= 360 &&
                      MediaQuery.textScalerOf(context).scale(1) <= 1.3 &&
                      constraints.maxHeight - bottom >= 2 * _minGridBox + _gap;
                  if (grid) {
                    Widget row(Quadrant a, Quadrant b) => Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(child: box(a, scrollable: true)),
                              const SizedBox(width: _gap),
                              Expanded(child: box(b, scrollable: true)),
                            ],
                          ),
                        );
                    return Padding(
                      padding: EdgeInsets.fromLTRB(12, 0, 12, bottom),
                      child: Column(
                        children: [
                          row(Quadrant.doNow, Quadrant.plan),
                          const SizedBox(height: _gap),
                          row(Quadrant.delegate, Quadrant.later),
                        ],
                      ),
                    );
                  }
                  // Each box is a sliver section: only the rows on screen are built.
                  return CustomScrollView(
                    key: const Key('matrix-scroll'),
                    slivers: [
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(12, 0, 12, bottom),
                        sliver: SliverMainAxisGroup(
                          slivers: [
                            for (final q in Quadrant.values)
                              SliverPadding(
                                key: ValueKey(q),
                                padding: const EdgeInsets.only(bottom: _gap),
                                sliver: box(q, scrollable: false),
                              ),
                          ],
                        ),
                      ),
                    ],
                  );
                }),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

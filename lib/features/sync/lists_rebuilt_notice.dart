import 'package:flutter/material.dart';

import '../../l10n/strings.dart';
import '../../state/app_controller.dart';

/// Whether [app]'s lists document could not be read at launch: it was
/// backed up and the lists rebuilt (third final fix wave F1).
bool listsRebuilt(AppController app) => app.unreadableSlices.contains(Slice.lists);

/// The information row that says the lists were rebuilt; shown in
/// Settings and in Settings > iCloud, whether sync is on or not.
class ListsRebuiltNotice extends StatelessWidget {
  const ListsRebuiltNotice({super.key = const Key('lists-rebuilt')});

  @override
  Widget build(BuildContext context) => ListTile(
        leading: const Icon(Icons.info_outline_rounded),
        title: Text(S.of(context).listsRebuiltNotice),
      );
}

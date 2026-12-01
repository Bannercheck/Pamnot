import 'package:flutter/material.dart';

import '../../theme/pamnot_theme.dart' show pastels;
import 'share_models.dart';

/// A participant's round badge: their initials on their colour
/// ([Participant.colorIndex] in [pastels]). Decoration only: it is not a
/// tap target, and the widget that shows it says who it is.
class AssigneeAvatar extends StatelessWidget {
  const AssigneeAvatar({super.key, required this.participant, this.size = 24});

  final Participant participant;
  final double size;

  /// The initials' colour, the same in both themes: at least 4.5:1 on every
  /// pastel accent.
  static const ink = Color(0xFF1C1B1F);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: pastels[participant.colorIndex].accent, shape: BoxShape.circle),
        // The circle keeps its size at large text; the letters shrink to fit.
        child: Padding(
          padding: EdgeInsets.all(size * 0.12),
          child: FittedBox(
            child: Text(
              participant.initials,
              maxLines: 1,
              textScaler: TextScaler.noScaling,
              style: t.textTheme.labelSmall?.copyWith(color: ink, fontWeight: FontWeight.w700, fontSize: size * 0.42),
            ),
          ),
        ),
      ),
    );
  }
}

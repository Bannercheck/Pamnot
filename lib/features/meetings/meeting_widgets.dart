/// Small pieces of the meeting screens: the clock text, the level bar,
/// warning strips and live transcript paragraphs.
library;

import 'package:flutter/material.dart';

import '../../ui/common/soft.dart';

/// "42:05" or "1:02:03".
String meetingClock(Duration d) {
  String two(int n) => n.toString().padLeft(2, '0');
  final h = d.inHours, m = d.inMinutes % 60, sec = d.inSeconds % 60;
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
}

/// The input level. Hidden from VoiceOver; without animation under Reduce
/// Motion.
class MeetingLevelBar extends StatelessWidget {
  const MeetingLevelBar({super.key, required this.level});

  final double level;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: Container(
        key: const Key('meeting-level'),
        height: 8,
        decoration: BoxDecoration(color: c.surfaceContainerHighest, borderRadius: BorderRadius.circular(4)),
        alignment: Alignment.centerLeft,
        child: AnimatedFractionallySizedBox(
          duration: motion(context, const Duration(milliseconds: 120)),
          widthFactor: level.clamp(0.0, 1.0),
          heightFactor: 1,
          child: DecoratedBox(
            decoration: BoxDecoration(color: c.primary, borderRadius: BorderRadius.circular(4)),
          ),
        ),
      ),
    );
  }
}

/// A warning strip: an icon and its text, never colour alone.
class MeetingNotice extends StatelessWidget {
  const MeetingNotice({super.key, required this.icon, required this.text, this.onTap});

  final IconData icon;
  final String text;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = t.colorScheme;
    return Material(
      color: c.secondaryContainer,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Icon(icon, color: c.onSecondaryContainer),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(text, style: t.textTheme.bodyMedium?.copyWith(color: c.onSecondaryContainer)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One paragraph of the live transcript; the paragraph still being heard
/// has no [start] and is shown lighter.
class LiveParagraph extends StatelessWidget {
  const LiveParagraph({super.key, this.start, required this.text});

  final Duration? start;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final at = start;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (at != null)
            Text(meetingClock(at), style: t.textTheme.labelMedium?.copyWith(color: t.colorScheme.onSurfaceVariant)),
          Text(
            text,
            style: at == null
                ? t.textTheme.bodyLarge?.copyWith(color: t.colorScheme.onSurfaceVariant, fontStyle: FontStyle.italic)
                : t.textTheme.bodyLarge,
          ),
        ],
      ),
    );
  }
}

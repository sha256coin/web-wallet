import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/s256_theme.dart';

/// "LAST SYNC 14:05:09", with a small sign while it is being updated, or what
/// could not be refreshed.
class SyncLine extends StatelessWidget {
  final DateTime? lastSync;
  final bool updating;
  final String? problem;
  const SyncLine({super.key, required this.lastSync, required this.updating, this.problem});

  static String label(DateTime at, DateTime now) =>
      DateFormat(DateUtils.isSameDay(at, now) ? 'HH:mm:ss' : 'd MMM HH:mm', 'en_US').format(at);

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(
      fontFamily: S256Theme.mono,
      color: S256Colors.textLight,
      fontSize: 10,
      letterSpacing: 1,
    );
    final at = lastSync;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      children: [
        if (at != null) Text('LAST SYNC ${label(at, DateTime.now())}', style: style),
        if (updating) ...const [
          SizedBox(
            width: 9,
            height: 9,
            child: CircularProgressIndicator(strokeWidth: 1.5, color: S256Colors.accent),
          ),
          Text('UPDATING', style: style),
        ] else if (problem case final text?)
          Text(text.toUpperCase(), style: style.copyWith(color: S256Colors.accent)),
      ],
    );
  }
}

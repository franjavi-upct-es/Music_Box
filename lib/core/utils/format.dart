/// Small, dependency-free formatters (English only, per project decision).
abstract final class Fmt {
  static const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  /// 2:43, 0:05, 28:00
  static String duration(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  /// 6 h 40 min / 48 min
  static String longDuration(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    if (h == 0) return '$m min';
    return m == 0 ? '$h h' : '$h h $m min';
  }

  /// 09:42
  static String clock(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  /// "Today 09:42", "Yesterday 21:30", "Mon 18:05", "12 Nov"
  static String dayAndTime(DateTime t, DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(t.year, t.month, t.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return 'Today ${clock(t)}';
    if (diff == 1) return 'Yesterday ${clock(t)}';
    if (diff > 1 && diff < 7) return '${_weekdays[t.weekday - 1]} ${clock(t)}';
    if (diff < 0 && diff > -7) return '${_weekdays[t.weekday - 1]} ${clock(t)}';
    return '${t.day} ${_months[t.month - 1]}';
  }

  /// "Sun 23 Nov"
  static String shortDate(DateTime t) => '${_weekdays[t.weekday - 1]} ${t.day} ${_months[t.month - 1]}';

  /// "in 4 h", "in 25 min", "tomorrow"
  static String relativeFuture(DateTime t, DateTime now) {
    final diff = t.difference(now);
    if (diff.inMinutes < 60) return 'in ${diff.inMinutes.clamp(1, 59)} min';
    if (diff.inHours < 24 && t.day == now.day) return 'in ${diff.inHours} h';
    return 'tomorrow';
  }

  /// "Today at 16:30", "Tomorrow at 09:00", "Mon at 09:00", "24 Nov at 09:00"
  static String nextRun(DateTime t, DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    final days = DateTime(t.year, t.month, t.day).difference(today).inDays;
    final when = switch (days) {
      0 => 'Today',
      1 => 'Tomorrow',
      < 7 => _weekdays[t.weekday - 1],
      _ => '${t.day} ${_months[t.month - 1]}',
    };
    return '$when at ${clock(t)}';
  }

  /// "Good morning" / "Good afternoon" / "Good evening"
  static String greeting(DateTime now) {
    if (now.hour < 12) return 'Good morning';
    if (now.hour < 19) return 'Good afternoon';
    return 'Good evening';
  }

  static String gb(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);

  /// A storage size given in GB, with its unit: "8 GB", "2.1 GB", "1.8 MB".
  /// The ESP32 box has about 2 MB for audio, which "0.0 GB" would hide.
  static String storage(double gigabytes) {
    if (gigabytes >= 1) return '${gb(gigabytes)} GB';
    final mb = gigabytes * 1000;
    if (mb >= 10) return '${mb.round()} MB';
    if (mb <= 0) return '0 MB';
    return '${mb.toStringAsFixed(1)} MB';
  }
}

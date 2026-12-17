/// Categories for Receiver session activity & command audit logs.
enum SessionLogCategory {
  session('SESSION'),
  security('SECURITY'),
  input('INPUT'),
  sync('SYNC'),
  file('FILE'),
  mirror('MIRROR');

  const SessionLogCategory(this.label);
  final String label;
}

/// Immutable entry recorded by the Receiver during a connected session.
class SessionLogEntry {
  const SessionLogEntry({
    required this.timestamp,
    required this.category,
    required this.action,
    this.detail = '',
    this.count = 1,
  });

  final DateTime timestamp;
  final SessionLogCategory category;
  final String action;
  final String detail;
  final int count;

  SessionLogEntry incremented({
    required DateTime timestamp,
    required String detail,
  }) {
    return SessionLogEntry(
      timestamp: timestamp,
      category: category,
      action: action,
      detail: detail,
      count: count + 1,
    );
  }

  String formatLine() {
    final hh = timestamp.hour.toString().padLeft(2, '0');
    final mm = timestamp.minute.toString().padLeft(2, '0');
    final ss = timestamp.second.toString().padLeft(2, '0');
    final countPart = count > 1 ? ' (x$count)' : '';
    final detailPart = detail.isEmpty ? '' : ' — $detail';
    return '[$hh:$mm:$ss] [${category.label}] $action$countPart$detailPart';
  }
}

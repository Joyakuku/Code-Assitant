// DateTime.tryParse normalizes impossible dates. Validate the calendar day
// first, and require the source to specify a zone rather than assuming local.
final _iso = RegExp(
  r'^(\d{4})-(\d\d)-(\d\d)T([01]\d|2[0-3]):[0-5]\d(?::[0-5]\d(?:\.\d+)?)?(?:Z|[+-](?:[01]\d|2[0-3]):[0-5]\d)$',
);

DateTime? zonedInstant(String value) {
  if (value.length > 64) return null;
  final parts = _iso.firstMatch(value);
  if (parts == null || parts.end != value.length) return null;
  final month = int.parse(parts[2]!);
  final day = int.parse(parts[3]!);
  if (month < 1 ||
      month > 12 ||
      day < 1 ||
      day > DateTime.utc(int.parse(parts[1]!), month + 1, 0).day) {
    return null;
  }
  return DateTime.tryParse(value);
}

typedef TurnInstant = ({int millis, bool relative});

// Desktop headers may carry Unix seconds, the native index milliseconds,
// and replayed turns an explicit ISO instant. Small relative millisecond
// clocks can only be compared with other relative clocks in that turn.
TurnInstant? turnInstant(Object value) {
  if (value is String) {
    final millis = zonedInstant(value)?.millisecondsSinceEpoch;
    return millis == null || millis <= 0
        ? null
        : (millis: millis, relative: false);
  }
  if (value is! num ||
      !value.isFinite ||
      value < 1 ||
      value > 253402300799999) {
    return null;
  }
  final relative = value < 1000000000;
  final seconds = !relative && value < 10000000000;
  return (
    millis: seconds ? (value * 1000).round() : value.toInt(),
    relative: relative,
  );
}

import 'activity_copy.dart';
import 'transport.dart';

// Preserve the original body offsets. A preview or page may end midway
// through the command, the two newlines, or the output.
Map<ActivityPart, String>? activityFragments(Json row, {Json? page}) {
  final source = ActivityText(row);
  if (!source.split || source.choices.isEmpty) return null;
  final text = str((page ?? row)['text']);
  final runes = text.runes;
  final start = page == null ? 0 : page['offset'];
  final end = source.length as int, output = source.offset as int;
  if (start is! int ||
      start < 0 ||
      page != null &&
          (page['activityInputLength'] != end ||
              page['activityOutputOffset'] != output ||
              page['key'] != row['key'] ||
              page['version'] != row['version'] ||
              page['turnId'] != null && page['turnId'] != row['turnId'] ||
              page['bodyLength'] is! int)) {
    return null;
  }
  final length = runes.length, stop = start + length;
  final total = page != null
      ? page['bodyLength'] as int
      : row['truncated'] == true
      ? null
      : length;
  if (total != null &&
      (stop > total ||
          output > total ||
          output == end && end > 0 && total != end ||
          output > end && output == total)) {
    return null;
  }
  String fragment(int a, int b) => String.fromCharCodes(
    runes
        .skip((a - start).clamp(0, length))
        .take((b.clamp(start, stop) - a.clamp(start, stop)).clamp(0, length)),
  );
  if (fragment(end, output).runes.any((r) => r != 10)) return null;
  return {
    if (start < end && length > 0) ActivityPart.input: fragment(start, end),
    if (stop > output && length > 0)
      ActivityPart.output: fragment(output, stop),
  };
}

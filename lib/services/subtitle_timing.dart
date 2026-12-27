import 'dart:convert';

/// Where a subtitle file's events start and end.
class SubtitleSpan {
  const SubtitleSpan({required this.firstStartMs, required this.lastEndMs, required this.eventCount, int? tailEndMs})
    : tailEndMs = tailEndMs ?? lastEndMs;

  final int firstStartMs;
  final int lastEndMs;

  /// Where the third-latest event ends.
  ///
  /// Subtitle files are routinely signed with an advert or a credit parked at
  /// an arbitrary time, often long after the film. One or two of those must
  /// not speak for the timing of the whole file.
  final int tailEndMs;
  final int eventCount;
}

/// Reads the timestamps out of a subtitle file, and nothing else.
///
/// Only the span matters here: where the first line appears and where the last
/// one leaves. That is enough to tell a subtitle authored against one frame
/// rate from one authored against another, and it avoids carrying a subtitle
/// parser around for text nobody displays from this path.
///
/// Handles the three formats a server hands out as text — SubRip, WebVTT and
/// SubStation Alpha. Anything else returns null rather than a guess.
SubtitleSpan? parseSubtitleSpan(String content) {
  if (content.isEmpty) return null;

  final events = <({int start, int end})>[];
  for (final line in const LineSplitter().convert(content)) {
    final event = _parseSubRipOrVtt(line) ?? _parseSubStationAlpha(line);
    if (event != null) events.add(event);
  }
  if (events.isEmpty) return null;

  var firstStart = events.first.start;
  for (final event in events) {
    if (event.start < firstStart) firstStart = event.start;
  }
  final ends = [for (final event in events) event.end]..sort();

  return SubtitleSpan(
    firstStartMs: firstStart,
    lastEndMs: ends.last,
    tailEndMs: ends[ends.length > 3 ? ends.length - 3 : 0],
    eventCount: events.length,
  );
}

/// `00:01:02,500 --> 00:01:05,000`, with either separator: WebVTT writes the
/// fraction with a dot and may leave the hour off entirely.
final RegExp _subRipPattern = RegExp(
  r'(\d{1,2}):(\d{2}):(\d{2})[.,](\d{1,3})\s*-->\s*(\d{1,2}):(\d{2}):(\d{2})[.,](\d{1,3})',
);

/// `Dialogue: 0,0:01:02.50,0:01:05.00,Default,...` — centiseconds, one-digit
/// hour, and the same line carries both ends.
final RegExp _assPattern = RegExp(
  r'^(?:Dialogue|Comment)\s*:[^,]*,\s*(\d):(\d{2}):(\d{2})[.,](\d{2})\s*,\s*(\d):(\d{2}):(\d{2})[.,](\d{2})\s*,',
);

({int start, int end})? _parseSubRipOrVtt(String line) {
  final match = _subRipPattern.firstMatch(line);
  if (match == null) return null;
  return (
    start: _ms(match.group(1)!, match.group(2)!, match.group(3)!, match.group(4)!.padRight(3, '0')),
    end: _ms(match.group(5)!, match.group(6)!, match.group(7)!, match.group(8)!.padRight(3, '0')),
  );
}

({int start, int end})? _parseSubStationAlpha(String line) {
  final match = _assPattern.firstMatch(line);
  if (match == null) return null;
  return (
    start: _ms(match.group(1)!, match.group(2)!, match.group(3)!, '${match.group(4)!}0'),
    end: _ms(match.group(5)!, match.group(6)!, match.group(7)!, '${match.group(8)!}0'),
  );
}

int _ms(String hours, String minutes, String seconds, String millis) =>
    int.parse(hours) * 3600000 + int.parse(minutes) * 60000 + int.parse(seconds) * 1000 + int.parse(millis);

/// One line of dialogue and when it is on screen.
typedef SubtitleCue = ({int startMs, int endMs});

/// Sound descriptions, speaker tags and lyrics: `[door slams]`, `(sighs)`,
/// `♪ la la ♪`. Nobody is speaking a line of the script while they show.
final RegExp _notSpokenPattern = RegExp(r'\[[^\]]*\]|\([^)]*\)|♪[^♪]*♪?');
final RegExp _markupPattern = RegExp(r'<[^>]*>|\{[^}]*\}');
final RegExp _wordPattern = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// The stretches during which [content] shows somebody speaking, in order and
/// without overlaps. Empty when the format is not one of the text formats.
List<SubtitleCue> parseSpokenCues(String content) {
  final cues = <SubtitleCue>[];
  ({int start, int end})? open;
  final text = StringBuffer();

  void close() {
    final event = open;
    open = null;
    final spoken = text.toString().replaceAll(_markupPattern, '').replaceAll(_notSpokenPattern, '');
    text.clear();
    if (event == null || event.end <= event.start || !_wordPattern.hasMatch(spoken)) return;
    // A line left standing long after it was said says nothing about speech.
    final end = event.end - event.start > 8000 ? event.start + 8000 : event.end;
    cues.add((startMs: event.start, endMs: end));
  }

  for (final line in const LineSplitter().convert(content)) {
    final block = _parseSubRipOrVtt(line);
    if (block != null) {
      close();
      open = block;
      continue;
    }
    final event = _parseSubStationAlpha(line);
    if (event != null) {
      close();
      if (line.startsWith('Comment')) continue;
      open = event;
      // The text is the tenth field and may itself contain commas.
      text.write(line.split(',').skip(9).join(','));
      close();
      continue;
    }
    if (line.trim().isEmpty) {
      close();
    } else if (open != null) {
      text.writeln(line);
    }
  }
  close();

  cues.sort((a, b) => a.startMs.compareTo(b.startMs));
  final merged = <SubtitleCue>[];
  for (final cue in cues) {
    if (merged.isNotEmpty && cue.startMs <= merged.last.endMs) {
      final last = merged.removeLast();
      merged.add((startMs: last.startMs, endMs: cue.endMs > last.endMs ? cue.endMs : last.endMs));
    } else {
      merged.add(cue);
    }
  }
  return merged;
}

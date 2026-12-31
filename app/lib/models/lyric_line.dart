class LyricLine {
  final Duration? time;
  final String text;

  const LyricLine({required this.text, this.time});
}

class ParsedLyrics {
  final List<LyricLine> lines;
  final bool isSynced;

  const ParsedLyrics({required this.lines, required this.isSynced});

  int activeIndexAt(Duration position) {
    if (lines.isEmpty || !isSynced) return 0;
    int active = 0;
    for (int i = 0; i < lines.length; i++) {
      final t = lines[i].time;
      if (t != null && t <= position) {
        active = i;
      } else if (t != null && t > position) {
        break;
      }
    }
    return active;
  }

  static final RegExp _timeTagRegex =
      RegExp(r'\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]');
  static final RegExp _metaTagRegex = RegExp(r'^\[[a-zA-Z]+:.*\]$');

  static ParsedLyrics parse(String raw) {
    final synced = <LyricLine>[];
    final plain = <LyricLine>[];

    for (final rawLine in raw.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      final matches = _timeTagRegex.allMatches(line).toList();
      if (matches.isNotEmpty) {
        final text = line.replaceAll(_timeTagRegex, '').trim();
        if (text.isEmpty) continue;
        for (final m in matches) {
          final min = int.tryParse(m.group(1) ?? '0') ?? 0;
          final sec = int.tryParse(m.group(2) ?? '0') ?? 0;
          final fracStr = m.group(3) ?? '0';
          int ms;
          if (fracStr.length == 1) {
            ms = (int.tryParse(fracStr) ?? 0) * 100;
          } else if (fracStr.length == 2) {
            ms = (int.tryParse(fracStr) ?? 0) * 10;
          } else {
            ms = int.tryParse(fracStr.substring(0, 3)) ?? 0;
          }
          synced.add(
            LyricLine(
              time: Duration(minutes: min, seconds: sec, milliseconds: ms),
              text: text,
            ),
          );
        }
      } else if (!_metaTagRegex.hasMatch(line)) {
        plain.add(LyricLine(text: line));
      }
    }

    if (synced.isNotEmpty) {
      synced.sort((a, b) => a.time!.compareTo(b.time!));
      return ParsedLyrics(lines: synced, isSynced: true);
    }
    return ParsedLyrics(lines: plain, isSynced: false);
  }
}

class Song {
  final String id;
  final String title;
  final String artist;
  final String url;
  final String? lyricUrl;
  final int durationSeconds;

  const Song({
    required this.id,
    required this.title,
    required this.url,
    this.lyricUrl,
    this.artist = '经典红歌',
    this.durationSeconds = 0,
  });

  factory Song.fromJson(Map<String, dynamic> json) {
    final rawLyric = json['lyricUrl']?.toString().trim();
    return Song(
      id: (json['id'] ?? json['title'] ?? '').toString(),
      title: (json['title'] ?? '未命名歌曲').toString(),
      artist: (json['artist'] ?? '经典红歌').toString(),
      url: (json['url'] ?? '').toString(),
      lyricUrl: (rawLyric != null && rawLyric.isNotEmpty) ? rawLyric : null,
      durationSeconds: (json['duration'] is num)
          ? (json['duration'] as num).toInt()
          : 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artist': artist,
        'url': url,
        if (lyricUrl != null) 'lyricUrl': lyricUrl,
        'duration': durationSeconds,
      };
}

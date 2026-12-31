class Song {
  final String id;
  final String title;
  final String artist;
  final String url;
  final int durationSeconds;

  const Song({
    required this.id,
    required this.title,
    required this.url,
    this.artist = '经典红歌',
    this.durationSeconds = 0,
  });

  factory Song.fromJson(Map<String, dynamic> json) {
    return Song(
      id: (json['id'] ?? json['title'] ?? '').toString(),
      title: (json['title'] ?? '未命名歌曲').toString(),
      artist: (json['artist'] ?? '经典红歌').toString(),
      url: (json['url'] ?? '').toString(),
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
        'duration': durationSeconds,
      };
}

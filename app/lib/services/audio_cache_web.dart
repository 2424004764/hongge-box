import '../models/song.dart';
import 'audio_cache_service.dart';

class WebAudioCacheService implements AudioCacheService {
  @override
  bool get isSupported => false;

  @override
  Future<String?> getLocalPath(Song song) async => null;

  @override
  Future<Set<String>> getCachedSongIds(List<Song> songs) async => <String>{};

  @override
  Future<String?> cacheSong(
    Song song, {
    CacheProgressCallback? onProgress,
  }) async =>
      null;

  @override
  Future<String?> getCachedLyricText(Song song) async => null;

  @override
  Future<String?> cacheLyric(Song song) async => null;

  @override
  Future<int> getTotalCacheBytes() async => 0;

  @override
  Future<void> clearCache() async {}
}

AudioCacheService createPlatformAudioCache() => WebAudioCacheService();

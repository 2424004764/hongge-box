import '../models/song.dart';
import 'audio_cache_web.dart' if (dart.library.io) 'audio_cache_io.dart'
    as impl;

abstract class AudioCacheService {
  bool get isSupported;

  /// 如果歌曲已缓存到本地，返回本地文件路径；否则返回 null
  Future<String?> getLocalPath(Song song);

  /// 批量查询歌单中已缓存的歌曲 ID 集合
  Future<Set<String>> getCachedSongIds(List<Song> songs);

  /// 下载并缓存单首歌曲（同时顺手缓存同名歌词），返回本地音频路径
  Future<String?> cacheSong(Song song);

  /// 读取本地离线缓存的歌词文本
  Future<String?> getCachedLyricText(Song song);

  /// 下载并缓存歌词文本到本地
  Future<String?> cacheLyric(Song song);

  /// 获取已缓存音频总大小（字节）
  Future<int> getTotalCacheBytes();

  /// 清空所有本地缓存音频与歌词
  Future<void> clearCache();
}

AudioCacheService createAudioCacheService() => impl.createPlatformAudioCache();

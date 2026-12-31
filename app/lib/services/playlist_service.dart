import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/song.dart';

class AppConfig {
  static const String r2BaseUrl = 'https://hongge-audio.fologde.com';
  static const String playlistUrl = '$r2BaseUrl/playlist.json';
}

class PlaylistResult {
  final List<Song> songs;
  final bool isDemo;
  final String? notice;

  const PlaylistResult({
    required this.songs,
    this.isDemo = false,
    this.notice,
  });
}

class PlaylistService {
  static const String _cacheKey = 'cached_playlist_v1';

  /// 示例歌单：当 R2 尚未上传 playlist.json 时用于预览界面效果
  static const List<Song> demoSongs = [
    Song(id: 'demo-1', title: '东方红', artist: '经典红歌（示例）', url: ''),
    Song(id: 'demo-2', title: '太阳最红毛主席最亲', artist: '经典红歌（示例）', url: ''),
    Song(id: 'demo-3', title: '北京的金山上', artist: '经典红歌（示例）', url: ''),
    Song(id: 'demo-4', title: '歌唱祖国', artist: '经典红歌（示例）', url: ''),
    Song(id: 'demo-5', title: '南泥湾', artist: '经典红歌（示例）', url: ''),
    Song(id: 'demo-6', title: '我的祖国', artist: '经典红歌（示例）', url: ''),
    Song(id: 'demo-7', title: '唱支山歌给党听', artist: '经典红歌（示例）', url: ''),
    Song(id: 'demo-8', title: '英雄赞歌', artist: '经典红歌（示例）', url: ''),
  ];

  Future<List<Song>> loadCachedPlaylist() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_cacheKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      return _parseSongs(decoded);
    } catch (_) {
      return [];
    }
  }

  Future<PlaylistResult> fetchCloudPlaylist() async {
    try {
      final uri = Uri.parse(
        '${AppConfig.playlistUrl}?t=${DateTime.now().millisecondsSinceEpoch}',
      );
      final response = await http.get(uri).timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        final body = utf8.decode(response.bodyBytes);
        final decoded = jsonDecode(body);
        final songs = _parseSongs(decoded);
        if (songs.isNotEmpty) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_cacheKey, body);
          return PlaylistResult(songs: songs);
        }
        return const PlaylistResult(
          songs: demoSongs,
          isDemo: true,
          notice: '云端歌单为空，当前显示示例曲目',
        );
      }
      return const PlaylistResult(
        songs: demoSongs,
        isDemo: true,
        notice: '云端尚未上传歌单（playlist.json），当前为界面预览模式',
      );
    } catch (_) {
      final cached = await loadCachedPlaylist();
      if (cached.isNotEmpty) {
        return PlaylistResult(
          songs: cached,
          notice: '网络较慢，已加载本地缓存歌单',
        );
      }
      return const PlaylistResult(
        songs: demoSongs,
        isDemo: true,
        notice: '暂未获取到云端歌单，当前为界面预览模式',
      );
    }
  }

  List<Song> _parseSongs(dynamic decoded) {
    final List<dynamic> items;
    if (decoded is List) {
      items = decoded;
    } else if (decoded is Map && decoded['songs'] is List) {
      items = decoded['songs'] as List<dynamic>;
    } else {
      return [];
    }

    return items
        .whereType<Map>()
        .map((e) => Song.fromJson(Map<String, dynamic>.from(e)))
        .where((s) => s.title.isNotEmpty)
        .toList();
  }
}

import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import '../models/song.dart';
import 'audio_cache_service.dart';

class IoAudioCacheService implements AudioCacheService {
  Directory? _cacheDir;
  final Map<String, Future<String?>> _inFlight = {};

  @override
  bool get isSupported => true;

  Future<Directory> _getCacheDir() async {
    if (_cacheDir != null) return _cacheDir!;
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/hongge_audio_cache');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cacheDir = dir;
    return dir;
  }

  String _safeBaseName(Song song) {
    return song.id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
  }

  @override
  Future<String?> getLocalPath(Song song) async {
    if (song.url.isEmpty) return null;
    final dir = await _getCacheDir();
    final file = File('${dir.path}/${_safeBaseName(song)}.audio');
    if (await file.exists() && await file.length() > 0) {
      return file.path;
    }
    return null;
  }

  @override
  Future<Set<String>> getCachedSongIds(List<Song> songs) async {
    final result = <String>{};
    final dir = await _getCacheDir();
    for (final song in songs) {
      if (song.url.isEmpty) continue;
      final file = File('${dir.path}/${_safeBaseName(song)}.audio');
      if (await file.exists() && await file.length() > 0) {
        result.add(song.id);
      }
    }
    return result;
  }

  @override
  Future<String?> cacheSong(Song song) async {
    if (song.url.isEmpty) return null;
    // 顺手缓存歌词（如有）
    if (song.lyricUrl != null) {
      cacheLyric(song);
    }

    final existing = await getLocalPath(song);
    if (existing != null) return existing;

    final running = _inFlight[song.id];
    if (running != null) return running;

    final future = _downloadSong(song);
    _inFlight[song.id] = future;
    try {
      return await future;
    } finally {
      _inFlight.remove(song.id);
    }
  }

  @override
  Future<String?> getCachedLyricText(Song song) async {
    if (song.lyricUrl == null || song.lyricUrl!.isEmpty) return null;
    final dir = await _getCacheDir();
    final file = File('${dir.path}/${_safeBaseName(song)}.lrc');
    if (await file.exists() && await file.length() > 0) {
      try {
        return await file.readAsString(encoding: utf8);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  @override
  Future<String?> cacheLyric(Song song) async {
    final url = song.lyricUrl;
    if (url == null || url.isEmpty) return null;
    final existing = await getCachedLyricText(song);
    if (existing != null) return existing;
    try {
      final resp =
          await http.get(Uri.parse(url)).timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return null;
      final text = utf8.decode(resp.bodyBytes, allowMalformed: true);
      if (text.trim().isEmpty) return null;
      final dir = await _getCacheDir();
      final file = File('${dir.path}/${_safeBaseName(song)}.lrc');
      await file.writeAsString(text, encoding: utf8);
      return text;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _downloadSong(Song song) async {
    final dir = await _getCacheDir();
    final finalPath = '${dir.path}/${_safeBaseName(song)}.audio';
    final partFile = File('$finalPath.part');
    final client = http.Client();
    IOSink? sink;
    try {
      final request = http.Request('GET', Uri.parse(song.url));
      final response =
          await client.send(request).timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) {
        return null;
      }
      sink = partFile.openWrite();
      await for (final chunk in response.stream) {
        sink.add(chunk);
      }
      await sink.flush();
      await sink.close();
      sink = null;

      if (await partFile.length() == 0) {
        await partFile.delete();
        return null;
      }
      final saved = await partFile.rename(finalPath);
      return saved.path;
    } catch (_) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await partFile.exists()) {
          await partFile.delete();
        }
      } catch (_) {}
      return null;
    } finally {
      client.close();
    }
  }

  @override
  Future<int> getTotalCacheBytes() async {
    final dir = await _getCacheDir();
    int total = 0;
    await for (final entity in dir.list()) {
      if (entity is File &&
          (entity.path.endsWith('.audio') || entity.path.endsWith('.lrc'))) {
        total += await entity.length();
      }
    }
    return total;
  }

  @override
  Future<void> clearCache() async {
    final dir = await _getCacheDir();
    if (await dir.exists()) {
      await for (final entity in dir.list()) {
        if (entity is File) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    }
  }
}

AudioCacheService createPlatformAudioCache() => IoAudioCacheService();

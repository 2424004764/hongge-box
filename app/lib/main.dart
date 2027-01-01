import 'dart:async';
import 'dart:convert';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'models/lyric_line.dart';
import 'models/song.dart';
import 'services/audio_cache_service.dart';
import 'services/playlist_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const HonggeBoxApp());
}

class HonggeBoxApp extends StatelessWidget {
  const HonggeBoxApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '红歌匣子',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFFFAF4E8),
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFFB71C1C),
          primary: const Color(0xFFB71C1C),
          secondary: const Color(0xFFD49B1A),
          surface: const Color(0xFFFFFCF6),
        ),
        fontFamilyFallback: const [
          'PingFang SC',
          'Hiragino Sans GB',
          'Microsoft YaHei',
          'Noto Sans CJK SC',
          'sans-serif',
        ],
      ),
      home: const PlayerHomePage(),
    );
  }
}

class PlayerHomePage extends StatefulWidget {
  const PlayerHomePage({super.key});

  @override
  State<PlayerHomePage> createState() => _PlayerHomePageState();
}

class _PlayerHomePageState extends State<PlayerHomePage>
    with WidgetsBindingObserver {
  static const String _prefLastSongId = 'last_song_id_v1';
  static const String _prefSingleLoop = 'single_loop_v1';
  static const String _prefPauseOnBackground = 'pause_on_background_v1';

  final AudioPlayer _player = AudioPlayer();
  final PlaylistService _playlistService = PlaylistService();
  final AudioCacheService _cacheService = createAudioCacheService();
  final ScrollController _listController = ScrollController();

  List<Song> _songs = const [];
  Set<String> _cachedSongIds = <String>{};
  final Map<String, ParsedLyrics> _lyricMemoryCache = {};
  ParsedLyrics? _currentLyrics;

  int _currentIndex = 0;
  bool _isDemo = false;
  bool _isLoadingList = true;
  bool _isSyncingCloud = true;
  bool _singleLoop = false;
  bool _pauseOnBackground = false;
  bool _isInBackground = false;
  bool _pausedByBackground = false;
  String? _notice;
  String? _playError;

  // 一键缓存全部状态
  bool _isDownloadingAll = false;
  bool _cancelDownloadAll = false;
  int _downloadDone = 0;
  int _downloadTotal = 0;
  String? _currentDownloadingSongId;
  final Map<String, double?> _songCacheProgress = <String, double?>{};

  // 定时关闭：0=关闭, 30=30分钟, 60=60分钟
  int _sleepMinutesSelected = 0;
  int _sleepRemainingSeconds = 0;
  Timer? _sleepTimer;

  StreamSubscription<PlayerState>? _playerStateSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration?>? _durationSub;

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _isPlaying = false;
  bool _isBuffering = false;

  Song? get _currentSong =>
      (_songs.isNotEmpty && _currentIndex >= 0 && _currentIndex < _songs.length)
          ? _songs[_currentIndex]
          : null;

  List<Song> get _playableSongs =>
      _songs.where((s) => s.url.isNotEmpty).toList();

  int get _uncachedCount => _playableSongs
      .where((s) => !_cachedSongIds.contains(s.id))
      .length;

  /// 全部下载完后自动隐藏；有未下载曲目时显示
  bool get _shouldShowCacheAllButton {
    if (_cacheService.isSupported) {
      return !_isDemo &&
          _playableSongs.isNotEmpty &&
          (_isDownloadingAll || _uncachedCount > 0);
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initAudioAndData();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final inBackground = state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached;
    _isInBackground = inBackground;

    if (inBackground) {
      if (_pauseOnBackground && (_player.playing || _isPlaying)) {
        _pausedByBackground = true;
        _player.pause();
      }
    } else if (state == AppLifecycleState.resumed) {
      if (_pausedByBackground) {
        _pausedByBackground = false;
        if (_pauseOnBackground && !_player.playing) {
          if (_player.audioSource != null) {
            _player.play();
          } else if (_currentSong != null && _currentSong!.url.isNotEmpty) {
            _loadAndPlayIndex(_currentIndex, autoPlay: true);
          }
        }
      }
    }
  }

  Future<void> _initAudioAndData() async {
    _playerStateSub = _player.playerStateStream.listen((state) {
      if (!mounted) return;
      final buffering = state.processingState == ProcessingState.loading ||
          state.processingState == ProcessingState.buffering;
      setState(() {
        _isPlaying = state.playing;
        _isBuffering = buffering;
      });
      if (state.processingState == ProcessingState.completed) {
        _handleSongCompleted();
      }
    });

    _positionSub = _player.positionStream.listen((pos) {
      if (!mounted) return;
      setState(() => _position = pos);
    });

    _durationSub = _player.durationStream.listen((dur) {
      if (!mounted) return;
      setState(() => _duration = dur ?? Duration.zero);
    });

    final prefs = await SharedPreferences.getInstance();
    final savedLoop = prefs.getBool(_prefSingleLoop) ?? false;
    final savedPauseOnBg = prefs.getBool(_prefPauseOnBackground) ?? false;
    final lastSongId = prefs.getString(_prefLastSongId);
    if (mounted) {
      setState(() {
        _singleLoop = savedLoop;
        _pauseOnBackground = savedPauseOnBg;
      });
    }

    if (!kIsWeb) {
      try {
        final session = await AudioSession.instance;
        await session.configure(const AudioSessionConfiguration.music());
      } catch (_) {}
    }

    // 1. 先读本地缓存歌单实现 0ms 冷启动展示
    final cached = await _playlistService.loadCachedPlaylist();
    if (cached.isNotEmpty && mounted) {
      final idx = _findSongIndex(cached, lastSongId);
      final cachedIds = await _cacheService.getCachedSongIds(cached);
      if (!mounted) return;
      setState(() {
        _songs = cached;
        _cachedSongIds = cachedIds;
        _currentIndex = idx;
        _isLoadingList = false;
      });
      _scrollToCurrentSong(animate: false);
      await _loadAndPlayIndex(idx, autoPlay: !kIsWeb);
    }

    // 2. 后台拉取最新云端歌单
    await _syncCloudPlaylist(lastSongId: lastSongId, isInitial: cached.isEmpty);
  }

  Future<void> _syncCloudPlaylist({
    String? lastSongId,
    bool isInitial = false,
  }) async {
    if (mounted) {
      setState(() => _isSyncingCloud = true);
    }
    final result = await _playlistService.fetchCloudPlaylist();
    if (!mounted) return;

    final targetId = _currentSong?.id ?? lastSongId;
    final idx = _findSongIndex(result.songs, targetId);
    final cachedIds = await _cacheService.getCachedSongIds(result.songs);
    if (!mounted) return;

    setState(() {
      _songs = result.songs;
      _cachedSongIds = cachedIds;
      _isDemo = result.isDemo;
      _notice = result.notice;
      _currentIndex = idx;
      _isLoadingList = false;
      _isSyncingCloud = false;
    });

    if (isInitial && result.songs.isNotEmpty) {
      _scrollToCurrentSong(animate: false);
      if (!result.isDemo) {
        await _loadAndPlayIndex(idx, autoPlay: !kIsWeb);
      } else {
        await _loadLyricsForSong(result.songs[idx]);
      }
    }
  }

  void _scrollToCurrentSong({bool animate = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_listController.hasClients || _songs.isEmpty) return;
      const double itemExtent = 84.0;
      final viewport = _listController.position.viewportDimension;
      final rawOffset =
          (_currentIndex * itemExtent) - (viewport / 2) + (itemExtent / 2);
      final target = rawOffset.clamp(
        0.0,
        _listController.position.maxScrollExtent,
      );
      if (animate) {
        _listController.animateTo(
          target,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic,
        );
      } else {
        _listController.jumpTo(target);
      }
    });
  }

  int _findSongIndex(List<Song> list, String? id) {
    if (list.isEmpty || id == null || id.isEmpty) return 0;
    final found = list.indexWhere((s) => s.id == id);
    return found >= 0 ? found : 0;
  }

  Future<void> _loadLyricsForSong(Song song) async {
    final cachedMem = _lyricMemoryCache[song.id];
    if (cachedMem != null) {
      if (mounted && _currentSong?.id == song.id) {
        setState(() => _currentLyrics = cachedMem);
      }
      return;
    }

    // 预览模式给第一首提供简短示例词方便看效果
    if (song.url.isEmpty) {
      if (song.id == 'demo-1') {
        final sample = ParsedLyrics.parse(
          '[00:00.00]东方红，太阳升\n[00:06.00]中国出了个毛泽东\n[00:12.00]他为人民谋幸福\n[00:18.00]呼儿嗨哟，他是人民大救星',
        );
        _lyricMemoryCache[song.id] = sample;
        if (mounted && _currentSong?.id == song.id) {
          setState(() => _currentLyrics = sample);
        }
      } else if (mounted && _currentSong?.id == song.id) {
        setState(() => _currentLyrics = null);
      }
      return;
    }

    final url = song.lyricUrl;
    if (url == null || url.isEmpty) {
      if (mounted && _currentSong?.id == song.id) {
        setState(() => _currentLyrics = null);
      }
      return;
    }

    String? rawText;
    // 1. 优先读手机本地离线缓存的歌词
    if (_cacheService.isSupported) {
      rawText = await _cacheService.getCachedLyricText(song);
    }
    // 2. 本地没有则从 R2 拉取并顺手缓存
    if (rawText == null) {
      if (_cacheService.isSupported) {
        rawText = await _cacheService.cacheLyric(song);
      } else {
        try {
          final resp = await http
              .get(Uri.parse(url))
              .timeout(const Duration(seconds: 8));
          if (resp.statusCode == 200) {
            rawText = utf8.decode(resp.bodyBytes, allowMalformed: true);
          }
        } catch (_) {}
      }
    }

    if (!mounted || _currentSong?.id != song.id) return;
    if (rawText != null && rawText.trim().isNotEmpty) {
      final parsed = ParsedLyrics.parse(rawText);
      if (parsed.lines.isNotEmpty) {
        _lyricMemoryCache[song.id] = parsed;
        setState(() => _currentLyrics = parsed);
        return;
      }
    }
    setState(() => _currentLyrics = null);
  }

  Future<void> _loadAndPlayIndex(int index, {bool autoPlay = true}) async {
    if (_songs.isEmpty) return;
    final safeIndex = index % _songs.length;
    final song = _songs[safeIndex];

    setState(() {
      _currentIndex = safeIndex;
      _playError = null;
      _position = Duration.zero;
      _duration = Duration.zero;
      _currentLyrics = _lyricMemoryCache[song.id];
    });

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefLastSongId, song.id);

    // 异步加载歌词，不阻塞音频秒播
    _loadLyricsForSong(song);

    if (song.url.isEmpty) {
      setState(() {
        _isPlaying = false;
        _playError = '当前是界面预览曲目，上传 MP3 到 R2 后即可直接播放';
      });
      return;
    }

    try {
      // 优先读取本地离线缓存（断网也能秒播）
      final localPath = await _cacheService.getLocalPath(song);
      if (localPath != null) {
        await _player.setFilePath(localPath);
      } else {
        await _player.setUrl(song.url);
        // 边播边存：后台顺手缓存到本地
        _autoCacheInBackground(song);
      }
      if (autoPlay) {
        if (_pauseOnBackground && _isInBackground) {
          _pausedByBackground = true;
        } else {
          _pausedByBackground = false;
          await _player.play();
        }
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isPlaying = false;
        _playError = '加载失败，请检查网络或点击下一首';
      });
    }
  }

  void _autoCacheInBackground(Song song) {
    if (!_cacheService.isSupported || _cachedSongIds.contains(song.id)) return;
    _cacheSongWithProgress(song);
  }

  Future<String?> _cacheSongWithProgress(Song song) async {
    if (!_cacheService.isSupported || _cachedSongIds.contains(song.id)) {
      return null;
    }
    if (mounted) {
      setState(() {
        _songCacheProgress[song.id] = 0.0;
      });
    }
    final saved = await _cacheService.cacheSong(
      song,
      onProgress: (progress) {
        if (!mounted) return;
        setState(() {
          _songCacheProgress[song.id] = progress;
        });
      },
    );
    if (!mounted) return saved;
    setState(() {
      _songCacheProgress.remove(song.id);
      if (saved != null) {
        _cachedSongIds = {..._cachedSongIds, song.id};
      }
    });
    return saved;
  }

  Future<void> _startOrStopCacheAll() async {
    if (_isDownloadingAll) {
      setState(() => _cancelDownloadAll = true);
      return;
    }

    final targets = _playableSongs
        .where((s) => !_cachedSongIds.contains(s.id))
        .toList();
    if (targets.isEmpty) return;

    setState(() {
      _isDownloadingAll = true;
      _cancelDownloadAll = false;
      _downloadDone = 0;
      _downloadTotal = targets.length;
      _currentDownloadingSongId = null;
    });

    for (final song in targets) {
      if (_cancelDownloadAll || !mounted) break;
      setState(() {
        _currentDownloadingSongId = song.id;
      });
      await _cacheSongWithProgress(song);
      if (!mounted) break;
      setState(() {
        _downloadDone += 1;
      });
    }

    if (!mounted) return;
    setState(() {
      _isDownloadingAll = false;
      _cancelDownloadAll = false;
      _currentDownloadingSongId = null;
    });
  }

  Future<void> _togglePlayPause() async {
    _pausedByBackground = false;
    final song = _currentSong;
    if (song == null) return;

    if (song.url.isEmpty) {
      setState(() {
        _playError = '当前是界面预览曲目，上传 MP3 到 R2 后即可直接播放';
      });
      return;
    }

    if (_player.playing) {
      await _player.pause();
    } else {
      if (_player.audioSource == null) {
        await _loadAndPlayIndex(_currentIndex, autoPlay: true);
      } else {
        await _player.play();
      }
    }
  }

  Future<void> _playPrevious() async {
    if (_songs.isEmpty) return;
    final prev = (_currentIndex - 1 + _songs.length) % _songs.length;
    await _loadAndPlayIndex(prev, autoPlay: true);
    _scrollToCurrentSong(animate: true);
  }

  Future<void> _playNext() async {
    if (_songs.isEmpty) return;
    final next = (_currentIndex + 1) % _songs.length;
    await _loadAndPlayIndex(next, autoPlay: true);
    _scrollToCurrentSong(animate: true);
  }

  Future<void> _handleSongCompleted() async {
    if (_songs.isEmpty) return;
    final shouldPlay = !(_pauseOnBackground && _isInBackground);
    if (!shouldPlay) {
      _pausedByBackground = true;
    }
    if (_singleLoop) {
      await _player.seek(Duration.zero);
      if (shouldPlay) {
        await _player.play();
      }
    } else {
      final next = (_currentIndex + 1) % _songs.length;
      await _loadAndPlayIndex(next, autoPlay: shouldPlay);
      _scrollToCurrentSong(animate: true);
    }
  }

  Future<void> _toggleLoopMode() async {
    final nextVal = !_singleLoop;
    setState(() => _singleLoop = nextVal);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefSingleLoop, nextVal);
  }

  Future<void> _setPauseOnBackground(bool value) async {
    if (!value) {
      _pausedByBackground = false;
    }
    setState(() => _pauseOnBackground = value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefPauseOnBackground, value);
  }

  void _cycleSleepTimer() {
    _sleepTimer?.cancel();
    int nextMinutes;
    if (_sleepMinutesSelected == 0) {
      nextMinutes = 30;
    } else if (_sleepMinutesSelected == 30) {
      nextMinutes = 60;
    } else {
      nextMinutes = 0;
    }

    setState(() {
      _sleepMinutesSelected = nextMinutes;
      _sleepRemainingSeconds = nextMinutes * 60;
    });

    if (nextMinutes > 0) {
      _sleepTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }
        if (_sleepRemainingSeconds <= 1) {
          timer.cancel();
          _pausedByBackground = false;
          _player.pause();
          setState(() {
            _sleepMinutesSelected = 0;
            _sleepRemainingSeconds = 0;
          });
        } else {
          setState(() => _sleepRemainingSeconds -= 1);
        }
      });
    }
  }

  void _openFullScreenLyrics() {
    final song = _currentSong;
    final lyrics = _currentLyrics;
    if (song == null || lyrics == null || lyrics.lines.isEmpty) return;

    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _FullScreenLyricsPage(
          songTitle: song.title,
          lyrics: lyrics,
          player: _player,
          onTogglePlay: _togglePlayPause,
        ),
      ),
    );
  }

  void _openSettingsSheet() {
    String? mbText;
    bool requestedBytes = false;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFFFFFCF6),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            if (!requestedBytes && _cacheService.isSupported) {
              requestedBytes = true;
              _cacheService.getTotalCacheBytes().then((bytes) {
                if (!ctx.mounted) return;
                setSheetState(() {
                  mbText = (bytes / (1024 * 1024)).toStringAsFixed(1);
                });
              }).catchError((_) {});
            }

            Future<void> togglePauseOnBg(bool nextVal) async {
              await _setPauseOnBackground(nextVal);
              setSheetState(() {});
            }

            return SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.settings_rounded,
                          color: Color(0xFFB71C1C),
                          size: 26,
                        ),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            '设置',
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF2C1E1A),
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '关闭',
                          onPressed: () => Navigator.of(ctx).pop(),
                          icon: const Icon(
                            Icons.close_rounded,
                            color: Color(0xFF6D5850),
                            size: 26,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Material(
                      color: const Color(0xFFFBF3E6),
                      borderRadius: BorderRadius.circular(16),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () => togglePauseOnBg(!_pauseOnBackground),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 14,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: const Color(0xFFEAD9BE)),
                          ),
                          child: Row(
                            children: [
                              const Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '回到后台运行时暂停音乐播放',
                                      style: TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold,
                                        color: Color(0xFF2C1E1A),
                                      ),
                                    ),
                                    SizedBox(height: 4),
                                    Text(
                                      '切回桌面、切换其他应用或锁屏时自动暂停，回到应用自动恢复播放',
                                      style: TextStyle(
                                        fontSize: 14,
                                        color: Color(0xFF6D5850),
                                        height: 1.4,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 12),
                              Switch(
                                value: _pauseOnBackground,
                                activeThumbColor: Colors.white,
                                activeTrackColor: const Color(0xFFB71C1C),
                                inactiveThumbColor: const Color(0xFF7A6359),
                                inactiveTrackColor: const Color(0xFFE8D9C5),
                                onChanged: togglePauseOnBg,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    const Divider(color: Color(0xFFEAD9BE), height: 1),
                    const SizedBox(height: 16),
                    const Text(
                      '家属维护',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF4A342B),
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      '云端歌单地址：\n${AppConfig.playlistUrl}',
                      style: TextStyle(
                        fontSize: 15,
                        color: Color(0xFF6D5850),
                        height: 1.5,
                      ),
                    ),
                    if (_cacheService.isSupported) ...[
                      const SizedBox(height: 10),
                      Text(
                        mbText == null
                            ? '本地离线缓存：已存 ${_cachedSongIds.length} / ${_playableSongs.length} 首'
                            : '本地离线缓存：已存 ${_cachedSongIds.length} / ${_playableSongs.length} 首（占用 $mbText MB）',
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF4A342B),
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    ElevatedButton.icon(
                      onPressed: () async {
                        Navigator.of(ctx).pop();
                        setState(() => _isLoadingList = true);
                        _lyricMemoryCache.clear();
                        await _syncCloudPlaylist(isInitial: true);
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFB71C1C),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      icon: const Icon(Icons.refresh, size: 24),
                      label: const Text(
                        '立即同步云端歌单',
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (_cacheService.isSupported &&
                        _cachedSongIds.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: () async {
                          Navigator.of(ctx).pop();
                          await _cacheService.clearCache();
                          _lyricMemoryCache.clear();
                          if (!mounted) return;
                          setState(() => _cachedSongIds = <String>{});
                        },
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFFB71C1C),
                          side: const BorderSide(color: Color(0xFFB71C1C)),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        icon: const Icon(Icons.delete_outline, size: 22),
                        label: const Text(
                          '清理本地离线缓存',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  String _formatDuration(Duration d) {
    final totalSeconds = d.inSeconds;
    final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancelDownloadAll = true;
    _sleepTimer?.cancel();
    _playerStateSub?.cancel();
    _positionSub?.cancel();
    _durationSub?.cancel();
    _player.dispose();
    _listController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final song = _currentSong;
    final maxMs = _duration.inMilliseconds > 0 ? _duration.inMilliseconds : 1;
    final curMs = _position.inMilliseconds.clamp(0, maxMs);

    final lyrics = _currentLyrics;
    String? currentLyricLine;
    String? nextLyricLine;
    if (lyrics != null && lyrics.lines.isNotEmpty) {
      final activeIdx = lyrics.activeIndexAt(_position);
      currentLyricLine = lyrics.lines[activeIdx].text;
      if (activeIdx + 1 < lyrics.lines.length) {
        nextLyricLine = lyrics.lines[activeIdx + 1].text;
      }
    }

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              children: [
                // 顶部复古红标题栏（点击右侧齿轮或长按标题栏弹出设置）
                GestureDetector(
                  onLongPress: _openSettingsSheet,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    decoration: const BoxDecoration(
                      color: Color(0xFFB71C1C),
                      border: Border(
                        bottom: BorderSide(
                          color: Color(0xFFD49B1A),
                          width: 3,
                        ),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.radio,
                          color: Color(0xFFFFE082),
                          size: 32,
                        ),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Text(
                            '红歌匣子',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 26,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                              letterSpacing: 2,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: const Color.fromRGBO(255, 255, 255, 0.18),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            _isBuffering
                                ? '加载中...'
                                : (_isPlaying ? '正在播放' : '已暂停'),
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFFFFF8E1),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Tooltip(
                          message: '设置',
                          child: Material(
                            color: const Color.fromRGBO(255, 255, 255, 0.18),
                            shape: const CircleBorder(),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: _openSettingsSheet,
                              child: const Padding(
                                padding: EdgeInsets.all(7),
                                child: Icon(
                                  Icons.settings_rounded,
                                  color: Color(0xFFFFF8E1),
                                  size: 22,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // 每次进入/同步云端歌单时显示明确 Loading 提示条
                if (_isSyncingCloud)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    color: const Color(0xFFFFF3E0),
                    child: const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: Color(0xFFB71C1C),
                          ),
                        ),
                        SizedBox(width: 10),
                        Text(
                          '正在加载最新红歌歌单...',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF8D3B00),
                          ),
                        ),
                      ],
                    ),
                  ),

                // 提示条（如预览模式或网络提示）
                if (_notice != null || _playError != null)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    color: const Color(0xFFFFF0D4),
                    child: Text(
                      _playError ?? _notice ?? '',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF7A4400),
                      ),
                    ),
                  ),

                // 一键离线缓存条（全部下载完成后自动隐藏）
                if (_shouldShowCacheAllButton)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                    child: Builder(
                      builder: (context) {
                        final activeProg = _currentDownloadingSongId != null
                            ? _songCacheProgress[_currentDownloadingSongId!]
                            : null;
                        final smoothProgress = _downloadTotal > 0
                            ? ((_downloadDone + (activeProg ?? 0.0)) /
                                    _downloadTotal)
                                .clamp(0.0, 1.0)
                            : 0.0;
                        final activeIndex =
                            (_downloadDone + 1).clamp(1, _downloadTotal > 0 ? _downloadTotal : 1);
                        final cacheBannerText = _isDownloadingAll
                            ? (activeProg != null
                                ? '正在缓存 $activeIndex / $_downloadTotal 首 · ${(activeProg * 100).round()}%（点此停止）'
                                : '正在缓存 $_downloadDone / $_downloadTotal 首（点此停止）')
                            : '一键缓存全部红歌（还剩 $_uncachedCount 首）';
                        return Material(
                      color: _isDownloadingAll
                          ? const Color(0xFFFFF3E0)
                          : const Color(0xFFE8F5E9),
                      borderRadius: BorderRadius.circular(14),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: _startOrStopCacheAll,
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            vertical: 11,
                            horizontal: 14,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: _isDownloadingAll
                                  ? const Color(0xFFEF6C00)
                                  : const Color(0xFF2E7D32),
                              width: 1.5,
                            ),
                          ),
                          child: Column(
                            children: [
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    _isDownloadingAll
                                        ? Icons.stop_circle_outlined
                                        : Icons.download_for_offline_rounded,
                                    size: 24,
                                    color: _isDownloadingAll
                                        ? const Color(0xFFE65100)
                                        : const Color(0xFF1B5E20),
                                  ),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Text(
                                      cacheBannerText,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.bold,
                                        color: _isDownloadingAll
                                            ? const Color(0xFFE65100)
                                            : const Color(0xFF1B5E20),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              if (_isDownloadingAll && _downloadTotal > 0) ...[
                                const SizedBox(height: 8),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: LinearProgressIndicator(
                                    value: smoothProgress,
                                    minHeight: 7,
                                    backgroundColor: const Color(0xFFFFE0B2),
                                    valueColor:
                                        const AlwaysStoppedAnimation<Color>(
                                      Color(0xFFE65100),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                        );
                      },
                    ),
                  ),

                // 歌单标题行
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 6),
                  child: Row(
                    children: [
                      Text(
                        '全部红歌（共 ${_songs.length} 首）',
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF4A342B),
                        ),
                      ),
                      const Spacer(),
                      if (_isDemo)
                        const Text(
                          '预览模式',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFFB71C1C),
                          ),
                        )
                      else if (_cacheService.isSupported &&
                          _playableSongs.isNotEmpty &&
                          _uncachedCount == 0)
                        const Text(
                          '全部已离线',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF2E7D32),
                          ),
                        ),
                    ],
                  ),
                ),

                // 上方主区域：超大字号可滚动红歌列表（支持下拉刷新）
                Expanded(
                  child: _isLoadingList
                      ? const Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 42,
                                height: 42,
                                child: CircularProgressIndicator(
                                  strokeWidth: 4,
                                  color: Color(0xFFB71C1C),
                                ),
                              ),
                              SizedBox(height: 16),
                              Text(
                                '正在加载红歌歌单...',
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF6D5850),
                                ),
                              ),
                            ],
                          ),
                        )
                      : RefreshIndicator(
                          color: const Color(0xFFB71C1C),
                          onRefresh: () => _syncCloudPlaylist(isInitial: false),
                          child: ListView.separated(
                            physics: const AlwaysScrollableScrollPhysics(),
                            controller: _listController,
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                            itemCount: _songs.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 10),
                            itemBuilder: (context, index) {
                              final item = _songs[index];
                              final selected = index == _currentIndex;
                              final isCached = _cachedSongIds.contains(item.id);
                              final isCaching =
                                  _songCacheProgress.containsKey(item.id);
                              final cacheProg = _songCacheProgress[item.id];
                              return Material(
                                color: selected
                                    ? const Color(0xFFFDECE8)
                                    : const Color(0xFFFFFCF6),
                                borderRadius: BorderRadius.circular(16),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(16),
                                  onTap: () =>
                                      _loadAndPlayIndex(index, autoPlay: true),
                                  child: Container(
                                    constraints:
                                        const BoxConstraints(minHeight: 72),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 18,
                                      vertical: 14,
                                    ),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(16),
                                      border: Border.all(
                                        color: selected
                                            ? const Color(0xFFB71C1C)
                                            : const Color(0xFFE8DCC8),
                                        width: selected ? 2 : 1,
                                      ),
                                    ),
                                    child: Row(
                                      children: [
                                        SizedBox(
                                          width: 40,
                                          child: Text(
                                            (index + 1)
                                                .toString()
                                                .padLeft(2, '0'),
                                            style: TextStyle(
                                              fontSize: 20,
                                              fontWeight: FontWeight.w800,
                                              color: selected
                                                  ? const Color(0xFFB71C1C)
                                                  : const Color(0xFF9C8475),
                                            ),
                                          ),
                                        ),
                                        Expanded(
                                          child: Text(
                                            item.title,
                                            style: TextStyle(
                                              fontSize: 23,
                                              fontWeight: selected
                                                  ? FontWeight.w800
                                                  : FontWeight.w600,
                                              color: selected
                                                  ? const Color(0xFFB71C1C)
                                                  : const Color(0xFF2C1E1A),
                                            ),
                                          ),
                                        ),
                                        if (isCaching) ...[
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFFFFF3E0),
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                SizedBox(
                                                  width: 12,
                                                  height: 12,
                                                  child:
                                                      CircularProgressIndicator(
                                                    value: cacheProg,
                                                    strokeWidth: 2,
                                                    backgroundColor:
                                                        const Color(0xFFFFE0B2),
                                                    valueColor:
                                                        const AlwaysStoppedAnimation<
                                                            Color>(
                                                      Color(0xFFE65100),
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 5),
                                                Text(
                                                  cacheProg == null
                                                      ? '缓存中'
                                                      : '缓存中 ${(cacheProg * 100).round()}%',
                                                  style: const TextStyle(
                                                    fontSize: 13,
                                                    fontWeight: FontWeight.bold,
                                                    color: Color(0xFFE65100),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          if (selected)
                                            const SizedBox(width: 6),
                                        ] else if (isCached && !selected)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFFE8F5E9),
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                            child: const Text(
                                              '已存',
                                              style: TextStyle(
                                                fontSize: 14,
                                                fontWeight: FontWeight.bold,
                                                color: Color(0xFF2E7D32),
                                              ),
                                            ),
                                          ),
                                        if (selected)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 10,
                                              vertical: 4,
                                            ),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFFB71C1C),
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                            ),
                                            child: Text(
                                              _isPlaying ? '播放中' : '当前',
                                              style: const TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.bold,
                                                color: Colors.white,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                ),

                // 底部固定播控底座（大拇指最顺手区域）
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                  decoration: const BoxDecoration(
                    color: Color(0xFFFFFDF8),
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(24),
                    ),
                    border: Border(
                      top: BorderSide(color: Color(0xFFD49B1A), width: 2.5),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Color.fromRGBO(80, 40, 15, 0.14),
                        blurRadius: 16,
                        offset: Offset(0, -4),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 当前歌名 + 全屏歌词入口
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              song?.title ?? '正在准备红歌...',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF2C1E1A),
                              ),
                            ),
                          ),
                          if (currentLyricLine != null)
                            TextButton.icon(
                              onPressed: _openFullScreenLyrics,
                              style: TextButton.styleFrom(
                                foregroundColor: const Color(0xFFB71C1C),
                                backgroundColor: const Color(0xFFFDECE8),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              icon: const Icon(
                                Icons.lyrics_outlined,
                                size: 20,
                              ),
                              label: const Text(
                                '大字歌词',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                        ],
                      ),

                      // 紧凑同步歌词条（有歌词时显示，点击展开全屏）
                      if (currentLyricLine != null)
                        GestureDetector(
                          onTap: _openFullScreenLyrics,
                          child: Container(
                            width: double.infinity,
                            margin: const EdgeInsets.only(top: 6),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFBF3E6),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: const Color(0xFFEAD9BE),
                              ),
                            ),
                            child: Column(
                              children: [
                                Text(
                                  currentLyricLine,
                                  textAlign: TextAlign.center,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 20,
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xFFB71C1C),
                                  ),
                                ),
                                if (nextLyricLine != null)
                                  Text(
                                    nextLyricLine,
                                    textAlign: TextAlign.center,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w500,
                                      color: Color(0xFF7A6359),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),

                      // 进度条 + 时间
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Text(
                            _formatDuration(_position),
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF6D5850),
                            ),
                          ),
                          Expanded(
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 6,
                                thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 10,
                                ),
                                overlayShape: const RoundSliderOverlayShape(
                                  overlayRadius: 18,
                                ),
                                activeTrackColor: const Color(0xFFB71C1C),
                                inactiveTrackColor: const Color(0xFFE8D9C5),
                                thumbColor: const Color(0xFFB71C1C),
                              ),
                              child: Slider(
                                value: curMs.toDouble(),
                                max: maxMs.toDouble(),
                                onChanged: _duration.inMilliseconds > 0
                                    ? (val) => _player.seek(
                                          Duration(milliseconds: val.toInt()),
                                        )
                                    : null,
                              ),
                            ),
                          ),
                          Text(
                            _formatDuration(_duration),
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF6D5850),
                            ),
                          ),
                        ],
                      ),

                      // 底部一排超大拇指播控键：循环 + 上一首 + 播放/暂停 + 下一首 + 定时
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _DockMiniButton(
                            icon: _singleLoop
                                ? Icons.repeat_one_rounded
                                : Icons.repeat_rounded,
                            label: _singleLoop ? '单曲' : '循环',
                            active: _singleLoop,
                            onTap: _toggleLoopMode,
                          ),
                          _DockSkipButton(
                            icon: Icons.skip_previous_rounded,
                            label: '上一首',
                            onTap: _playPrevious,
                          ),
                          Material(
                            color: const Color(0xFFB71C1C),
                            shape: const CircleBorder(),
                            elevation: 6,
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: _togglePlayPause,
                              child: SizedBox(
                                width: 78,
                                height: 78,
                                child: Center(
                                  child: _isBuffering
                                      ? const SizedBox(
                                          width: 34,
                                          height: 34,
                                          child: CircularProgressIndicator(
                                            color: Colors.white,
                                            strokeWidth: 4,
                                          ),
                                        )
                                      : Icon(
                                          _isPlaying
                                              ? Icons.pause_rounded
                                              : Icons.play_arrow_rounded,
                                          color: Colors.white,
                                          size: 50,
                                        ),
                                ),
                              ),
                            ),
                          ),
                          _DockSkipButton(
                            icon: Icons.skip_next_rounded,
                            label: '下一首',
                            onTap: _playNext,
                          ),
                          _DockMiniButton(
                            icon: Icons.bedtime_rounded,
                            label: _sleepMinutesSelected == 0
                                ? '定时'
                                : '${(_sleepRemainingSeconds / 60).ceil()}分',
                            active: _sleepMinutesSelected > 0,
                            onTap: _cycleSleepTimer,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FullScreenLyricsPage extends StatefulWidget {
  final String songTitle;
  final ParsedLyrics lyrics;
  final AudioPlayer player;
  final VoidCallback onTogglePlay;

  const _FullScreenLyricsPage({
    required this.songTitle,
    required this.lyrics,
    required this.player,
    required this.onTogglePlay,
  });

  @override
  State<_FullScreenLyricsPage> createState() => _FullScreenLyricsPageState();
}

class _FullScreenLyricsPageState extends State<_FullScreenLyricsPage> {
  final ScrollController _scrollController = ScrollController();
  int _lastActiveIndex = -1;

  void _scrollToLine(int index) {
    if (!_scrollController.hasClients) return;
    final target = (index * 68.0 - 160.0).clamp(
      0.0,
      _scrollController.position.maxScrollExtent,
    );
    _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFFAF4E8),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              children: [
                // 顶部返回栏
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: const BoxDecoration(
                    color: Color(0xFFB71C1C),
                    border: Border(
                      bottom: BorderSide(color: Color(0xFFD49B1A), width: 3),
                    ),
                  ),
                  child: Row(
                    children: [
                      TextButton.icon(
                        onPressed: () => Navigator.of(context).pop(),
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.white,
                          backgroundColor:
                              const Color.fromRGBO(255, 255, 255, 0.18),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        icon: const Icon(Icons.arrow_back_rounded, size: 24),
                        label: const Text(
                          '返回',
                          style: TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          widget.songTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 23,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // 超大字号滚屏歌词
                Expanded(
                  child: StreamBuilder<Duration>(
                    stream: widget.player.positionStream,
                    initialData: widget.player.position,
                    builder: (context, snapshot) {
                      final pos = snapshot.data ?? Duration.zero;
                      final activeIdx = widget.lyrics.isSynced
                          ? widget.lyrics.activeIndexAt(pos)
                          : -1;
                      if (widget.lyrics.isSynced &&
                          activeIdx != _lastActiveIndex) {
                        _lastActiveIndex = activeIdx;
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          _scrollToLine(activeIdx);
                        });
                      }

                      return ListView.builder(
                        controller: _scrollController,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 28,
                        ),
                        itemCount: widget.lyrics.lines.length,
                        itemBuilder: (context, i) {
                          final line = widget.lyrics.lines[i];
                          final isActive = i == activeIdx;
                          return InkWell(
                            borderRadius: BorderRadius.circular(14),
                            onTap: line.time != null
                                ? () => widget.player.seek(line.time!)
                                : null,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                vertical: 14,
                                horizontal: 12,
                              ),
                              margin: const EdgeInsets.symmetric(vertical: 4),
                              decoration: isActive
                                  ? BoxDecoration(
                                      color: const Color(0xFFFDECE8),
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                        color: const Color(0xFFB71C1C),
                                        width: 1.5,
                                      ),
                                    )
                                  : null,
                              child: Text(
                                line.text,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: isActive ? 30 : 24,
                                  fontWeight: isActive
                                      ? FontWeight.w800
                                      : FontWeight.w600,
                                  color: isActive
                                      ? const Color(0xFFB71C1C)
                                      : const Color(0xFF4A342B),
                                  height: 1.4,
                                ),
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),

                // 底部快捷播放/暂停键
                Container(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                  decoration: const BoxDecoration(
                    color: Color(0xFFFFFCF6),
                    border: Border(
                      top: BorderSide(color: Color(0xFFE5D4B8)),
                    ),
                  ),
                  child: StreamBuilder<PlayerState>(
                    stream: widget.player.playerStateStream,
                    initialData: widget.player.playerState,
                    builder: (context, snapshot) {
                      final playing = snapshot.data?.playing ?? false;
                      return SizedBox(
                        width: double.infinity,
                        child: ElevatedButton.icon(
                          onPressed: widget.onTogglePlay,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFB71C1C),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(18),
                            ),
                          ),
                          icon: Icon(
                            playing
                                ? Icons.pause_rounded
                                : Icons.play_arrow_rounded,
                            size: 32,
                          ),
                          label: Text(
                            playing ? '暂停播放' : '继续播放',
                            style: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DockSkipButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _DockSkipButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFFF6EBDD),
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Container(
          width: 78,
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0xFFE0CCA8)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 34, color: const Color(0xFF7B241C)),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF4A342B),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DockMiniButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _DockMiniButton({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active ? const Color(0xFFB71C1C) : const Color(0xFFF6EBDD),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          width: 58,
          padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: active ? const Color(0xFFB71C1C) : const Color(0xFFE0CCA8),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 24,
                color: active ? Colors.white : const Color(0xFF7B241C),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: active ? Colors.white : const Color(0xFF4A342B),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

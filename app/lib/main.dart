import 'dart:async';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'models/song.dart';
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

class _PlayerHomePageState extends State<PlayerHomePage> {
  static const String _prefLastSongId = 'last_song_id_v1';
  static const String _prefSingleLoop = 'single_loop_v1';

  final AudioPlayer _player = AudioPlayer();
  final PlaylistService _playlistService = PlaylistService();
  final ScrollController _listController = ScrollController();

  List<Song> _songs = const [];
  int _currentIndex = 0;
  bool _isDemo = false;
  bool _isLoadingList = true;
  bool _singleLoop = false;
  String? _notice;
  String? _playError;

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

  @override
  void initState() {
    super.initState();
    _initAudioAndData();
  }

  Future<void> _initAudioAndData() async {
    if (!kIsWeb) {
      try {
        final session = await AudioSession.instance;
        await session.configure(const AudioSessionConfiguration.music());
      } catch (_) {}
    }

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
    final lastSongId = prefs.getString(_prefLastSongId);
    if (mounted) {
      setState(() => _singleLoop = savedLoop);
    }

    // 1. 先尝试读本地缓存实现极速展示
    final cached = await _playlistService.loadCachedPlaylist();
    if (cached.isNotEmpty && mounted) {
      final idx = _findSongIndex(cached, lastSongId);
      setState(() {
        _songs = cached;
        _currentIndex = idx;
        _isLoadingList = false;
      });
      await _loadAndPlayIndex(idx, autoPlay: !kIsWeb);
    }

    // 2. 后台拉取最新云端歌单
    await _syncCloudPlaylist(lastSongId: lastSongId, isInitial: cached.isEmpty);
  }

  Future<void> _syncCloudPlaylist({
    String? lastSongId,
    bool isInitial = false,
  }) async {
    final result = await _playlistService.fetchCloudPlaylist();
    if (!mounted) return;

    final targetId = _currentSong?.id ?? lastSongId;
    final idx = _findSongIndex(result.songs, targetId);

    setState(() {
      _songs = result.songs;
      _isDemo = result.isDemo;
      _notice = result.notice;
      _currentIndex = idx;
      _isLoadingList = false;
    });

    if (isInitial && !result.isDemo && result.songs.isNotEmpty) {
      await _loadAndPlayIndex(idx, autoPlay: !kIsWeb);
    }
  }

  int _findSongIndex(List<Song> list, String? id) {
    if (list.isEmpty || id == null || id.isEmpty) return 0;
    final found = list.indexWhere((s) => s.id == id);
    return found >= 0 ? found : 0;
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
    });

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefLastSongId, song.id);

    if (song.url.isEmpty) {
      setState(() {
        _isPlaying = false;
        _playError = '当前是界面预览曲目，上传 MP3 到 R2 后即可直接播放';
      });
      return;
    }

    try {
      await _player.setUrl(song.url);
      if (autoPlay) {
        await _player.play();
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isPlaying = false;
        _playError = '加载失败，请稍后重试或点击下一首';
      });
    }
  }

  Future<void> _togglePlayPause() async {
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
  }

  Future<void> _playNext() async {
    if (_songs.isEmpty) return;
    final next = (_currentIndex + 1) % _songs.length;
    await _loadAndPlayIndex(next, autoPlay: true);
  }

  Future<void> _handleSongCompleted() async {
    if (_songs.isEmpty) return;
    if (_singleLoop) {
      await _player.seek(Duration.zero);
      await _player.play();
    } else {
      await _playNext();
    }
  }

  Future<void> _toggleLoopMode() async {
    final nextVal = !_singleLoop;
    setState(() => _singleLoop = nextVal);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefSingleLoop, nextVal);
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

  void _openMaintenanceSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFFFFFCF6),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  '家属维护菜单',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF2C1E1A),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '云端歌单地址：\n${AppConfig.playlistUrl}',
                  style: const TextStyle(
                    fontSize: 15,
                    color: Color(0xFF6D5850),
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 20),
                ElevatedButton.icon(
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    setState(() => _isLoadingList = true);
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
                    style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
          ),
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

  String _formatSleepLabel() {
    if (_sleepMinutesSelected == 0) return '定时关闭';
    final min = (_sleepRemainingSeconds / 60).ceil();
    return '剩 $min 分钟';
  }

  @override
  void dispose() {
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

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              children: [
                // 顶部复古红标题栏（长按弹出家属维护入口）
                GestureDetector(
                  onLongPress: _openMaintenanceSheet,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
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
                      ],
                    ),
                  ),
                ),

                // 提示条（如预览模式或网络提示）
                if (_notice != null || _playError != null)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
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

                // 主播控卡片
                Container(
                  margin: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                  padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFFCF6),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(
                      color: const Color(0xFFE5D4B8),
                      width: 1.5,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color.fromRGBO(120, 70, 30, 0.08),
                        blurRadius: 14,
                        offset: Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Column(
                    children: [
                      Text(
                        song?.title ?? '正在准备红歌...',
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 30,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF2C1E1A),
                          height: 1.25,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        song != null
                            ? '第 ${_currentIndex + 1} 首 / 共 ${_songs.length} 首'
                            : '',
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF7A6359),
                        ),
                      ),
                      const SizedBox(height: 10),

                      // 进度条
                      SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 8,
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 12,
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
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              _formatDuration(_position),
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF6D5850),
                              ),
                            ),
                            Text(
                              _formatDuration(_duration),
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF6D5850),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),

                      // 超大号控制按钮区
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          _BigSideButton(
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
                                width: 92,
                                height: 92,
                                child: Center(
                                  child: _isBuffering
                                      ? const SizedBox(
                                          width: 38,
                                          height: 38,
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
                                          size: 58,
                                        ),
                                ),
                              ),
                            ),
                          ),
                          _BigSideButton(
                            icon: Icons.skip_next_rounded,
                            label: '下一首',
                            onTap: _playNext,
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),

                      // 两个大号实用功能键：循环模式 + 定时关闭
                      Row(
                        children: [
                          Expanded(
                            child: _FeaturePillButton(
                              icon: _singleLoop
                                  ? Icons.repeat_one_rounded
                                  : Icons.repeat_rounded,
                              label: _singleLoop ? '单曲循环' : '列表循环',
                              active: _singleLoop,
                              onTap: _toggleLoopMode,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _FeaturePillButton(
                              icon: Icons.bedtime_rounded,
                              label: _formatSleepLabel(),
                              active: _sleepMinutesSelected > 0,
                              onTap: _cycleSleepTimer,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),

                // 歌单标题行
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      const Text(
                        '全部红歌',
                        style: TextStyle(
                          fontSize: 21,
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
                        ),
                    ],
                  ),
                ),

                // 超大字号歌单列表
                Expanded(
                  child: _isLoadingList
                      ? const Center(
                          child: CircularProgressIndicator(
                            color: Color(0xFFB71C1C),
                          ),
                        )
                      : ListView.separated(
                          controller: _listController,
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                          itemCount: _songs.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 10),
                          itemBuilder: (context, index) {
                            final item = _songs[index];
                            final selected = index == _currentIndex;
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
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _BigSideButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _BigSideButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFFF6EBDD),
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Container(
          width: 96,
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: const Color(0xFFE0CCA8)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 40, color: const Color(0xFF7B241C)),
              const SizedBox(height: 2),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 18,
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

class _FeaturePillButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _FeaturePillButton({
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
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 24,
                color: active ? Colors.white : const Color(0xFF7B241C),
              ),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(
                  fontSize: 19,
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

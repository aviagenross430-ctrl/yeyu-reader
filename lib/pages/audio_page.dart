import '../services/desktop_platform.dart';
import '../widgets/desktop_chapter_sidebar.dart';
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../theme/md3.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../models/audio_extra.dart';
import '../models/audio_time_track.dart';
import '../models/book_comment.dart';
import '../models/book_detail.dart';
import '../models/chapter_media.dart';
import '../models/media_item.dart';
import '../services/api_client.dart';
import '../services/app_theme.dart';
import '../services/audio_download_store.dart';
import '../services/audio_history.dart';
import '../services/audio_floating_routes.dart';
import '../services/audio_page_theme.dart';
import '../services/audio_play_error.dart';
import '../services/audio_playback_choice.dart';
import '../services/audio_subtitle_synth.dart';
import '../services/audio_time_point_lookup.dart';
import '../services/audio_preferences.dart';
import '../services/book_updates.dart';
import '../services/chapter_cache_store.dart';
import '../services/chapter_text_formatter.dart';
import '../services/fair_memory.dart';
import '../services/library_store.dart';
import '../services/listening_session.dart';
import '../services/media_history_store.dart';
import '../services/native_player.dart';
import '../services/playback_format.dart';
import '../services/reader_preferences.dart';
import '../services/shelf_store.dart';
import '../services/transient_retry.dart';
import '../services/system_tts.dart';
import '../widgets/audio/audio_offline_section.dart';
import '../widgets/audio/audio_floating_player.dart';
import '../widgets/audio/audio_advance_banner.dart';
import '../widgets/audio/audio_control_rows.dart';
import '../widgets/audio/audio_quick_rows.dart';
import '../widgets/audio/audio_real_expanded.dart';
import '../widgets/audio/audio_real_sections.dart';
import '../widgets/audio/audio_skip_points_rows.dart';
import '../widgets/audio/audio_sections.dart';
import '../widgets/audio/audio_subtitle_scroller.dart';
import '../widgets/audio/voice_settings_sheet.dart';
import '../widgets/reader/reader_listen_capsule.dart';
import '../widgets/chapter_cache_sheet.dart';
import '../widgets/comment_images.dart';
import '../widgets/home/home_design.dart';
import '../widgets/home/home_sheet.dart';
import 'detail_page.dart';
import 'reader_page.dart';
import 'system_tts_settings_page.dart';

part 'audio_listening_layout.dart';
part '../services/audio_playback_guard.dart';
part '../services/audio_playback_controller.dart';
part '../widgets/audio/audio_playback_scope.dart';
part '../widgets/audio/audio_floating_capsule.dart';
part '../services/reader_audio_bridge.dart';

/// Foreground listening using the existing Android Media3 URL player.
class AudioPage extends StatefulWidget {
  final String bookId;
  final String title;
  final String cover;
  final List<Chapter> chapters;
  final int startIndex;

  /// Where playback starts inside [startIndex]. 从本段听 sets this to the pressed
  /// paragraph's place on the chapter's spoken timeline. Null means resume from
  /// history, else the chapter opening.
  final Duration? startPosition;
  final String? initialToneId;
  final double? initialRate;
  final bool autoplay;

  /// Paragraph anchor for chapters whose body carries no `<span start_time>`
  /// (plain-text 智能朗读 chapters): the reader cannot compute milliseconds,
  /// so it hands over the paragraph and the player resolves the spoken start
  /// from the chapter's own `/timepoints` timeline. Null when [startPosition]
  /// already carries a real offset. A failed lookup starts at the chapter
  /// opening — never at saved history, matching the [startPosition] contract.
  final ({int? paraIndex, int ordinal})? startParagraph;

  /// 起播位置的最后一道估计：锚点段落在本章正文里的读进度（0..1）。
  ///
  /// `/timepoints` 查不到（这本书没有时间轴、段号对不上、请求超时）时，按
  /// 字符位置把时长折算成毫秒。折算当然不如精确时间轴，但锚定请求要的是
  /// 「这一段」——落到章首等于没答应请求，那是用户看到的最坏结果。
  final double? startFraction;

  /// Reopening the current work keeps its live session. A chapter/paragraph
  /// request can opt out to seek deliberately instead.
  final bool resumeSession;
  final ReaderStore? historyStore;
  final NativePlayer Function()? playerFactory;
  final Future<AudioSource> Function(String itemId, {String? toneId})?
  sourceLoader;
  final Future<List<AudioVoice>> Function()? voicesLoader;

  /// 智能朗读 voices, companion works and the summary shown around the player.
  final AudioExtrasLoader? extrasLoader;

  /// 边听边读 subtitles for one chapter. Resolved with the selected tone id,
  /// because the backend only answers for a real tone.
  final SubtitleLoader? subtitleLoader;

  /// 听书 → 正文的同步映射（官方 AudioTimePoint）。驱动阅读页的朗读高亮；
  /// 没有映射时不高亮，而不是猜一个位置。
  final TimePointLoader? timePointLoader;

  /// 展开态全文：按原著章节 id 取整章正文。默认走 `/novel` 接口；
  /// 测试可以注入一份 [ChapterContent]，不让页面偷偷联网。
  final ChapterContentLoader? contentLoader;

  /// Current-chapter opening excerpt shown under the cover, mirroring the
  /// official listening page. Defaults to `/chapters/summary`.
  final Future<String?> Function(String itemId)? excerptLoader;

  /// Directory of another recording or the associated TTS novel. A version
  /// switch uses that book's own chapter IDs. Defaults to the listening API.
  final Future<List<Chapter>> Function(String bookId)? directoryLoader;

  /// 离线音频记录箱。默认用 [HiveAudioDownloadStore.instance]；测试注入
  /// 内存实现后，离线命中判断不依赖真实 Hive 箱。
  final AudioDownloadStore? downloadStore;

  const AudioPage({
    super.key,
    required this.bookId,
    required this.title,
    required this.chapters,
    this.startIndex = 0,
    this.startPosition,
    this.startParagraph,
    this.startFraction,
    this.initialToneId,
    this.initialRate,
    this.autoplay = true,
    this.resumeSession = true,
    this.cover = '',
    this.historyStore,
    this.playerFactory,
    this.sourceLoader,
    this.voicesLoader,
    this.extrasLoader,
    this.subtitleLoader,
    this.timePointLoader,
    this.contentLoader,
    this.excerptLoader,
    this.directoryLoader,
    this.downloadStore,
  });

  @override
  State<AudioPage> createState() => _AudioPageState();
}

/// Optional listening-page decorations. A caller that already injects its own
/// source, voice or player stubs is offline by construction, so the page does
/// not reach for the network behind its back.
///
/// Note: 听书页版式复刻、字幕与音色的实测契约 — 见
/// .agents/notes/implemented/feature/2026-09-10-detail-audio-replica.md
class AudioExtras {
  const AudioExtras({
    this.tones = const AudioToneSet(),
    this.related = const [],
    this.detail,
  });

  final AudioToneSet tones;
  final List<RelatedWork> related;
  final BookDetail? detail;
}

typedef AudioExtrasLoader = Future<AudioExtras> Function(String bookId);
typedef SubtitleLoader =
    Future<SubtitleTrack> Function(String itemId, String toneId);

typedef TimePointLoader =
    Future<AudioTimeTrack> Function(String itemId, String toneId);

/// 展开态正文加载器：`itemId` 是原著章节 id（时间点里的 `novel_item_id`）。
typedef ChapterContentLoader = Future<ChapterContent> Function(String itemId);

typedef _ReadAlongSnapshot = ({
  String chapterTitle,
  SubtitleTrack track,
  Duration position,
  Duration duration,

  /// The chapter's 听书 → 正文 timeline has finished loading (empty or not).
  bool timeTrackReady,

  /// The 正文章节 id the timeline offsets address (`item_ids[audio][0]`).
  String textItemId,

  /// The novel chapter id (`novel_item_id`) to open the reader on.
  String novelItemId,

  /// The novel chapter title carried by the timeline (`item_title`).
  String novelChapterTitle,
});

typedef _MoreSnapshot = ({
  bool loading,
  bool autoAdvance,
  int? sleepMinutes,
  bool sleepAtChapterEnd,
});

typedef _RoutePlayback = ({
  int index,
  Duration position,
  bool completed,
  bool autoplay,
});

Future<AudioExtras> _defaultAudioExtras(String bookId) async {
  final tones = await ApiClient.instance
      .bookTones(bookId)
      .catchError((Object _) => const AudioToneSet());
  final related = await ApiClient.instance
      .relatedWorks(bookId)
      .catchError((Object _) => const <RelatedWork>[]);
  final detail = await ApiClient.instance
      .bookDetail(bookId)
      .catchError((Object _) => const BookDetail());
  return AudioExtras(tones: tones, related: related, detail: detail);
}

class _AudioPageState extends State<AudioPage> {
  _AudioPlaybackController? _session;
  _AudioPlaybackScopeState? _owner;
  bool _attaching = false;
  bool _attachFailed = false;

  /// Keep the work's cover hue across voice versions, not across sessions.
  Color? _coverDominant;
  String _themeSource = '';

  /// 展开态全文是否展开；换章/换模式时自动收起。
  bool _transcriptExpanded = false;
  int _expandedChapterIndex = -1;

  /// 「边听边读」打开原著阅读页的闸：目录请求期间重复点击不叠加路由。
  bool _openingReadAlong = false;

  /// 展开态正文字号/行距来自阅读器排版设置；加载完成前用兜底 20sp / 2.1。
  ReaderPreferences _readerPreferences = const ReaderPreferences();
  bool _readerPreferencesLoaded = false;
  bool _readerPreferencesRequested = false;

  /// 按原著章节 id 缓存展开态正文与请求，避免重复拉取同一章。
  ///
  /// 播放器会预取当前章的正文；自动连播一本书时如果不设上限，缓存的整章
  /// 正文会随章数一直增长。展开态只可能读当前章，留最近几章就够。
  final Map<String, ChapterContent> _expandedTexts = {};
  final Set<String> _expandedTextFailed = {};
  final Map<String, Future<void>> _expandedTextRequests = {};

  static const int _expandedTextCacheLimit = 3;

  _AudioPlaybackController get c => _session!;

  void _syncCoverTheme() {
    final session = _session;
    if (session == null || _themeSource.isNotEmpty) return;
    // 墨水屏固定纯黑白，封面取色没有意义，也省掉一次解码。
    if (einkModeNotifier.value) return;
    final cover = session.request.cover.isNotEmpty
        ? session.request.cover
        : session._cover;
    if (cover.isEmpty) return;
    _themeSource = cover;
    unawaited(() async {
      final dominant = await fetchCoverDominant(cover);
      if (!mounted || !identical(session, _session) || cover != _themeSource) {
        return;
      }
      setState(() => _coverDominant = dominant);
    }());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    AudioFloatingRouteScope.configure(context, hidden: true);
    if (!_attaching) {
      _attaching = true;
      _owner = context.findAncestorStateOfType<_AudioPlaybackScopeState>();
      unawaited(_attach());
    }
    _syncCoverTheme();
  }

  Future<void> _attach() async {
    await Future<void>.value();
    if (!mounted) return;
    final owner = _owner;
    _AudioPlaybackController? session;
    try {
      session = owner == null
          ? _AudioPlaybackController(widget)
          : await owner.acquire(widget);
    } catch (_) {
      if (mounted) setState(() => _attachFailed = true);
      return;
    }
    if (session == null) return;
    if (!mounted) {
      if (owner == null) await session.close();
      return;
    }
    _session = session;
    _themeSource = '';
    _coverDominant = null;
    session.addListener(_changed);
    session._readAlong.addListener(_onReadAlongChanged);
    if (owner == null) session.start();
    owner?.registerView(this);
    _syncCoverTheme();
    unawaited(_loadReaderPreferences());
    setState(() {});
  }

  void _changed() {
    if (!mounted) return;
    // 换章或切回智能朗读时展开态没有意义，直接收起。
    if (_transcriptExpanded &&
        _session != null &&
        (c._index != _expandedChapterIndex || c._mode != 'narrator')) {
      _transcriptExpanded = false;
    }
    _syncCoverTheme();
    setState(() {});
  }

  /// 时间轴一就绪就预取原著正文，点「展开」时不用再等一次网络。
  void _onReadAlongChanged() {
    if (!mounted || _session == null || c._mode != 'narrator') return;
    final itemId = _expandedTextId(c._readAlong.value);
    if (itemId.isNotEmpty) _ensureExpandedText(itemId);
  }

  static String _expandedTextId(_ReadAlongSnapshot snapshot) =>
      snapshot.novelItemId.isNotEmpty
      ? snapshot.novelItemId
      : snapshot.textItemId;

  void _expandTranscript(_ReadAlongSnapshot snapshot) {
    final itemId = _expandedTextId(snapshot);
    if (itemId.isEmpty) return;
    setState(() {
      _transcriptExpanded = true;
      _expandedChapterIndex = c._index;
    });
    _ensureExpandedText(itemId);
  }

  void _foldTranscript() {
    if (!_transcriptExpanded) return;
    setState(() => _transcriptExpanded = false);
  }

  Future<void> _loadReaderPreferences() async {
    if (_readerPreferencesRequested) return;
    _readerPreferencesRequested = true;
    try {
      final preferences = await ReaderPreferences.load();
      if (!mounted) return;
      setState(() {
        _readerPreferences = preferences;
        _readerPreferencesLoaded = true;
      });
    } catch (_) {
      // 取不到就保持兜底 20sp / 2.1 倍，不再重试。
    }
  }

  void _ensureExpandedText(String itemId) {
    if (itemId.isEmpty ||
        _expandedTexts.containsKey(itemId) ||
        _expandedTextRequests.containsKey(itemId)) {
      return;
    }
    final request = _fetchExpandedText(itemId)
        .then<void>((content) {
          if (!mounted) return;
          setState(() {
            if (content == null) {
              _expandedTextFailed.add(itemId);
            } else {
              _expandedTexts[itemId] = content;
              while (_expandedTexts.length > _expandedTextCacheLimit) {
                _expandedTexts.remove(_expandedTexts.keys.first);
              }
            }
          });
        })
        .catchError((Object _) {
          if (!mounted) return;
          setState(() => _expandedTextFailed.add(itemId));
        });
    _expandedTextRequests[itemId] = request.whenComplete(
      () => _expandedTextRequests.remove(itemId),
    );
  }

  Future<ChapterContent?> _fetchExpandedText(String itemId) async {
    final loader = widget.contentLoader;
    if (loader != null) {
      final content = await loader(itemId);
      return content.isEmpty ? null : content;
    }
    // 与控制器一致：注入了播放器/音源的测试页面不偷偷走网络。
    if (widget.sourceLoader != null || widget.playerFactory != null) {
      return null;
    }
    try {
      final content = await ApiClient.instance.chapterContent(itemId);
      return content.isEmpty ? null : content;
    } catch (_) {
      return null;
    }
  }

  @override
  void dispose() {
    final session = _session;
    session?.removeListener(_changed);
    session?._readAlong.removeListener(_onReadAlongChanged);
    if (session != null && !session._closed) {
      unawaited(session._persistProgress());
    }
    _owner?.unregisterView(this);
    if (_owner == null && session != null) unawaited(session.close());
    super.dispose();
  }

  /// 以 [HomeSheetFrame] 为基座的弹层：28dp 顶圆角 / drag handle /
  /// surfaceContainerLow 由官方 [md3ShowModalSheet] 统一负责。
  Future<T?> _showHomeStyleSheet<T>(WidgetBuilder builder) =>
      md3ShowModalSheet<T>(
        context: context,
        isScrollControlled: true,
        builder: builder,
      );

  Future<void> _showRates() async {
    final minRate = _AudioPlaybackController.minRate;
    final maxRate = _AudioPlaybackController.maxRate;
    // Slider 在 divisions 模式下会算出 0.6000000000000001 这种尾数，直接显示
    // 会变成一串小数，统一按 0.1 取整后再显示与应用。
    double snap(double value) => (value * 10).roundToDouble() / 10;
    var draft = snap(c._rate);

    await showHomeSheet<void>(
      context: context,
      title: '재생 속도',
      children: [
        StatefulBuilder(
          builder: (context, setSheetState) {
            final palette = HomePalette.of(context);
            final text = Theme.of(context).textTheme;
            final muted = text.bodySmall?.copyWith(color: palette.muted);
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text('현재 배속', style: muted),
                    const Spacer(),
                    Text(
                      '${_rateLabel(draft)}×',
                      style: text.headlineSmall?.copyWith(
                        color: palette.accentText,
                      ),
                    ),
                  ],
                ),
                Slider(
                  key: const ValueKey('audio-speed-slider'),
                  value: draft,
                  min: minRate,
                  max: maxRate,
                  divisions: ((maxRate - minRate) * 10).round(),
                  label: '${_rateLabel(draft)}×',
                  onChanged: (value) {
                    final next = snap(value);
                    if (next == draft) return;
                    setSheetState(() => draft = next);
                    unawaited(c._setRate(next));
                  },
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('${_rateLabel(minRate)}×', style: muted),
                      Text('${_rateLabel(maxRate)}×', style: muted),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                Center(
                  child: TextButton(
                    onPressed: draft == 1
                        ? null
                        : () {
                            setSheetState(() => draft = 1);
                            unawaited(c._setRate(1));
                          },
                    child: const Text('1.0× 복원'),
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  Future<void> _showVoices() async {
    if (c._switchingVersion) return;
    await _showHomeStyleSheet<void>(
      (sheetContext) => VoiceSettingsSheet(
        selectedId: c._hasFixedTone ? c._bookId : c._toneId,
        narrators: _narratorOptions(),
        online: _onlineOptions(),
        onSelect: (option) {
          unawaited(_applyVoiceOption(option, fromSheet: sheetContext));
        },
      ),
    );
  }

  /// A 真人讲书 row names another book. Keep the sheet up for a cross-book
  /// switch so the recording page never flashes underneath.
  Future<void> _applyVoiceOption(
    VoiceOption option, {
    BuildContext? fromSheet,
  }) async {
    if (!mounted || c._switchingVersion) return;
    for (final narrator in c._narratorTones) {
      if (narrator.id == option.id) {
        if (narrator.id == c._bookId) {
          _popSheet(fromSheet);
          return;
        }
        await _switchBookVersion(
          narrator.id,
          title: narrator.title,
          cover: c._cover,
          toneId: '0',
          replaceContext: fromSheet,
        );
        return;
      }
    }
    await _selectTone(option.id, replaceContext: fromSheet);
  }

  void _popSheet(BuildContext? sheet) {
    if (sheet != null && sheet.mounted) Navigator.pop(sheet);
  }

  List<VoiceOption> _narratorOptions() => [
    for (final tone in c._uniqueTones(c._extras.tones.narratorTones))
      VoiceOption(
        id: tone.id,
        title: tone.title,
        description: tone.description,
        badge: tone.badge,
      ),
  ];

  /// 智能朗读 grid: mirrors the upstream `tts_tones` list as-is — same names,
  /// same order — but only the voices playinfo can actually serve.
  ///
  /// The `tts_tones` list *is* the selectable set: every id it carries answers
  /// a distinct stream (verified against the live playinfo endpoint). Three
  /// other sources must never reach the panel:
  ///
  ///  * the synthetic `0` / 默认音色 row [parseAudioVoices] always adds, which
  ///    a pure-TTS book answers with `NO_THIS_TONE`;
  ///  * offline (`offline_tts_tones`) ids, which playinfo rejects outright —
  ///    they require the offline download path;
  ///  * 真人讲书 (`audio_tones`) ids, which are `abook_id`s and are likewise
  ///    rejected when used as a `tone_id`.
  ///
  /// When `/tones` is unavailable the detail CSV still lists real tone ids, so
  /// it is used as a fallback rather than offering nothing at all.
  List<VoiceOption> _onlineOptions() {
    final ids = <String>{};
    final options = <VoiceOption>[
      for (final tone in c._uniqueTones(c._ttsTones))
        if (c._selectableTone(tone.id) && ids.add(tone.id))
          VoiceOption(
            id: tone.id,
            title: tone.title,
            description: tone.description,
            badge: tone.badge,
            isMultiTone: tone.isMultiTone,
          ),
    ];
    if (options.isNotEmpty) return options;
    for (final voice in c._voices) {
      if (!c._selectableTone(voice.id) || !ids.add(voice.id)) continue;
      options.add(VoiceOption(id: voice.id, title: voice.label));
    }
    return options;
  }

  Future<void> _showCatalog() async {
    final unit = c._mode == 'narrator' ? '회' : '장';
    final selected = await showHomeSheet<int>(
      context: context,
      title: '목록 · ${c._chapters.length} $unit',
      // 整宽列表：左右留白由列表项自己给，弹层只留上下。
      contentPadding: const EdgeInsets.fromLTRB(0, 4, 0, 16),
      children: [
        _AudioCatalog(
          chapters: c._chapters,
          currentIndex: c._index,
          unit: unit,
        ),
      ],
    );
    if (!mounted || selected == null || selected == c._index) return;
    await c._openChapter(selected);
  }

  static String _rateLabel(double rate) => formatPlaybackRate(rate);

  @override
  Widget build(BuildContext context) {
    if (_session == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('听书')),
        body: Center(
          child: _attachFailed
              ? TextButton(
                  onPressed: () {
                    setState(() => _attachFailed = false);
                    unawaited(_attach());
                  },
                  child: const Text('열기에 실패했습니다. 눌러서 다시 시도하세요'),
                )
              : const Text('오디오북을 여는 중…'),
        ),
      );
    }
    if (c._closed) {
      return Scaffold(
        appBar: AppBar(title: const Text('听书')),
        body: const Center(child: Text('이번 재생이 종료되었습니다')),
      );
    }
    final palette = HomePalette.of(context);
    if (c._chapters.isEmpty) {
      return Scaffold(
        key: ValueKey('audio_session_${c._bookId}'),
        backgroundColor: palette.canvas,
        appBar: AppBar(
          backgroundColor: palette.canvas,
          surfaceTintColor: Colors.transparent,
          title: const Text('听书'),
        ),
        body: Center(
          child: Text('재생할 수 있는 챕터가 없습니다', style: TextStyle(color: palette.muted)),
        ),
      );
    }
    final chapter = c._chapters[c._index];
    final realAudio = c._mode == 'narrator';
    final tones = realAudio ? c._narratorTones : c._ttsTones;
    final detail = c._extras.detail;
    final introSummary = detail?.abstract ?? '';
    final related = c._extras.related.isEmpty ? null : c._extras.related.first;
    // Windows 桌面端用独立版式；它只需要 tones，上面这些局部变量先算好并不吃亏。
    if (isWindowsDesktop) return _desktopAudio(palette, chapter, tones);

    // 官方整页底色/字色都取自封面（见 audio_page_theme.dart）；墨水屏固定
    // 纯黑白，不使用封面取色。
    final pageDark = palette.dark;
    final theme = palette.eink
        ? AudioPageTheme.eink
        : _coverTheme(pageDark, palette);
    return AudioPageThemeScope(
      theme: theme,
      oled: palette.oled && pageDark,
      eink: palette.eink,
      child: _listeningScaffold(
        theme: theme,
        pageDark: pageDark,
        chapter: chapter,
        realAudio: realAudio,
        detail: detail,
        introSummary: introSummary,
        related: related,
      ),
    );
  }

  /// 封面取色结果 + OLED 画布降黑；还没算完时用官方暖棕兜底。
  AudioPageTheme _coverTheme(bool pageDark, HomePalette palette) =>
      (_coverDominant != null
              ? AudioPageTheme.fromCover(_coverDominant!, dark: pageDark)
              : pageDark
              ? AudioPageTheme.fallbackDark
              : AudioPageTheme.fallback)
          .withOled(palette.oled && pageDark);

  Widget _desktopAudio(
    HomePalette palette,
    Chapter chapter,
    List<AudioTone> tones,
  ) => Scaffold(
    backgroundColor: palette.canvas,
    body: Column(
      children: [
        AudioTopBar(
          onCollapse: () => Navigator.maybePop(context),
          onMore: _showMore,
        ),
        Expanded(
          child: Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 600),
                      child: Column(
                        children: [
                          AudioBookCard(
                            cover: c._cover,
                            bookTitle: c._title,
                            chapterTitle: chapter.title,
                            onSwitch: _showVoices,
                            onOpenBook: _showCatalog,
                          ),
                          const SizedBox(height: 20),
                          _statusLine(palette),
                          if (c._excerpt.isNotEmpty)
                            AudioExcerpt(text: c._excerpt, onTap: _showExcerpt),
                          const SizedBox(height: 12),
                          AudioIconRow(actions: _iconActions()),
                          const SizedBox(height: 24),
                          AudioToneSection(
                            title: c._mode == 'narrator' ? '실제 사람 낭독' : '스마트 낭독',
                            tones: tones,
                            selectedId: c._hasFixedTone ? c._bookId : c._toneId,
                            currentChapterTitle: chapter.title,
                            onSelect: _onToneSelected,
                            onReadAlong: _showReadAlong,
                            onShowVoices: c._switchingVersion
                                ? null
                                : _showVoices,
                          ),
                          if (c._extras.related.isNotEmpty)
                            AudioRelatedRow(
                              works: c._extras.related,
                              onTap: _openRelated,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: MediaQuery.sizeOf(context).width >= 1200 ? 360 : 280,
                child: DefaultTabController(
                  length: 2,
                  child: Column(
                    children: [
                      const TabBar(
                        tabs: [
                          Tab(text: '챕터 목록'),
                          Tab(text: '자막 동기화'),
                        ],
                      ),
                      Expanded(
                        child: TabBarView(
                          children: [
                            DesktopChapterSidebar(
                              chapters: c._chapters,
                              currentIndex: c._index,
                              onSelected: (index) =>
                                  unawaited(c._openChapter(index)),
                            ),
                            ValueListenableBuilder<Duration>(
                              valueListenable: c._position,
                              builder: (context, position, _) {
                                final track = c._subtitles;
                                if (track.isEmpty) {
                                  // 官方两种空态都走 `setStatusText`，文案统一。
                                  return const Center(
                                    child: Text(
                                      '이 챕터에는 동기화된 자막이 없습니다',
                                      key: Key('audio-subtitle-page-empty'),
                                    ),
                                  );
                                }
                                // 高亮与自动滚动都在 `AudioSubtitleList`
                                // 里：跟着朗读进度滚到当前句并标出它。
                                return AudioSubtitleList(
                                  track: track,
                                  active: track.indexAt(position),
                                  onSeek: c._ready
                                      ? (startMs) => c._seekTo(
                                          Duration(milliseconds: startMs),
                                        )
                                      : null,
                                );
                              },
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        Material(
          color: palette.surface,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(32, 8, 32, 12),
            child: Column(
              children: [
                ValueListenableBuilder<Duration>(
                  valueListenable: c._position,
                  builder: (context, position, _) => AudioProgressRow(
                    position: position,
                    duration: c._duration,
                    preview: c._seekPreview.value,
                    enabled: c._ready,
                    onChanged: (value) => c._seekPreview.value = value,
                    onChangeEnd: (value) =>
                        c._seekTo(Duration(milliseconds: value.round())),
                    onBack15: c._ready
                        ? () => c._seekTo(
                            c._position.value - const Duration(seconds: 15),
                          )
                        : null,
                    onForward15: c._ready
                        ? () => c._seekTo(
                            c._position.value + const Duration(seconds: 15),
                          )
                        : null,
                  ),
                ),
                _transport(),
              ],
            ),
          ),
        ),
      ],
    ),
  );

  Future<void> _showExcerpt() async {
    if (c._excerpt.isEmpty) return;
    await md3ShowModalSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: SingleChildScrollView(
            child: Text(
              c._excerpt,
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                color: HomePalette.of(context).ink,
                height: 1.7,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// TTS shares stable chapter IDs with the novel. Fixed recordings retain
  /// their subtitle view; their chapter numbers cannot map a different book.
  Future<void> _showReadAlong() async {
    if (c._closed || c._chapters.isEmpty) return;
    if (c._mode == 'tts' && c._ttsBookId == c._bookId && !c._offline) {
      await Navigator.of(context).push(
        Md3SharedAxisPageRoute<void>(
          builder: (_) => ReaderPage(
            bookId: c._bookId,
            title: c._title,
            cover: c._cover,
            chapters: c._chapters,
            startIndex: c._index,
          ),
        ),
      );
      return;
    }
    final palette = HomePalette.of(context);
    final text = Theme.of(context).textTheme;
    await md3ShowModalSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (context) => ValueListenableBuilder<_ReadAlongSnapshot>(
        valueListenable: c._readAlong,
        builder: (context, snapshot, _) => SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height * 0.6,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    snapshot.chapterTitle,
                    key: const ValueKey('audio-read-along-chapter'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: text.titleMedium?.copyWith(color: palette.ink),
                  ),
                  // 官方只显示服务端文稿；这份是本地估算的，必须告诉用户，
                  // 否则会被当成官方时间轴相信。
                  if (c.subtitlesEstimated) ...[
                    const SizedBox(height: 4),
                    Text(
                      '자막은 로컬에서 추정한 것이라 소리와 차이가 있을 수 있습니다',
                      key: const ValueKey('audio-subtitle-estimated'),
                      style: text.bodySmall?.copyWith(color: palette.muted),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Expanded(
                    child: snapshot.track.isEmpty
                        ? Center(
                            child: Text(
                              '이 챕터에는 동기화된 자막이 없습니다',
                              key: const ValueKey('audio-read-along-empty'),
                              style: text.bodyMedium?.copyWith(
                                color: palette.muted,
                              ),
                            ),
                          )
                        : LayoutBuilder(
                            builder: (context, box) => AudioSubtitleScroller(
                              track: snapshot.track,
                              position: snapshot.position,
                              viewportHeight: box.maxHeight,
                              // 官方 `subtitle/x0` 对文稿页同样传
                              // `setScrollingSeekEnable(false)`，drag/fling
                              // 在本版本不可达，所以这里也不启用。
                              fontSize: 16,
                              // 官方字段 `o` 的默认值就是 3（`getInt` 的返回值
                              // 被丢弃后硬置 3），只有内联槽会 `setStartLine(1)`。
                              startLine: 3,
                              currentLineKey: const Key(
                                'audio_subtitle_current',
                              ),
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 真人讲书「边听边读」：打开关联原著并定位到时间轴映射的章节。
  ///
  /// 音频页的章节是专辑/录音的集，阅读器要的是原著目录；两边 id 不同，所以
  /// 先取原著目录再按 `novel_item_id` 找起点。没有关联原著、目录里找不到这
  /// 一章或请求失败时不跳转，避免落到错误章节。
  Future<void> _openReadAlongCard(_ReadAlongSnapshot snapshot) async {
    final novel = c._extras.tones.relatedNovel;
    final bookId = novel?.id ?? '';
    final chapterId = snapshot.novelItemId;
    if (c._closed || _openingReadAlong || bookId.isEmpty || chapterId.isEmpty) {
      return;
    }
    _openingReadAlong = true;
    try {
      final chapters = await (widget.directoryLoader ?? loadBookDirectory)(
        bookId,
      );
      if (!mounted || c._closed) return;
      final index = chapters.indexWhere(
        (chapter) => chapter.itemId == chapterId,
      );
      if (index < 0) {
        _showReadAlongUnavailable('해당하는 원작 챕터를 찾을 수 없습니다');
        return;
      }
      await Navigator.of(context).push(
        Md3SharedAxisPageRoute<void>(
          builder: (_) => ReaderPage(
            bookId: bookId,
            title: novel!.title.isEmpty ? c._title : novel.title,
            cover: novel.cover.isEmpty ? c._cover : novel.cover,
            chapters: chapters,
            startIndex: index,
            // 注入正文加载器说明调用方自己驱动数据（测试/离线缓存），阅读器
            // 不再去碰磁盘缓存和上游接口。
            localOnly: widget.contentLoader != null,
            // 阅读进度与听书历史共用调用方提供的存储；不传的话阅读页会在
            // 应用级 LibraryStore 里再开一套记录。
            readerStore: widget.historyStore,
            // 展开态已按原著章节取过正文：同一份 loader 交给阅读器，既省一次
            // 请求，也保证两处看到的正文一致。
            chapterLoader: widget.contentLoader == null
                ? null
                : (chapter) async => (await widget.contentLoader!(
                    chapter.itemId,
                  )).toCacheText(),
          ),
        ),
      );
    } catch (_) {
      if (mounted) _showReadAlongUnavailable('지금은 원작을 열 수 없습니다. 잠시 후 다시 시도하세요');
    } finally {
      _openingReadAlong = false;
    }
  }

  void _showReadAlongUnavailable(String message) =>
      md3ShowSnackBar(context, message);

  /// 当前主播的上游标签（形如 `主播：老恒`），供真人讲书页头那一行使用。
  /// 正在播放的书不在返回列表里时退回第一个版本，与音色面板的默认一致。
  String get _narratorLabel {
    for (final tone in c._narratorTones) {
      if (tone.id == c._bookId) return tone.title;
    }
    return c._narratorTones.isEmpty ? '' : c._narratorTones.first.title;
  }

  /// `layout/bin.xml`: 目录 / 上一章 / 播放暂停 / 下一章 / 定时。
  ///
  /// 官方只给「目录」「定时」配 12sp 文字标签，上一章/下一章是纯 24dp 图标，
  /// 播放键 60dp；加载或缓冲时它换成转圈指示。
  Widget _transport() {
    final palette = HomePalette.of(context);
    final playing = c._wantPlay && !c._completed;
    final loading = c._loading || (c._player?.buffering ?? false);
    // 官方用 40dip 的固定间距托住播放键；窄屏（≤320dp）或大字号下按可用宽度
    // 收缩，避免 RenderFlex 溢出，同时保持播放键居中。
    return LayoutBuilder(
      builder: (context, constraints) {
        final gap = ((constraints.maxWidth - 252) / 3).clamp(8.0, 40.0);
        return Row(
          children: [
            _TransportButton(
              icon: LucideIcons.list,
              tooltip: '목차',
              label: '목차',
              onTap: _showCatalog,
            ),
            const Spacer(),
            _TransportButton(
              icon: LucideIcons.skip_back,
              tooltip: '이전 챕터',
              onTap: c._index > 0 ? () => c._openChapter(c._index - 1) : null,
            ),
            SizedBox(width: gap),
            Semantics(
              button: true,
              child: SizedBox(
                key: const Key('audio_play'),
                width: 60,
                height: 60,
                child: IconButton(
                  tooltip: playing ? '일시정지' : '재생',
                  onPressed: c._ready ? c._togglePlayback : null,
                  padding: EdgeInsets.zero,
                  iconSize: 40,
                  style: IconButton.styleFrom(
                    foregroundColor: palette.ink,
                    disabledForegroundColor: palette.muted.withValues(
                      alpha: 0.5,
                    ),
                  ),
                  icon: loading && !playing
                      ? SizedBox(
                          width: 26,
                          height: 26,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: palette.accentText,
                          ),
                        )
                      : Icon(playing ? LucideIcons.pause : LucideIcons.play),
                ),
              ),
            ),
            SizedBox(width: gap),
            _TransportButton(
              icon: LucideIcons.skip_forward,
              tooltip: '다음 챕터',
              onTap: c._index + 1 < c._chapters.length
                  ? () => c._openChapter(c._index + 1)
                  : null,
            ),
            const Spacer(),
            _TransportButton(
              icon: LucideIcons.alarm_clock,
              tooltip: '타이머',
              label: '타이머',
              active: c._sleepRemaining != null,
              onTap: _showSleepTimer,
            ),
          ],
        );
      },
    );
  }

  Widget _statusLine(HomePalette palette) {
    if (c._switchingVersion) {
      return Text(
        '음성을 전환하는 중…',
        textAlign: TextAlign.center,
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: palette.muted),
      );
    }
    if (c._error case final message?) {
      return Column(
        children: [
          Text(
            message,
            textAlign: TextAlign.center,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: palette.muted),
          ),
          const SizedBox(height: 6),
          FilledButton.icon(
            key: const ValueKey('audio-retry'),
            onPressed: () => c._openChapter(c._index, restoreHistory: true),
            style: FilledButton.styleFrom(
              backgroundColor: palette.scheme.primary,
            ),
            icon: const Icon(LucideIcons.refresh_cw, size: 16),
            label: const Text('재시도'),
          ),
        ],
      );
    }
    if (c._loading || (c._player?.buffering ?? false)) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox.square(
            dimension: 13,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: palette.scheme.primary,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            c._loading ? '오디오를 불러오는 중…' : '버퍼링 중…',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: palette.muted),
          ),
        ],
      );
    }
    // 走到这里只可能是「本章播完」：本卡片的渲染条件已限定
    // error / loading / buffering / completed 四种，前三种上面都提前返回了。
    // 原先这里还有个「正在播放 / 已暂停」的分支，永远不可达，已删除。
    // 官方 `v7`「已播完最新章节，去听听其它内容吧」只在**末章**播完时出现。
    return Text(
      c.atLastChapter ? '최신 챕터까지 모두 재생했습니다. 다른 콘텐츠를 들어 보세요' : '이 챕터 재생이 끝났습니다',
      textAlign: TextAlign.center,
      style: Theme.of(
        context,
      ).textTheme.bodySmall?.copyWith(color: palette.muted),
    );
  }

  Future<void> _selectTone(
    String toneId, {
    BuildContext? replaceContext,
  }) async {
    if (c._switchingVersion || !c._selectableTone(toneId)) return;
    final novel = c._extras.tones.relatedNovel;
    if (c._ttsBookId != c._bookId && novel != null) {
      await _switchBookVersion(
        novel.id,
        title: novel.title.isEmpty ? c._title : novel.title,
        cover: novel.cover.isEmpty ? c._cover : novel.cover,
        toneId: toneId,
        replaceContext: replaceContext,
      );
      return;
    }
    _popSheet(replaceContext);
    if (toneId == c._toneId) return;
    await c._openChapter(
      c._index,
      position: c._player?.position ?? c._position.value,
      toneId: toneId,
      autoplay: c._wantPlay,
      completed: c._completed,
    );
  }

  Future<void> _toggleShelf() async {
    if (c._closed) return;
    final store = ShelfStore.instance;
    final next = store.isReady ? await store.toggle(c._shelfItem) : !c._inShelf;
    if (!mounted || c._closed) return;
    c._update(() => c._inShelf = next);
    // The shelf flag is independent of playback, so it is written even when
    // nothing has been played yet in this session. The history copy stays as
    // the legacy mirror of the flag.
    try {
      final existing =
          await c._history.load(c._bookId) ?? const <String, dynamic>{};
      await c._history.save({
        ...existing,
        'id': c._bookId,
        'bookId': c._bookId,
        'kind': 'audio',
        'title': c._title,
        'cover': c._cover,
        'inShelf': next,
      });
    } on Exception {
      // A storage failure must not desync the visible toggle.
    }
    if (!mounted) return;
    md3ShowSnackBar(context, next ? '책장에 추가했습니다' : '책장에서 제거했습니다');
  }

  /// Caches the book's chapters for offline listening/reading.
  Future<void> _showDownload() async {
    final cache = ChapterCacheStore.instance;
    final book = CachedBook(
      id: c._bookId,
      title: c._title,
      cover: c._cover,
      chapters: c._chapters,
    );
    try {
      await cache.saveBook(book);
    } on Exception {
      // A cache index failure must not block the sheet.
    }
    if (!mounted) return;
    await _showHomeStyleSheet<void>(
      (context) => ChapterCacheSheet(
        book: book,
        currentIndex: c._index,
        cache: cache,
        loader: (chapter) => ApiClient.instance.contentText(chapter.itemId),
        extraSection: AudioOfflineSection(
          bookId: c._bookId,
          title: c._title,
          cover: c._cover,
          toneId: c._toneId,
          chapters: c._chapters,
        ),
      ),
    );
  }

  /// Book reviews for the work being listened to.
  ///
  /// Named for what it shows rather than the official page's 章评 label: the
  /// backend has no chapter-comment endpoint (see the 书评 action above).
  Future<void> _showBookReviews() async {
    await _showHomeStyleSheet<void>(
      (context) => _AudioCommentsSheet(
        bookId: c._bookId,
        loader: widget.sourceLoader != null || widget.playerFactory != null
            ? null
            : ApiClient.instance.bookComments,
      ),
    );
  }

  /// 睡眠定时：三档（关闭 / 听完本章 / N 分钟后），官方 `cip`「听完本章」。
  Future<void> _showSleepTimer() async {
    // 当前档位：听完本章优先，其次按剩余分钟落到最接近的档，否则关闭。
    final SleepTimerChoice current;
    if (c.sleepAtChapterEnd) {
      current = const SleepTimerChoice.endOfChapter();
    } else if (c._sleepRemaining case final remaining?) {
      final minutes = (remaining.inSeconds / 60).ceil();
      current = SleepTimerChoice.minutes(
        minutes >= 60 ? 60 : (minutes >= 30 ? 30 : 15),
      );
    } else {
      current = const SleepTimerChoice.off();
    }
    const minuteOptions = <int>[15, 30, 60];
    final picked = await showHomeSheet<SleepTimerChoice>(
      context: context,
      title: '타이머 종료',
      children: [
        Builder(
          builder: (sheetContext) {
            final palette = HomePalette.of(sheetContext);
            Widget tile(String label, SleepTimerChoice choice, bool selected) {
              return ListTile(
                title: Text(label),
                trailing: selected
                    ? Icon(LucideIcons.check, color: palette.accentText)
                    : null,
                onTap: () => Navigator.pop(sheetContext, choice),
              );
            }

            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                tile(
                  '이 챕터까지 듣기',
                  const SleepTimerChoice.endOfChapter(),
                  current.endOfChapter,
                ),
                for (final minutes in minuteOptions)
                  tile(
                    '$minutes분 후',
                    SleepTimerChoice.minutes(minutes),
                    !current.endOfChapter && current.minutes == minutes,
                  ),
                tile('타이머 끄기', const SleepTimerChoice.off(), current.isOff),
              ],
            );
          },
        ),
      ],
    );
    if (!mounted || picked == null) return;
    _applySleepTimerChoice(c, picked);
    final message = picked.isOff
        ? '타이머를 껐습니다'
        : picked.endOfChapter
        ? '이 챕터 재생이 끝나면 정지합니다'
        : '${picked.minutes}분 후에 재생이 정지됩니다';
    md3ShowSnackBar(context, message);
  }

  Future<void> _showMore() async {
    c._publishMoreState();
    await showHomeSheet<void>(
      context: context,
      title: '재생 설정',
      contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
      children: [
        Builder(
          builder: (sheetContext) {
            final palette = HomePalette.of(sheetContext);
            final scheme = palette.scheme;
            return Material(
              color: homeSheetCardColor(palette),
              borderRadius: Md3Shape.largeRadius,
              clipBehavior: Clip.antiAlias,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: Md3Shape.largeRadius,
                  border: Border.all(
                    color: palette.line.withValues(alpha: 0.6),
                    width: 0.8,
                  ),
                ),
                child: ValueListenableBuilder<_MoreSnapshot>(
                  valueListenable: c._moreState,
                  builder: (context, snapshot, _) => Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 官方 bik.xml 的面板只有三行快捷入口：
                      // 语速(dh) / 定时(di) / 音色(aag)。
                      AudioQuickRows(
                        rateLabel: '${_AudioPageState._rateLabel(c._rate)}x',
                        timerLabel: sleepTimerLabel(
                          atChapterEnd: snapshot.sleepAtChapterEnd,
                          remaining: c._sleepRemaining,
                        ),
                        toneLabel: _currentToneLabel,
                        // 与原来的「定时关闭」行一致：先关掉这个面板再开
                        // 子面板，避免两个 sheet 叠在一起（叠层后遮罩会
                        // 吃掉后续点击）。
                        onRate: () {
                          Navigator.pop(context);
                          unawaited(_showRates());
                        },
                        onTimer: () {
                          Navigator.pop(context);
                          unawaited(_showSleepTimer());
                        },
                        onTone: () {
                          Navigator.pop(context);
                          unawaited(_showVoices());
                        },
                      ),
                      md3Divider(context, indent: 16),
                      // 官方 du/dq：跳过片头/片尾按书保存，默认关闭。
                      AudioSkipPointsRows(
                        points: c.skipPoints,
                        onChanged: (points) =>
                            unawaited(c.setSkipPoints(points)),
                      ),
                      md3Divider(context, indent: 68),
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 2,
                        ),
                        leading: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: scheme.secondaryContainer,
                            borderRadius: Md3Shape.smallRadius,
                          ),
                          child: Icon(
                            LucideIcons.list,
                            size: 20,
                            color: scheme.onSecondaryContainer,
                          ),
                        ),
                        title: const Text('도서 목록'),
                        subtitle: Text(
                          '총 ${c._chapters.length} ${c._mode == 'narrator' ? '회' : '장'}',
                          style: Theme.of(
                            context,
                          ).textTheme.bodySmall?.copyWith(color: palette.muted),
                        ),
                        trailing: Icon(
                          LucideIcons.chevron_right,
                          size: 18,
                          color: palette.muted,
                        ),
                        onTap: () {
                          Navigator.pop(context);
                          unawaited(_showCatalog());
                        },
                      ),
                      md3Divider(context, indent: 68),
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 2,
                        ),
                        leading: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            color: scheme.tertiaryContainer,
                            borderRadius: Md3Shape.smallRadius,
                          ),
                          child: Icon(
                            LucideIcons.skip_forward,
                            size: 20,
                            color: scheme.onTertiaryContainer,
                          ),
                        ),
                        title: const Text('자동 다음 챕터'),
                        subtitle: Text(
                          '현재 챕터가 끝나면 자동으로 이어서 재생',
                          style: Theme.of(
                            context,
                          ).textTheme.bodySmall?.copyWith(color: palette.muted),
                        ),
                        trailing: Switch(
                          key: const ValueKey('audio-auto-next'),
                          value: snapshot.autoAdvance,
                          onChanged: snapshot.loading
                              ? null
                              : (enabled) {
                                  if (!mounted || c._loading) return;
                                  c._update(() => c._autoAdvance = enabled);
                                  c._publishMoreState();
                                  unawaited(c._persistProgress());
                                },
                        ),
                        onTap: snapshot.loading
                            ? null
                            : () {
                                if (!mounted || c._loading) return;
                                c._update(
                                  () => c._autoAdvance = !snapshot.autoAdvance,
                                );
                                c._publishMoreState();
                                unawaited(c._persistProgress());
                              },
                      ),
                      md3Divider(context, indent: 68),
                      ValueListenableBuilder<bool>(
                        valueListenable:
                            AudioPreferences.instance.backgroundPlayback,
                        builder: (context, bgEnabled, _) => ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 2,
                          ),
                          leading: Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: scheme.primaryContainer,
                              borderRadius: Md3Shape.smallRadius,
                            ),
                            child: Icon(
                              LucideIcons.headphones,
                              size: 20,
                              color: scheme.onPrimaryContainer,
                            ),
                          ),
                          title: const Text('백그라운드 듣기 및 유지'),
                          subtitle: Text(
                            '백그라운드나 잠금 화면에서도 계속 재생하고 컨트롤 카드를 고정합니다',
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: palette.muted),
                          ),
                          trailing: Switch(
                            key: const ValueKey('audio-background-playback'),
                            value: bgEnabled,
                            onChanged: (enabled) {
                              unawaited(
                                AudioPreferences.instance.setBackgroundPlayback(
                                  enabled,
                                ),
                              );
                            },
                          ),
                          onTap: () {
                            final next = !bgEnabled;
                            unawaited(
                              AudioPreferences.instance.setBackgroundPlayback(
                                next,
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  /// Opens the audio book a 真人讲书 row names.
  ///
  /// Such a row carries an `abook_id`, i.e. a *different book* — one per
  /// narrator version — not a voice. playinfo ignores an abook_id sent as a
  /// `tone_id` (NO_THIS_TONE even with the exact int64), while
  /// `book_id = abook_id` with that book's own chapter plays it.
  Future<void> _switchNarrator(AudioTone tone) => _switchBookVersion(
    tone.id,
    title: tone.title,
    cover: c._cover,
    toneId: '0',
  );

  /// Note: Cross-book TTS choices and exact IDs — see
  /// .agents/notes/implemented/bug-fix/2026-09-16-linked-audio-voices.md.
  /// Note: 真人讲书切智能朗读在同一听书页完成 — 见
  /// .agents/notes/implemented/bug-fix/2026-09-18-audio-voice-switch-flash.md
  Future<void> _switchBookVersion(
    String targetId, {
    required String title,
    required String cover,
    required String toneId,
    BuildContext? replaceContext,
  }) async {
    _popSheet(replaceContext);
    try {
      await c._switchBookVersion(
        targetId,
        title: title,
        cover: cover,
        toneId: toneId,
      );
    } catch (_) {
      if (!mounted || c._closed) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('지금은 음성을 전환할 수 없습니다. 잠시 후 다시 시도하세요')));
    }
  }

  /// A voice row either switches the playing voice or opens another audio
  /// book, depending on the family it belongs to.
  void _onToneSelected(AudioTone tone) {
    if (c._narratorTones.any((narrator) => narrator.id == tone.id)) {
      unawaited(_switchNarrator(tone));
      return;
    }
    unawaited(_selectTone(tone.id));
  }

  Future<void> _openRelated(RelatedWork work) async {
    if (c._closed || work.id.isEmpty || c._switchingVersion) return;
    final generation = c._generation;
    _RoutePlayback? suspended;
    c._update(() => c._switchingVersion = true);
    try {
      // The app owns playback across routes; a standalone page keeps its old
      // release/restore contract when no application session owner exists.
      if (_owner == null) {
        suspended = await c._suspendForRoute(generation);
        if (suspended == null) return;
      }
      if (!mounted || c._closed) return;
      await openBookDetail(
        context,
        MediaItem(
          id: work.id,
          title: work.title,
          cover: work.cover,
          author: '',
          badge: work.label,
          ep: '',
          kind: work.kind == 'video' ? 'video' : 'book',
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('지금은 작품을 열 수 없습니다. 잠시 후 다시 시도하세요')));
    } finally {
      await c._restoreAfterRoute(suspended);
      c._update(() => c._switchingVersion = false);
    }
  }
}

/// Reviews sheet opened from the 书评 action.
class _AudioCommentsSheet extends StatefulWidget {
  final String bookId;
  final Future<BookCommentPage> Function(String bookId, {int offset})? loader;

  const _AudioCommentsSheet({required this.bookId, this.loader});

  @override
  State<_AudioCommentsSheet> createState() => _AudioCommentsSheetState();
}

class _AudioCommentsSheetState extends State<_AudioCommentsSheet> {
  BookCommentPage? _page;
  List<BookComment> _comments = const [];
  bool _failed = false;
  bool _loadingMore = false;
  bool _hasMore = false;
  int _nextOffset = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final loader = widget.loader;
    if (loader == null) {
      setState(() => _failed = true);
      return;
    }
    try {
      final page = await loader(widget.bookId);
      if (mounted) {
        setState(() {
          _page = page;
          _comments = page.comments;
          _hasMore = page.hasMore;
          _nextOffset = page.nextOffset;
        });
      }
    } on Exception {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _loadMore() async {
    final loader = widget.loader;
    if (loader == null || _loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final page = await loader(widget.bookId, offset: _nextOffset);
      if (!mounted) return;
      setState(() {
        _comments = [..._comments, ...page.comments];
        _hasMore = page.hasMore;
        _nextOffset = page.nextOffset;
        _loadingMore = false;
      });
    } on Exception {
      // The appended list stays; the footer flips back so it can be retried.
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final page = _page;
    final hasMore = _hasMore && widget.loader != null;
    return HomeSheetFrame(
      title: page?.headerLabel ?? '서평',
      children: [
        if (page != null && page.scoreLabel.isNotEmpty)
          Align(
            alignment: Alignment.centerRight,
            child: Text(
              page.scoreLabel,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: palette.muted),
            ),
          ),
        SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.55,
          child: _body(context, palette, page, hasMore),
        ),
      ],
    );
  }

  Widget _body(
    BuildContext context,
    HomePalette palette,
    BookCommentPage? page,
    bool hasMore,
  ) {
    if (_failed) {
      return Center(
        child: Text('지금은 서평을 불러올 수 없습니다', style: TextStyle(color: palette.muted)),
      );
    }
    if (page == null) {
      return Center(
        child: CircularProgressIndicator(color: palette.scheme.primary),
      );
    }
    if (_comments.isEmpty) {
      return Center(
        child: Text('아직 서평이 없습니다', style: TextStyle(color: palette.muted)),
      );
    }
    return _commentList(palette, hasMore);
  }

  Widget _commentList(HomePalette palette, bool hasMore) => ListView.builder(
    itemCount: _comments.length + (hasMore ? 1 : 0),
    itemBuilder: (context, index) => index >= _comments.length
        ? _moreRow(palette)
        : _commentTile(palette, _comments[index]),
  );

  Widget _moreRow(HomePalette palette) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Center(
      child: _loadingMore
          ? SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: palette.scheme.primary,
              ),
            )
          : TextButton(
              key: const Key('audio_comments_more'),
              onPressed: _loadMore,
              child: Text(
                '서평 더 불러오기',
                style: TextStyle(color: palette.accentText),
              ),
            ),
    ),
  );

  Widget _commentTile(HomePalette palette, BookComment comment) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                comment.userName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: palette.ink,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            Text(
              comment.relativeTime(),
              style: Theme.of(
                context,
              ).textTheme.labelSmall?.copyWith(color: palette.muted),
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (comment.text.isNotEmpty)
          Text(
            comment.text,
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(color: palette.ink, height: 1.65),
          ),
        if (comment.imageUrls.isNotEmpty) ...[
          if (comment.text.isNotEmpty) const SizedBox(height: 8),
          CommentImages(imageUrls: comment.imageUrls),
        ],
      ],
    ),
  );
}

/// Compact transport control.
///
/// With [label] it is the official icon-over-caption button used by 目录 / 定时
/// (`bin.xml`: 24dp icon + 12sp text); without it, a bare 24dp icon button
/// (上一章 / 下一章).
class _TransportButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool active;
  final String? label;

  const _TransportButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
    this.label,
  });

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final color = onTap == null
        ? palette.line
        : (active ? palette.accentText : palette.ink);
    final caption = label;
    if (caption == null) {
      return IconButton(
        tooltip: tooltip,
        onPressed: onTap,
        iconSize: 24,
        visualDensity: VisualDensity.compact,
        style: IconButton.styleFrom(
          foregroundColor: color,
          disabledForegroundColor: palette.line,
          minimumSize: const Size(48, 48),
        ),
        icon: Icon(icon),
      );
    }
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: Md3Shape.smallRadius,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 24, color: color),
                const SizedBox(height: 4),
                Text(
                  caption,
                  style: Theme.of(
                    context,
                  ).textTheme.labelSmall?.copyWith(color: color),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AudioCatalog extends StatefulWidget {
  final List<Chapter> chapters;
  final int currentIndex;

  /// 章节单位：真人讲书按「集」计，其它情况仍是「章」。
  final String unit;

  const _AudioCatalog({
    required this.chapters,
    required this.currentIndex,
    this.unit = '장',
  });

  @override
  State<_AudioCatalog> createState() => _AudioCatalogState();
}

class _AudioCatalogState extends State<_AudioCatalog> {
  late final _controller = ScrollController(
    initialScrollOffset: widget.currentIndex * 72.0,
  );
  String _query = '';

  String get _hintLabel => widget.unit == '회' ? '회차 이름이나 번호 검색' : '챕터 이름이나 번호 검색';

  String get _emptyLabel => widget.unit == '회' ? '일치하는 회차가 없습니다' : '일치하는 챕터가 없습니다';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    final indexes = [
      for (var index = 0; index < widget.chapters.length; index++)
        if (_query.isEmpty ||
            widget.chapters[index].title.toLowerCase().contains(_query) ||
            '${index + 1}' == _query)
          index,
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: TextField(
            decoration: InputDecoration(
              hintText: _hintLabel,
              hintStyle: TextStyle(color: palette.muted),
              prefixIcon: Icon(LucideIcons.search, color: palette.muted),
            ),
            onChanged: (value) {
              setState(() => _query = value.trim().toLowerCase());
              if (_controller.hasClients) _controller.jumpTo(0);
            },
          ),
        ),
        SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.55,
          child: indexes.isEmpty
              ? Center(
                  child: Text(
                    _emptyLabel,
                    style: TextStyle(color: palette.muted),
                  ),
                )
              : ListView.builder(
                  controller: _controller,
                  itemCount: indexes.length,
                  itemExtent: 72,
                  itemBuilder: (context, offset) =>
                      _row(context, indexes[offset], palette),
                ),
        ),
      ],
    );
  }

  Widget _row(BuildContext context, int index, HomePalette palette) {
    final chapter = widget.chapters[index];
    final current = index == widget.currentIndex;
    return ListTile(
      key: ValueKey('audio-chapter-$index'),
      selected: current,
      leading: Text('${index + 1}'),
      title: Text(chapter.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: chapter.volumeName.isEmpty
          ? null
          : Text(
              chapter.volumeName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
      trailing: current
          ? Icon(LucideIcons.audio_lines, color: palette.accentText)
          : null,
      onTap: () => Navigator.pop(context, index),
    );
  }
}

// Settings home.
//
// Layout ported from Wenku8_Flutter (revision ebcd7f1) `lib/pages.dart`
// SettingsPage: archive masthead + `FeatureEntry` section cards opening
// `ArchiveFeaturePage` option lists.
//
// Mechanical substitutions:
// - Upstream `LibraryState` settings are replaced by fqapp's preference
//   services; every fqapp setting, preference key and immediate-effect
//   behaviour is preserved (theme mode / e-ink / OLED, reading entry points,
//   listening, short drama playback, data and service pages).
// - `GlassSettingMenu` and the glass switch come from fqapp's vendored
//   `setting_menu.dart` / `glass_controls.dart`.
// - Upstream items fqapp does not have (force portrait, start page, combined
//   shelf, language, fonts, dictionaries, lane sync, widgets, frame rate,
//   low-performance mode, haptics) are intentionally absent, per the product
//   boundary: "do not add upstream settings fqapp lacks".
// - Windows keeps the existing two-pane `DesktopSettingsBody` inside the
//   archive shell so the desktop settings workflow is unchanged.

import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/app_theme.dart';
import '../services/audio_preferences.dart';
import '../services/desktop_platform.dart';
import '../services/native_player.dart';
import '../services/player_layout_preferences.dart';
import '../services/player_preferences.dart';
import '../services/book_open_preferences.dart';
import '../services/drama_mute_preferences.dart';
import '../services/library_store.dart';
import '../theme/md3.dart';
import '../widgets/desktop_settings_body.dart';
import '../widgets/settings/settings_archive_rows.dart';
import '../widgets/settings/settings_widgets.dart';
import '../widgets/settings/update_check_ui.dart';
import '../widgets/wenku/wenku_ui.dart';
import 'about_page.dart';
import 'kosync_settings_page.dart';
import 'api_service_page.dart';
import 'band_book_page.dart';
import 'cached_books_page.dart';
import 'cached_dramas_page.dart';
import 'library_backup_page.dart';
import 'settings_category_page.dart';
import 'system_tts_settings_page.dart';
import 'text_replacement_page.dart';

/// Settings home: a list of category entries (PiliPlus multi-level
/// navigation). Each category opens its own archive option page.
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    // 开关读的是 ValueNotifier：先把持久化的值读出来，读到后自动重绘。
    unawaited(BookOpenPreferences.instance.load());
    final categories = <SettingsCategory>[
      SettingsCategory(
        icon: SettingsCategoryIcons.appearance,
        title: '外观',
        subtitle: '테마 모드, OLED 순흑, 재생 화면 레이아웃',
        // 用 builder 而不是固定 items：切到深色 / 切回浅色后，分类页重建
        // 时会重新判定，OLED 行不必退出重进就能出现或消失。
        // 播放页布局只在手机端有效（Windows 由 DesktopVideoChrome 承担）。
        itemsBuilder: (context) => [
          _themeModeItem(),
          if (isDarkAppearance(
            systemBrightness: MediaQuery.platformBrightnessOf(context),
          ))
            _oledModeItem(),
          if (!isWindowsDesktop) _playerLayoutItem(),
        ],
      ),
      SettingsCategory(
        icon: SettingsCategoryIcons.reading,
        title: '阅读',
        subtitle: '읽기 진입, 본문 치환',
        items: [
          _shelfDirectReaderItem(),
          _discoverDirectReaderItem(),
          SettingsItem(
            icon: CupertinoIcons.textformat,
            title: '본문 치환',
            subtitle: '일반 텍스트 또는 정규식 치환 규칙 사용자 지정',
            onTap: (context, _) => Navigator.push(
              context,
              Md3SharedAxisPageRoute(
                builder: (_) => const TextReplacementPage(),
              ),
            ),
          ),
          if (!isWindowsDesktop)
            SettingsItem(
              icon: CupertinoIcons.bluetooth,
              title: '밴드 책 전송',
              subtitle: '샤오미 밴드에 연결해 책을 弦电子书 밴드 앱으로 보냅니다',
              onTap: (context, _) => Navigator.push(
                context,
                Md3SharedAxisPageRoute(builder: (_) => const BandBookPage()),
              ),
            ),
          SettingsItem(
            icon: CupertinoIcons.cloud_upload,
            title: '읽기 진행 동기화',
            subtitle: '여러 기기 간에 읽은 챕터 위치를 동기화합니다',
            onTap: (context, _) => Navigator.push(
              context,
              Md3SharedAxisPageRoute(
                builder: (_) => const KosyncSettingsPage(),
              ),
            ),
          ),
        ],
      ),
      SettingsCategory(
        icon: SettingsCategoryIcons.listening,
        title: '听书',
        subtitle: '백그라운드 재생, 알림 표시줄 제어, 시스템 낭독',
        items: [
          _backgroundAudioItem(),
          if (!isWindowsDesktop) _audioRateEngineItem(),
          SettingsItem(
            icon: CupertinoIcons.mic,
            title: '시스템 낭독',
            subtitle: 'TTS 엔진과 속도를 선택하며 로컬 책도 지원합니다',
            onTap: (context, _) => Navigator.push(
              context,
              Md3SharedAxisPageRoute(
                builder: (_) => const SystemTtsSettingsPage(),
              ),
            ),
          ),
        ],
      ),
      SettingsCategory(
        icon: SettingsCategoryIcons.drama,
        title: '短剧',
        subtitle: '재생',
        items: [
          _muteWhenColdStartItem(),
          if (!isWindowsDesktop) _floatingWindowItem(),
          if (!isWindowsDesktop) _videoDecoderItem(),
        ],
      ),
      SettingsCategory(
        icon: SettingsCategoryIcons.data,
        title: '数据',
        subtitle: '백업과 복원, 캐시, 읽기 및 재생 기록',
        items: [
          SettingsItem(
            icon: CupertinoIcons.folder,
            title: '백업 및 가져오기',
            subtitle: '이 기기 백업, 복원, Fanqie 책장 가져오기',
            onTap: (context, _) => Navigator.push(
              context,
              Md3SharedAxisPageRoute(builder: (_) => const LibraryBackupPage()),
            ),
          ),
          SettingsItem(
            icon: CupertinoIcons.book,
            title: '소설 오프라인 캐시',
            subtitle: '오프라인 이어 읽기, 사용량 확인, 캐시 정리',
            onTap: (context, _) => Navigator.push(
              context,
              Md3SharedAxisPageRoute(builder: (_) => const CachedBooksPage()),
            ),
          ),
          SettingsItem(
            icon: CupertinoIcons.play_rectangle,
            title: '숏드라마 오프라인 캐시',
            subtitle: '숏드라마 다운로드, 오프라인 재생, 캐시 정리',
            onTap: (context, _) => Navigator.push(
              context,
              Md3SharedAxisPageRoute(builder: (_) => const CachedDramasPage()),
            ),
          ),
          _clearHistItem(),
        ],
      ),
      SettingsCategory(
        icon: SettingsCategoryIcons.service,
        title: '服务',
        subtitle: '로컬 인터페이스 주소와 사용 가능한 엔드포인트',
        pageBuilder: (_) => const ApiServicePage(),
        items: const [],
      ),
      SettingsCategory(
        icon: SettingsCategoryIcons.update,
        title: '업데이트 및 공지',
        subtitle: '시작 시 업데이트 확인, 미러 선택',
        items: [
          _autoUpdateCheckItem(),
          _updateMirrorItem(),
          _checkUpdateNowItem(),
        ],
      ),
      SettingsCategory(
        icon: SettingsCategoryIcons.about,
        title: '关于',
        subtitle: '버전과 앱 정보',
        pageBuilder: (_) => const AboutPage(),
        items: const [],
      ),
    ];

    if (isWindowsDesktop) {
      // The desktop body keeps its two-pane workflow; the archive shell only
      // supplies the shared header and background.
      return WenkuPage(
        header: _header(context),
        child: Padding(
          padding: EdgeInsets.only(
            top:
                MediaQuery.paddingOf(context).top + FrostedHeader.toolbarHeight,
          ),
          child: DesktopSettingsBody(categories: categories),
        ),
      );
    }

    return WenkuPage(
      header: _header(context),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: ListView(
            key: const PageStorageKey('settings'),
            padding: featurePadding(context),
            children: [
              for (var index = 0; index < categories.length; index++) ...[
                if (index > 0) const SizedBox(height: 14),
                FeatureEntry(
                  key: ValueKey('settings-entry-${categories[index].title}'),
                  title: categories[index].title,
                  subtitle: categories[index].subtitle,
                  icon: categories[index].icon,
                  onTap: () => _openCategory(context, categories[index]),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Settings is opened as a route (the “我的” entry and the Windows rail),
  /// so the upstream tab-style [ArchiveMasthead] needs a way back. The
  /// masthead stays untouched; the back button only appears when this page
  /// actually sits on top of another route.
  static Widget _header(BuildContext context) {
    const masthead = ArchiveMasthead(title: '설정', code: '04 / SYSTEM PROFILE');
    if (!Navigator.of(context).canPop()) {
      return const Align(alignment: Alignment.centerLeft, child: masthead);
    }
    return Row(
      children: [
        GlassIconButton(
          icon: CupertinoIcons.back,
          label: '뒤로',
          onPressed: () => Navigator.maybePop(context),
        ),
        const SizedBox(width: 8),
        const Expanded(child: masthead),
      ],
    );
  }

  static void _openCategory(BuildContext context, SettingsCategory cat) {
    final pageBuilder = cat.pageBuilder;
    Navigator.push(
      context,
      Md3SharedAxisPageRoute(
        builder:
            pageBuilder ??
            (_) => SettingsCategoryPage(
              title: cat.title,
              items: cat.items,
              itemsBuilder: cat.itemsBuilder,
            ),
      ),
    );
  }

  // ── 外观 ──────────────────────────────────────────────────────────────

  /// 主题模式（参考 legado 的 themeMode）：跟随系统 / 浅色 / 深色 / 墨水屏
  /// 四选一，墨水屏既然也是一种外观就并进这个入口，不再单列一个开关。
  SettingsItem _themeModeItem() => SettingsItem(
    icon: CupertinoIcons.moon_stars,
    title: '테마 모드',
    rowBuilder: (context) => ListenableBuilder(
      listenable: Listenable.merge([themeModeNotifier, einkModeNotifier]),
      builder: (context, _) => GlassSettingMenu<_AppearanceChoice>(
        icon: CupertinoIcons.moon_stars,
        label: '테마 모드',
        value: _appearance,
        options: {
          for (final choice in _AppearanceChoice.values) choice: choice.label,
        },
        reduceMotion: MediaQuery.disableAnimationsOf(context),
        onChanged: (choice) => _setAppearance(context, choice),
      ),
    ),
  );

  /// 当前外观：墨水屏优先级最高（深色反白在墨水屏上残影最重），
  /// 没有开墨水屏时再按深色模式取值。
  _AppearanceChoice get _appearance {
    if (einkModeNotifier.value) return _AppearanceChoice.eink;
    switch (themeModeNotifier.value) {
      case ThemeMode.light:
        return _AppearanceChoice.light;
      case ThemeMode.dark:
        return _AppearanceChoice.dark;
      case ThemeMode.system:
        return _AppearanceChoice.system;
    }
  }

  /// 主题模式落盘：浅色 / 深色 / 跟随系统写 theme_mode，墨水屏另存
  /// eink_mode。选墨水屏时保留原先的浅色 / 深色值，退出墨水屏能回到它。
  Future<void> _setAppearance(
    BuildContext context,
    _AppearanceChoice choice,
  ) async {
    final eink = choice == _AppearanceChoice.eink;
    final mode = switch (choice) {
      _AppearanceChoice.system => ThemeMode.system,
      _AppearanceChoice.light => ThemeMode.light,
      _AppearanceChoice.dark => ThemeMode.dark,
      _AppearanceChoice.eink => themeModeNotifier.value,
    };
    einkModeNotifier.value = eink;
    themeModeNotifier.value = mode;
    // 墨水屏恒为浅色外观，OLED 纯黑无从生效：一并关掉，否则以后切回深色
    // 会被上一次的纯黑默默接管。
    if (eink) oledModeNotifier.value = false;
    try {
      final sp = await SharedPreferences.getInstance();
      final modeSaved = await sp.setString(themeModeKey, mode.name);
      final einkSaved = await sp.setBool(einkModeKey, eink);
      final oledSaved = eink ? await sp.setBool(oledModeKey, false) : true;
      if (!modeSaved || !einkSaved || !oledSaved) {
        throw StateError('Appearance preference was not saved');
      }
    } catch (_) {
      if (context.mounted) {
        md3ShowSnackBar(context, '외관이 변경되었지만 저장하지 못했습니다');
      }
    }
  }

  /// OLED 纯黑：画布纯黑省电，卡片 / 弹层保持近黑，靠描边撑住层次。
  /// 只在深色外观下显示（浅色 / 墨水屏没有可省的黑）。
  SettingsItem _oledModeItem() => SettingsItem(
    icon: CupertinoIcons.device_phone_portrait,
    title: 'OLED 순흑',
    rowBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: oledModeNotifier,
      builder: (context, value, _) => SettingsToggleRow(
        icon: CupertinoIcons.device_phone_portrait,
        title: 'OLED 순흑',
        description: '넓은 영역을 순흑으로 표시해 전력을 아끼며 다크 모드에서만 적용됩니다',
        value: value,
        onChanged: (v) => _setOledMode(context, v),
      ),
    ),
  );

  Future<void> _setOledMode(BuildContext context, bool value) async {
    oledModeNotifier.value = value;
    try {
      final sp = await SharedPreferences.getInstance();
      if (!await sp.setBool(oledModeKey, value)) {
        throw StateError('OLED preference was not saved');
      }
    } catch (_) {
      if (context.mounted) {
        md3ShowSnackBar(context, 'OLED 순흑이 변경되었지만 저장하지 못했습니다');
      }
    }
  }

  /// 播放页布局：沉浸式 / 横屏片源自动分屏 / 始终分屏。
  ///
  /// 只影响短剧播放页，Windows 隐藏（桌面已有 304dp 停靠选集面板）。
  SettingsItem _playerLayoutItem() => SettingsItem(
    icon: CupertinoIcons.rectangle_split_3x1,
    title: '재생 화면 레이아웃',
    rowBuilder: (context) => ValueListenableBuilder<PlayerLayoutMode>(
      valueListenable: PlayerLayoutPreferences.mode,
      builder: (context, value, _) => GlassSettingMenu<PlayerLayoutMode>(
        icon: CupertinoIcons.rectangle_split_3x1,
        label: '재생 화면 레이아웃',
        value: value,
        // 行内保留短标签（「自动分屏」），弹层里仍是完整说明性标签。
        valueLabel: value.shortLabel,
        options: {for (final mode in PlayerLayoutMode.values) mode: mode.label},
        reduceMotion: MediaQuery.disableAnimationsOf(context),
        onChanged: (mode) => _setPlayerLayout(context, mode),
      ),
    ),
  );

  Future<void> _setPlayerLayout(
    BuildContext context,
    PlayerLayoutMode value,
  ) async {
    final previous = PlayerLayoutPreferences.mode.value;
    if (previous == value) return;
    PlayerLayoutPreferences.mode.value = value;
    try {
      if (!await PlayerLayoutPreferences.save(value)) {
        throw StateError('Player layout preference was not saved');
      }
    } catch (_) {
      // 落盘失败就退回原选择，避免界面显示与实际不一致。
      PlayerLayoutPreferences.mode.value = previous;
      if (context.mounted) {
        md3ShowSnackBar(context, '재생 화면 레이아웃을 저장하지 못해 기존 설정으로 복원했습니다');
      }
    }
  }

  // ── 阅读 ──────────────────────────────────────────────────────────────

  /// issue #19 第 3 条：点书跳过详情页，直接按上次进度进阅读器（小说/漫画）。
  /// 切后台悬浮窗播放（#24，默认关）：开启且已授予悬浮窗权限时，切到
  /// 后台或锁屏用悬浮小窗继续播；关闭则切后台暂停（现有行为）。
  /// 开启时若无权限，先打开系统设置让用户授予，授予后回来再点一次。
  SettingsItem _floatingWindowItem() => SettingsItem(
    icon: CupertinoIcons.rectangle_on_rectangle,
    title: '백그라운드 플로팅 창 재생',
    rowBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: PlayerPreferences.floatingWindow,
      builder: (context, value, _) => SettingsToggleRow(
        icon: CupertinoIcons.rectangle_on_rectangle,
        title: '백그라운드 플로팅 창 재생',
        description: '백그라운드나 잠금 화면에서 플로팅 창으로 계속 재생하며 플로팅 창 권한이 필요합니다',
        value: value,
        // 系统授权页期间不能先把开关画成「开」；授权回来后才跟随偏好翻转。
        optimistic: false,
        onChanged: (enabled) => _setFloatingWindow(context, enabled),
      ),
    ),
  );

  Future<void> _setFloatingWindow(BuildContext context, bool enabled) async {
    if (!enabled) {
      await PlayerPreferences.setFloatingWindow(false);
      return;
    }
    if (await NativePlayer.canDrawOverlays()) {
      await PlayerPreferences.setFloatingWindow(true);
      return;
    }
    await NativePlayer.requestOverlayPermission();
    if (context.mounted) {
      md3ShowSnackBar(context, '시스템 설정에서 "다른 앱 위에 표시"를 허용한 뒤 돌아와서 켜세요');
    }
  }

  /// 默认关＝现有行为（先进详情页）。听书/短剧与加载失败时仍停留在详情页。
  ///
  /// 书架的「我的书」和发现入口分成两条（issue #103）：书架里的书点开多半是
  /// 接着读，首页/搜索里的书往往还要先看简介，一条全局开关会让两边互相干扰。
  SettingsItem _shelfDirectReaderItem() => SettingsItem(
    icon: CupertinoIcons.book,
    title: '책장에서 책을 눌러 바로 읽기',
    rowBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: BookOpenPreferences.instance.shelfDirectReader,
      builder: (context, value, _) => SettingsToggleRow(
        icon: CupertinoIcons.book,
        title: '책장에서 책을 눌러 바로 읽기',
        description: '책장과 읽기 기록에서 책을 누르면 상세 화면을 건너뛰고 지난 진행 위치부터 읽습니다',
        value: value,
        onChanged: (v) => BookOpenPreferences.instance.setShelfDirectReader(v),
      ),
    ),
  );

  SettingsItem _discoverDirectReaderItem() => SettingsItem(
    icon: CupertinoIcons.search,
    title: '홈과 검색에서 책을 눌러 바로 읽기',
    rowBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: BookOpenPreferences.instance.discoverDirectReader,
      builder: (context, value, _) => SettingsToggleRow(
        icon: CupertinoIcons.search,
        title: '홈과 검색에서 책을 눌러 바로 읽기',
        description: '홈, 검색, 랭킹, 작가 화면 등에서 책을 누르면 상세 화면을 건너뜁니다',
        value: value,
        onChanged: (v) =>
            BookOpenPreferences.instance.setDiscoverDirectReader(v),
      ),
    ),
  );

  // ── 听书 ──────────────────────────────────────────────────────────────

  SettingsItem _backgroundAudioItem() => SettingsItem(
    icon: CupertinoIcons.headphones,
    title: '백그라운드 듣기 및 유지',
    rowBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: AudioPreferences.instance.backgroundPlayback,
      builder: (context, value, _) => SettingsToggleRow(
        icon: CupertinoIcons.headphones,
        title: '백그라운드 듣기 및 유지',
        description: '백그라운드나 잠금 화면에서도 계속 재생하고 알림 표시줄에 컨트롤 카드를 고정합니다',
        value: value,
        onChanged: (v) => AudioPreferences.instance.setBackgroundPlayback(v),
      ),
    ),
  );

  /// 听书倍速的变速实现（issue #129）：默认交给系统混音器，高倍速下明显
  /// 没那么「电音」；内建 Sonic 作为厂商实现异常时的回退档。
  ///
  /// 与「视频解码器」同理：audio sink 在 build 时定型，新建播放器才生效。
  SettingsItem _audioRateEngineItem() => SettingsItem(
    icon: CupertinoIcons.speedometer,
    title: '오디오북 배속 엔진',
    rowBuilder: (context) => ValueListenableBuilder<AudioRateEngine>(
      valueListenable: AudioPreferences.instance.rateEngine,
      builder: (context, value, _) => GlassSettingMenu<AudioRateEngine>(
        icon: CupertinoIcons.speedometer,
        label: '오디오북 배속 엔진',
        value: value,
        options: {
          for (final engine in AudioRateEngine.values) engine: engine.label,
        },
        reduceMotion: MediaQuery.disableAnimationsOf(context),
        onChanged: AudioPreferences.instance.setRateEngine,
      ),
    ),
  );

  // ── 短剧 ──────────────────────────────────────────────────────────────

  /// 官方设置项「开启应用时默认静音」（`GlobalMuteConfig` 标题，持久层
  /// `open_mute_when_cold_start`，默认 false＝有声起播）。
  SettingsItem _muteWhenColdStartItem() => SettingsItem(
    icon: CupertinoIcons.volume_off,
    title: '앱 시작 시 기본 음소거',
    rowBuilder: (context) => ValueListenableBuilder<bool>(
      valueListenable: DramaMutePreferences.instance.muteWhenColdStart,
      builder: (context, value, _) => SettingsToggleRow(
        icon: CupertinoIcons.volume_off,
        title: '앱 시작 시 기본 음소거',
        description: '숏드라마에 들어가면 음소거로 재생하며 재생 화면에서 해제할 수 있습니다',
        value: value,
        onChanged: DramaMutePreferences.instance.set,
      ),
    ),
  );

  /// 视频解码器（issue #92）：硬解异常的机型可以手动切软解。
  ///
  /// 只有**新起的播放器**会采用新设置——ExoPlayer 的 renderer 在 build 时
  /// 定型，所以行内说明写明需重新进入播放页。
  SettingsItem _videoDecoderItem() => SettingsItem(
    icon: CupertinoIcons.videocam,
    title: '비디오 디코더',
    rowBuilder: (context) => const _VideoDecoderMenu(),
  );

  // ── 更新与公告 ───────────────────────────────────────────────────────

  /// 启动时静默检查更新（默认开）。数据源是公开仓的 update.json 单文件，
  /// 发现新版只引导跳转自定义链接，不从 GitHub 下载 APK。
  SettingsItem _autoUpdateCheckItem() => SettingsItem(
    icon: CupertinoIcons.arrow_down_circle,
    title: '시작 시 업데이트 확인',
    rowBuilder: (context) => const AutoUpdateCheckRow(),
  );

  /// 更新镜像：自动（并发测速、先回先赢）或手动钉死某一镜像。
  SettingsItem _updateMirrorItem() => SettingsItem(
    icon: CupertinoIcons.globe,
    title: '업데이트 미러',
    rowBuilder: (context) => const UpdateMirrorRow(),
  );

  /// 立即检查一次并展示结果（手动检查不受「已提示过该版本」去重）。
  SettingsItem _checkUpdateNowItem() => SettingsItem(
    icon: CupertinoIcons.refresh,
    title: '지금 업데이트 확인',
    subtitle: 'update.json에서 새 버전과 공지 확인',
    onTap: (context, _) => checkUpdateNow(context, autoPrompt: false),
  );

  // ── 数据 ──────────────────────────────────────────────────────────────

  SettingsItem _clearHistItem() => SettingsItem(
    icon: CupertinoIcons.trash,
    title: '기록 비우기',
    subtitle: '모든 읽기/재생 기록과 누적 시간 삭제',
    onTap: (context, setState) => _confirmClear(
      context,
      '기록 비우기',
      '모든 읽기/재생 기록과 누적 시간을 지울까요?',
      LibraryStore.instance.clearReadingData,
    ),
  );

  Future<void> _confirmClear(
    BuildContext context,
    String title,
    String message,
    Future<void> Function() action,
  ) async {
    final ok = await showSettingsConfirmDialog(
      context: context,
      title: title,
      message: message,
      confirmLabel: '비우기',
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    try {
      await action();
      if (context.mounted) {
        md3ShowSnackBar(context, '비웠습니다');
      }
    } catch (_) {
      if (context.mounted) {
        md3ShowSnackBar(context, '비우기에 실패했습니다. 다시 시도하세요');
      }
    }
  }
}

/// 视频解码器选择行：先读出持久化值，选择后把行内值同步为新选择。
///
/// Kept stateful so a save that only updates the decoder cache rebuilds the
/// selector; the upstream `StateSetter` refresh pattern is not needed here.
class _VideoDecoderMenu extends StatefulWidget {
  const _VideoDecoderMenu();

  @override
  State<_VideoDecoderMenu> createState() => _VideoDecoderMenuState();
}

class _VideoDecoderMenuState extends State<_VideoDecoderMenu> {
  VideoDecoderPreference _value = DecoderPreferenceCache.current;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final value = await PlayerPreferences.loadVideoDecoder();
      if (mounted) setState(() => _value = value);
    } catch (_) {
      // Keep the in-memory default when disk cannot be read.
    }
  }

  Future<void> _save(BuildContext context, VideoDecoderPreference value) async {
    if (value == _value) return;
    try {
      await DecoderPreferenceCache.set(value);
      if (mounted) setState(() => _value = value);
    } catch (_) {
      if (context.mounted) {
        md3ShowSnackBar(context, '디코더 설정을 저장하지 못했습니다');
      }
    }
  }

  @override
  Widget build(BuildContext context) =>
      GlassSettingMenu<VideoDecoderPreference>(
        icon: CupertinoIcons.videocam,
        label: '비디오 디코더',
        value: _value,
        options: {
          for (final value in VideoDecoderPreference.values) value: value.label,
        },
        reduceMotion: MediaQuery.disableAnimationsOf(context),
        onChanged: (value) => _save(context, value),
      );
}

/// 主题模式的可选项：三种深浅色模式 + 墨水屏。墨水屏本不是 ThemeMode，
/// 但用户眼里它就是第四种外观，所以放进同一个选择器（同 legado）。
enum _AppearanceChoice {
  system('시스템 설정 따르기'),
  light('라이트'),
  dark('다크'),
  eink('E-ink');

  const _AppearanceChoice(this.label);

  final String label;
}

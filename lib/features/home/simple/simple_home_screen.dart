import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../../core/ui_style.dart';
import '../../../providers/player_provider.dart';
import '../../../ui/theme.dart';
import '../../mini_player/mini_player.dart';
import '../../now_playing/now_playing_route.dart';
import '../../settings/settings_screen.dart';
import '../../library/library_bottom_nav.dart';
import '../../library/library_tabs.dart';
import '../../library/personal_dj_sheet.dart';
import '../../../widgets/queue_sheet.dart';
import '../../../core/debug_log.dart';

class SimpleHomeScreen extends StatefulWidget {
  const SimpleHomeScreen({super.key});

  @override
  State<SimpleHomeScreen> createState() => _SimpleHomeScreenState();
}

class _SimpleHomeScreenState extends State<SimpleHomeScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 10, vsync: this);
    _tabs.addListener(_onTab);
  }

  void _onTab() {
    if (!_tabs.indexIsChanging && mounted) setState(() {});
  }

  @override
  void dispose() {
    _tabs.removeListener(_onTab);
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    DebugLog.rebuild('SimpleHome');
    final libraryCount = context.select<PlayerProvider, int>(
      (player) => player.allTracks.length,
    );

    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ShaderMask(
              shaderCallback: (bounds) =>
                  AppTheme.primaryGradient.createShader(bounds),
              child: const Text(
                'NeonWave',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.3,
                ),
              ),
            ),
            if (libraryCount > 0)
              Padding(
                padding: const EdgeInsets.only(left: 10),
                child: Text(
                  '$libraryCount',
                  style: TextStyle(
                    color: AppTheme.textMuted,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
          ],
        ),
        actions: [
          IconButton(
            icon: Icon(
              Icons.auto_awesome_rounded,
              color: AppTheme.textSecondary,
            ),
            onPressed: () {
              showModalBottomSheet(
                context: context,
                backgroundColor: AppTheme.surface,
                isScrollControlled: true,
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                ),
                builder: (_) => const PersonalDJSheet(),
              );
            },
            tooltip: 'Personal DJ',
          ),
          IconButton(
            icon: Icon(
              Icons.queue_music_rounded,
              color: AppTheme.textSecondary,
            ),
            onPressed: () {
              showModalBottomSheet<void>(
                context: context,
                backgroundColor: AppTheme.surface,
                isScrollControlled: true,
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                ),
                builder: (_) => const QueueSheet(),
              );
            },
            tooltip: 'Очередь',
          ),
          IconButton(
            icon: Icon(Icons.album_rounded, color: AppTheme.textSecondary),
            onPressed: () => context.read<UiStyleController>().setStyle(
              PlayerUIStyle.coverFlow3D,
            ),
            tooltip: '3D Cover Flow',
          ),
          IconButton(
            icon: Icon(Icons.settings_rounded, color: AppTheme.textSecondary),
            onPressed: () {
              Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
            },
            tooltip: 'Настройки',
          ),
        ],
      ),
      body: LibraryTabs(
        controller: _tabs,
        showTabBar: false,
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            MiniPlayer(
              onExpand: () {
                Navigator.of(context).push(nowPlayingRoute());
              },
            ),
            LibraryBottomNav(
              current: _tabs.index.clamp(0, 9),
              accent: AppTheme.accent,
              onSelect: (i) {
                if (_tabs.index != i) {
                  setState(() => _tabs.index = i);
                }
              },
            ),
          ],
        ),
      ),
    );
  }
}

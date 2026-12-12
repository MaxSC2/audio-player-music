import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/radio_station.dart';
import '../../providers/player_provider.dart';
import '../../services/external_links.dart';
import '../../services/radio_browser_service.dart';
import '../../services/radio_store.dart';
import '../../ui/theme.dart';
import '../../widgets/neon_snack.dart';

/// Онлайн-радио: каталог Radio Browser, избранное и ручная HTTPS-ссылка.
///
/// Воспроизведение идёт через общий PlayerProvider, поэтому работают
/// уведомление, аудиофокус, пауза с гарнитуры и фоновый режим. HTTP-потоки
/// не поддерживаются: приложение не включает cleartext-трафик.
class RadioScreen extends StatefulWidget {
  const RadioScreen({super.key});

  @override
  State<RadioScreen> createState() => _RadioScreenState();
}

class _RadioScreenState extends State<RadioScreen> {
  final RadioBrowserService _service = RadioBrowserService();
  final RadioStore _store = RadioStore();
  final TextEditingController _searchController = TextEditingController();

  Timer? _searchDebounce;
  int _request = 0;
  bool _loading = false;
  bool _favoritesLoaded = false;
  bool _usingCache = false;
  String? _error;
  String _query = '';
  String? _tag;
  int _tab = 0;
  List<RadioStation> _catalog = <RadioStation>[];
  List<RadioStation> _favorites = <RadioStation>[];

  static const _tags = <_TagFilter>[
    _TagFilter('Все', null),
    _TagFilter('Jazz', 'jazz'),
    _TagFilter('Rock', 'rock'),
    _TagFilter('Electronic', 'electronic'),
    _TagFilter('Classical', 'classical'),
    _TagFilter('Chillout', 'chillout'),
    _TagFilter('Pop', 'pop'),
    _TagFilter('News', 'news'),
  ];

  @override
  void initState() {
    super.initState();
    unawaited(_loadInitial());
  }

  @override
  void dispose() {
    _request++;
    _searchDebounce?.cancel();
    _searchController.dispose();
    _service.dispose();
    super.dispose();
  }

  Future<void> _loadInitial() async {
    final favorites = await _store.loadFavorites();
    final cached = await _store.loadCatalog();
    if (!mounted) return;
    setState(() {
      _favorites = favorites;
      _favoritesLoaded = true;
      if (cached.isNotEmpty) {
        _catalog = cached;
        _usingCache = true;
      }
    });
    await _loadCatalog(showError: cached.isEmpty);
  }

  Future<void> _loadCatalog({bool showError = true}) async {
    final request = ++_request;
    if (mounted) {
      setState(() {
        _loading = true;
        if (showError) _error = null;
      });
    }
    try {
      final stations = await _service.search(query: _query, tag: _tag);
      if (!mounted || request != _request) return;
      setState(() {
        _catalog = stations;
        _usingCache = false;
        _error = null;
        _loading = false;
      });
      if (_query.isEmpty && _tag == null) {
        unawaited(_store.saveCatalog(stations));
      }
    } catch (error) {
      if (!mounted || request != _request) return;
      final message = error is RadioCatalogException
          ? error.message
          : 'Не удалось загрузить каталог радио.';
      setState(() {
        _loading = false;
        _error = message;
        _usingCache = _catalog.isNotEmpty;
      });
    }
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 450), () {
      if (!mounted) return;
      final next = value.trim();
      if (next == _query) return;
      setState(() => _query = next);
      unawaited(_loadCatalog());
    });
  }

  void _selectTag(String? tag) {
    if (_tag == tag) return;
    setState(() => _tag = tag);
    unawaited(_loadCatalog());
  }

  Future<void> _play(RadioStation station) async {
    final player = context.read<PlayerProvider>();
    if (player.isLiveStream && player.currentTrack?.uri == station.url) {
      unawaited(player.togglePlay());
      return;
    }
    try {
      await player.playUrl(
        station.url,
        title: station.name,
        artist: station.country?.trim().isNotEmpty == true
            ? station.country!.trim()
            : 'Онлайн-радио',
        live: true,
      );
    } catch (_) {
      if (!mounted) return;
      showNeonSnack(
        context,
        'Не удалось запустить «${station.name}». Проверьте соединение.',
        icon: Icons.radio_rounded,
        accent: AppTheme.accentPink,
      );
    }
  }

  Future<void> _toggleFavorite(RadioStation station) async {
    final existing = _favorites.indexWhere((item) => item.url == station.url);
    setState(() {
      if (existing >= 0) {
        _favorites = List<RadioStation>.from(_favorites)..removeAt(existing);
      } else {
        _favorites = <RadioStation>[station, ..._favorites];
      }
    });
    await _store.saveFavorites(_favorites);
  }

  bool _isFavorite(RadioStation station) {
    return _favorites.any((item) => item.url == station.url);
  }

  Future<void> _showStationMenu(RadioStation station) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.play_arrow_rounded),
              title: const Text('Слушать'),
              onTap: () => Navigator.pop(sheetContext, 'play'),
            ),
            if (station.isLocal)
              ListTile(
                leading: const Icon(Icons.edit_rounded),
                title: const Text('Переименовать'),
                onTap: () => Navigator.pop(sheetContext, 'rename'),
              ),
            ListTile(
              leading: const Icon(Icons.vertical_align_top_rounded),
              title: const Text('Переместить наверх'),
              onTap: () => Navigator.pop(sheetContext, 'top'),
            ),
            ListTile(
              leading: Icon(
                Icons.delete_outline_rounded,
                color: AppTheme.accentPink,
              ),
              title: Text(
                'Удалить из избранного',
                style: TextStyle(color: AppTheme.accentPink),
              ),
              onTap: () => Navigator.pop(sheetContext, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'play':
        await _play(station);
      case 'top':
        setState(() {
          _favorites = <RadioStation>[
            station,
            ..._favorites.where((item) => item.url != station.url),
          ];
        });
        await _store.saveFavorites(_favorites);
      case 'delete':
        await _toggleFavorite(station);
      case 'rename':
        await _renameStation(station);
    }
  }

  Future<void> _renameStation(RadioStation station) async {
    final controller = TextEditingController(text: station.name);
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('Переименовать станцию'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Название'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (!mounted || name == null || name.isEmpty) return;
    final renamed = RadioStation.local(name: name, url: station.url);
    if (renamed == null) return;
    setState(() {
      _favorites = <RadioStation>[
        for (final item in _favorites)
          item.url == station.url ? renamed : item,
      ];
    });
    await _store.saveFavorites(_favorites);
  }

  bool _isCurrent(RadioStation station) {
    final player = context.watch<PlayerProvider>();
    return player.isLiveStream && player.currentTrack?.uri == station.url;
  }

  Future<void> _showAddDialog() async {
    final nameController = TextEditingController();
    final urlController = TextEditingController();
    String? errorText;
    final station = await showDialog<RadioStation>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              backgroundColor: AppTheme.surface,
              title: const Text('Добавить станцию'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameController,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: 'Название (необязательно)',
                      hintText: 'Моя любимая станция',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: urlController,
                    keyboardType: TextInputType.url,
                    decoration: const InputDecoration(
                      labelText: 'HTTPS-ссылка на поток',
                      hintText: 'https://...',
                    ),
                  ),
                  if (errorText != null) ...[
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        errorText!,
                        style: TextStyle(
                          color: AppTheme.accentPink,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Отмена'),
                ),
                FilledButton(
                  onPressed: () {
                    final url = urlController.text.trim();
                    if (!ExternalLinks.isSecureStreamUrl(url)) {
                      setDialogState(() {
                        errorText =
                            'Нужна прямая HTTPS-ссылка. HTTP-потоки отключены.';
                      });
                      return;
                    }
                    final item = RadioStation.local(
                      name: nameController.text,
                      url: url,
                    );
                    if (item == null) {
                      setDialogState(() {
                        errorText = 'Не удалось разобрать ссылку.';
                      });
                      return;
                    }
                    Navigator.of(dialogContext).pop(item);
                  },
                  child: const Text('Добавить'),
                ),
              ],
            );
          },
        );
      },
    );
    nameController.dispose();
    urlController.dispose();
    if (station == null || !mounted) return;
    setState(() {
      _favorites = <RadioStation>[station, ..._favorites];
      _tab = 1;
    });
    await _store.saveFavorites(_favorites);
    if (!mounted) return;
    showNeonSnack(
      context,
      '«${station.name}» добавлена в избранное',
      icon: Icons.radio_rounded,
      accent: AppTheme.accentGreen,
    );
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<PlayerProvider>();
    return Scaffold(
      backgroundColor: AppTheme.background,
      appBar: AppBar(
        backgroundColor: AppTheme.background,
        foregroundColor: AppTheme.textPrimary,
        title: const Text(
          'Онлайн-радио',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        actions: [
          IconButton(
            onPressed: _showAddDialog,
            tooltip: 'Добавить HTTPS-ссылку',
            icon: const Icon(Icons.add_link_rounded),
          ),
          IconButton(
            onPressed: _loading ? null : () => _loadCatalog(),
            tooltip: 'Обновить каталог',
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
              child: SegmentedButton<int>(
                segments: const [
                  ButtonSegment(
                    value: 0,
                    icon: Icon(Icons.public_rounded),
                    label: Text('Каталог'),
                  ),
                  ButtonSegment(
                    value: 1,
                    icon: Icon(Icons.favorite_rounded),
                    label: Text('Избранное'),
                  ),
                ],
                selected: <int>{_tab},
                onSelectionChanged: (value) {
                  setState(() => _tab = value.first);
                },
              ),
            ),
            if (_tab == 0) ..._buildCatalogHeader(),
            Expanded(
              child: _tab == 0 ? _buildCatalog() : _buildFavorites(),
            ),
            if (player.currentTrack?.isLive == true) _buildNowPlaying(player),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildCatalogHeader() {
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: TextField(
          controller: _searchController,
          onChanged: _onSearchChanged,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: 'Поиск станции по названию',
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: _searchController.text.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.clear_rounded),
                    onPressed: () {
                      _searchController.clear();
                      _onSearchChanged('');
                    },
                  ),
            filled: true,
            fillColor: AppTheme.surfaceLight,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ),
      SizedBox(
        height: 38,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          itemCount: _tags.length,
          separatorBuilder: (_, __) => const SizedBox(width: 8),
          itemBuilder: (context, index) {
            final filter = _tags[index];
            final selected = _tag == filter.value;
            return ChoiceChip(
              label: Text(filter.label),
              selected: selected,
              onSelected: (_) => _selectTag(filter.value),
              selectedColor: AppTheme.accent.withValues(alpha: 0.24),
              side: BorderSide(
                color: selected ? AppTheme.accent : AppTheme.cardBorder,
              ),
            );
          },
        ),
      ),
      if (_usingCache)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          child: Row(
            children: [
              Icon(Icons.offline_bolt_rounded,
                  size: 15, color: AppTheme.accentAmber),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Показан сохранённый каталог: сеть или каталог недоступны.',
                  style: TextStyle(
                    color: AppTheme.accentAmber,
                    fontSize: 11,
                  ),
                ),
              ),
            ],
          ),
        ),
      const SizedBox(height: 4),
      if (_loading && _catalog.isNotEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16),
          child: LinearProgressIndicator(minHeight: 2),
        ),
    ];
  }

  Widget _buildCatalog() {
    if (_loading && _catalog.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_catalog.isEmpty) {
      return _buildMessage(
        icon: Icons.radio_rounded,
        title: _error == null ? 'Станции не найдены' : 'Каталог недоступен',
        subtitle: _error ??
            'Попробуйте изменить запрос или выбрать другой жанр. '
                'Можно добавить станцию по прямой HTTPS-ссылке.',
        actionLabel: 'Повторить',
        onAction: () => _loadCatalog(),
      );
    }
    return RefreshIndicator(
      onRefresh: () => _loadCatalog(),
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 18),
        itemCount: _catalog.length,
        separatorBuilder: (_, __) => const SizedBox(height: 6),
        itemBuilder: (context, index) {
          final station = _catalog[index];
          return _StationTile(
            station: station,
            favorite: _isFavorite(station),
            current: _isCurrent(station),
            onTap: () => _play(station),
            onFavorite: () => _toggleFavorite(station),
          );
        },
      ),
    );
  }

  Widget _buildFavorites() {
    if (!_favoritesLoaded) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_favorites.isEmpty) {
      return _buildMessage(
        icon: Icons.favorite_border_rounded,
        title: 'Пока нет избранных станций',
        subtitle: 'Добавьте станцию из каталога или вставьте прямую '
            'HTTPS-ссылку на поток.',
        actionLabel: 'Добавить ссылку',
        onAction: _showAddDialog,
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 18),
      itemCount: _favorites.length,
      separatorBuilder: (_, __) => const SizedBox(height: 6),
      itemBuilder: (context, index) {
        final station = _favorites[index];
        return _StationTile(
          station: station,
          favorite: true,
          current: _isCurrent(station),
          onTap: () => _play(station),
          onFavorite: () => _toggleFavorite(station),
          onMore: () => _showStationMenu(station),
        );
      },
    );
  }

  Widget _buildMessage({
    required IconData icon,
    required String title,
    required String subtitle,
    required String actionLabel,
    required VoidCallback onAction,
  }) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(28, 60, 28, 20),
      children: [
        Icon(icon, size: 52, color: AppTheme.textMuted),
        const SizedBox(height: 14),
        Text(
          title,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: AppTheme.textPrimary,
            fontSize: 17,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          subtitle,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: AppTheme.textSecondary,
            fontSize: 13,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 18),
        Center(
          child: FilledButton.icon(
            onPressed: onAction,
            icon: const Icon(Icons.refresh_rounded),
            label: Text(actionLabel),
          ),
        ),
      ],
    );
  }

  Widget _buildNowPlaying(PlayerProvider player) {
    final track = player.currentTrack!;
    final subtitle = player.isReconnecting
        ? 'Переподключение…'
        : player.lastPlaybackError != null
            ? 'Поток недоступен'
            : 'LIVE · онлайн-радио';
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppTheme.accent.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              gradient: AppTheme.primaryGradient,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.radio_rounded, color: Colors.white),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: player.lastPlaybackError != null
                        ? AppTheme.accentPink
                        : AppTheme.textMuted,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () => unawaited(player.togglePlay()),
            tooltip: player.isPlaying ? 'Пауза' : 'Играть',
            icon: Icon(
              player.isPlaying
                  ? Icons.pause_circle_filled_rounded
                  : Icons.play_circle_fill_rounded,
              color: AppTheme.accent,
              size: 34,
            ),
          ),
          IconButton(
            onPressed: () => unawaited(player.clearQueue()),
            tooltip: 'Остановить радио',
            icon: Icon(
              Icons.stop_circle_outlined,
              color: AppTheme.textSecondary,
              size: 30,
            ),
          ),
        ],
      ),
    );
  }
}

class _TagFilter {
  final String label;
  final String? value;

  const _TagFilter(this.label, this.value);
}

class _StationTile extends StatelessWidget {
  final RadioStation station;
  final bool favorite;
  final bool current;
  final VoidCallback onTap;
  final VoidCallback onFavorite;
  final VoidCallback? onMore;

  const _StationTile({
    required this.station,
    required this.favorite,
    required this.current,
    required this.onTap,
    required this.onFavorite,
    this.onMore,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color:
          current ? AppTheme.accent.withValues(alpha: 0.12) : AppTheme.surface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 9, 4, 9),
          child: Row(
            children: [
              _StationArtwork(station: station),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      station.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppTheme.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      station.subtitle.isEmpty
                          ? (station.isLocal ? 'Моя ссылка' : 'Радио')
                          : station.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppTheme.textMuted,
                        fontSize: 11,
                      ),
                    ),
                    if (!station.lastCheckOk)
                      Text(
                        'Станция давно не проверялась',
                        style: TextStyle(
                          color: AppTheme.accentAmber,
                          fontSize: 10,
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                onPressed: onFavorite,
                tooltip: favorite ? 'Убрать из избранного' : 'В избранное',
                icon: Icon(
                  favorite
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  color: favorite ? AppTheme.accentPink : AppTheme.textMuted,
                  size: 21,
                ),
              ),
              Icon(
                current
                    ? Icons.graphic_eq_rounded
                    : Icons.play_circle_outline_rounded,
                color: current ? AppTheme.accentGreen : AppTheme.textSecondary,
                size: 26,
              ),
              if (onMore != null)
                IconButton(
                  onPressed: onMore,
                  tooltip: 'Действия',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.more_vert_rounded,
                    color: AppTheme.textMuted,
                    size: 20,
                  ),
                )
              else
                const SizedBox(width: 6),
            ],
          ),
        ),
      ),
    );
  }
}

class _StationArtwork extends StatelessWidget {
  final RadioStation station;

  const _StationArtwork({required this.station});

  @override
  Widget build(BuildContext context) {
    final fallback = Container(
      width: 46,
      height: 46,
      decoration: BoxDecoration(
        gradient: AppTheme.primaryGradient,
        borderRadius: BorderRadius.circular(11),
      ),
      alignment: Alignment.center,
      child: Text(
        station.initials,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 18,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
    final favicon = station.favicon;
    if (favicon == null) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(11),
      child: Image.network(
        favicon,
        width: 46,
        height: 46,
        fit: BoxFit.cover,
        errorBuilder: (_, __, ___) => fallback,
      ),
    );
  }
}

# NeonWave — Единый реестр находок и работ

Дата: 2026-12-12 · Ветки: `feat/mood-mixer-duplicate-confidence` · Последняя версия кода: **v1.1.312 (v147)**

Это **единственный** список багов/задач. Всё, что уже проверено и найдено — здесь,
чтобы не искать заново по коду. Рядом — `FUNCTIONAL_AUDIT.md`, `REVIEW_2026-12-11.md` и `DEVELOPMENT_PLAN_2026.md`.

Обозначения: `✅` сделано · `⬜` открыто · `⏳` требует проверки на устройстве.
Приоритеты: **C** критично · **H** высоко · **M** средне · **L** низко.

---

## 0. v147 (1.1.312) — 10-полосный ручной эквалайзер, JSON-бэкап профиля, офлайн-метаданные, 24ч DNA, радио и Simple BottomNav

| ID | Что сделано | Файлы |
|---|---|---|
| **F-EQ-10** | Полноценный 10-полосный ручной эквалайзер (`31..16k Hz`, `-12..+12 дБ`) с мастер-переключателем Вкл/Выкл (`setEqualizerEnabled`), пользовательским пресетом `Свой (Custom)` (`setCustomEqualizerGains`, `previewCustomEqualizerBand`), быстрым тумблером X-Boost, таймаутом 2 с на нативные каналы EQ и обёрткой `Material(type: transparency)` для строк пресетов | `providers/player_provider.dart`, `widgets/equalizer_dialog.dart` |
| **F-BACKUP** | JSON-резервное копирование и восстановление профиля (`exportProfileBackup` / `importProfileBackup`): избранное (`favoriteKeys` + `favoriteIds`), плейлисты, история, закладки, ручные жанры, снимки очереди, настройки EQ/аудио, стиль UI и палитра (`PaletteController.importBackup`); объединение без потери существующих данных и защита от битого JSON | `providers/player_provider.dart`, `state/palette_controller.dart`, `features/settings/settings_screen.dart` |
| **F-OFFLINE** | Переключатель «Только офлайн» (`offlineMetadataOnly`) в Настройках: отключает фоновые запросы жанров к iTunes/MusicBrainz; добавлен негативный кэш (`genre_negative_cache`) и rate-limit MusicBrainz `≤ 1 req/s` | `providers/player_provider.dart`, `features/settings/settings_screen.dart` |
| **F-DNA-24H** | В `PlayerProvider` добавлен кэшируемый `playsByHour` (24 корзины), а в `MusicDnaTab` — 24-часовой график активности с подсветкой пикового часа | `providers/player_provider.dart`, `features/library/music_dna_tab.dart` |
| **F-RADIO-UX** | В `RadioScreen` добавлено меню действий для избранных станций (переименовать локальную, переместить наверх, удалить) и кнопка «Остановить радио» на LIVE-панели | `features/radio/radio_screen.dart` |
| **U-SIMPLE-NAV** | `SimpleHomeScreen` переведён на компактную нижнюю навигацию `LibraryBottomNav` (единый UX с `Cinematic`, `Neon`, `Cardwave`) | `features/home/simple/simple_home_screen.dart` |
| **B-DISPOSE** | Добавлен флаг `_disposed` в `PlayerProvider._notify()`, исключающий вызов `notifyListeners()` из отложенного микротаска после `dispose()` | `providers/player_provider.dart` |
| **тесты** | `flutter analyze --no-pub` — 0 замечаний; `flutter test --no-pub` — **214 из 214 тестов** проходят (35 файлов, включая `test/v147_eq_backup_offline_test.dart`) | `test/v147_eq_backup_offline_test.dart` |

---

## 0. v146 — живая смешанная очередь (Shuffle), паритет всех 5 стилей и экранов, файловая безопасность

| ID | Что сделано | Файлы |
|---|---|---|
| **BUG-SHUFFLE-01** | Полностью переработан Shuffle: `_originalPlaylist` хранит исходный порядок, а `applyShuffle(true)` / `toggleShuffle()` синхронно переставляют сам `_playlist` (текущий трек на индекс `0`) и бесшовно пересобирают нативное окно `just_audio` (`_reconcileNativeWindowAroundCurrent` через `removeAudioSourceRange` + `insertAudioSources`) без прерывания звука; нативный gapless `autoAdvance` играет перемешанную очередь; `applyShuffle(false)` возвращает `_originalPlaylist`; `playShuffled` активирует `shuffleMode` во всех коллекциях | `providers/player_provider.dart`, `widgets/collection_cards.dart` |
| **BUG-QUEUE-01** | В `QueueSheet` добавлены кнопки `Shuffle` (тап — вкл/выкл, long-press — перетасовать заново), `Очистить очередь` (`clearQueue`) и удаление отдельных строк (`removeFromQueue`); заголовок защищён `Expanded` на узких экранах `320×640` | `widgets/queue_sheet.dart` |
| **BUG-UI-01/02** | Паритет 5 стилей: в `CinematicNowPlayingScreen` включён `fullControls: true` (`Shuffle` + `Repeat`) и кнопка `Очередь`; в `NeonNowPlayingScreen` добавлена кнопка `Очередь`; в `CardWaveNowPlayingScreen` добавлена кнопка `Функции плеера` (`PlayerFeatureRow` в шторке без роста высоты для `320×640`) и русифицированы заголовки; в `CoverFlowHomeScreen` / `CoverFlowNowPlayingScreen` добавлены `Очередь` и меню `⋮` (`TrackActionsSheet`); кнопка `Очередь` добавлена во все Home-экраны (`Simple`, `Neon`, `Cardwave`, `CoverFlow`); свайпы треков добавлены в `CinematicMiniPlayer` и `SimpleMiniPlayer` | `features/now_playing/**`, `features/home/**`, `features/mini_player/**` |
| **BUG-BOOKMARK-01** | Добавлен `playTrackAtPosition(track, pos)` с ожиданием загрузки трека перед `seek`, исправлен сброс позиции закладок в `0:00` в `TrackBookmarksSheet` и «Моих моментах»; в шторку закладок добавлена кнопка `Добавить закладку`, в `EqualizerDialog` — `Сбросить (Flat)` и `Закрыть` | `providers/player_provider.dart`, `widgets/track_bookmarks_sheet.dart`, `widgets/equalizer_dialog.dart`, `features/library/library_tabs.dart` |
| **BUG-PLAYLIST-01 & UX** | Создан экран папки `FolderDetailScreen` (`Слушать`, `Перемешать`, `В очередь`, `Скрыть папку`); в `PlaylistDetailScreen` добавлены удаление трека из плейлиста (`extraTrailing`), `Перемешать`, `В очередь`, поддержка `smart_*` подборок, `MiniPlayer` и `controller.dispose()`; исправлен регистрозависимый поиск в «Избранном»; добавлены быстрые панели `Слушать / Перемешать` и расширенный мультивыбор; исправлены `bottomInset` и вёрстка `CategoryTab` / `MusicDnaTab`; оживлены кнопки в `NeonCollectionScreen` и `SmartPlaylistsSheet` | `screens/folder_detail_screen.dart`, `screens/playlist_detail_screen.dart`, `screens/artist_detail_screen.dart`, `features/collection/neon_collection_screen.dart`, `features/library/**`, `widgets/track_tile.dart` |
| **BUG-DATA-01..03 & CI** | Проверены исправления P1 из `REVIEW_2026-12-11.md` (`sameSource` в `MainActivity.kt`, `verifyCopies` для `PendingMoveEntry`, `needs: quality` в CI); дополнительно в `MediaHashCache` добавлена сверка микросекундного `mtime` файла на диске (`fileModifiedUs`) для инвалидации SHA-256 при in-place правке без `dateModified`, а в ручном переносе и карантине — фильтр обязательного 64-символьного SHA-256 перед удалением источников | `services/media_hash_cache.dart`, `features/library/media_organizer_screen.dart`, `providers/player_provider.dart` |
| **тесты** | `flutter analyze --no-pub` — 0 замечаний; `flutter test --no-pub` — **209 из 209 тестов** проходят (34 тестовых файла, включая `test/v146_shuffle_and_ui_fixes_test.dart`) | `test/v146_shuffle_and_ui_fixes_test.dart` |

---

## 0. v145 — палитра, Cardwave, таймер сна, Repeat A-B, очередь и MediaSession

| ID | Что сделано | Файлы |
|---|---|---|
| **R-145-01** | Сохранение своей палитры (`_index == -1`): `PaletteController.init()` больше не сбрасывает `-1` в `0`, когда декодирована пользовательская палитра | `state/palette_controller.dart` |
| **R-145-02** | Направление вылета карты в Cardwave: `_throwCard()` теперь уводит карту в сторону свайпа (`-620` влево, `+620` вправо) | `features/now_playing/card_wave/card_wave_player_body.dart` |
| **R-145-03** | `renameQueueSnapshot`: замена имени выполняется до удаления старого владельца, исключён `RangeError` и перезапись соседнего снимка | `providers/player_provider.dart` |
| **R-145-04** | Сброс Repeat A-B при смене трека или очистке очереди | `providers/player_provider.dart` |
| **R-145-05** | Таймер сна: токен отмены прерывает fade при отмене/старте трека; `positionDiscontinuityStream` ловит границу каждого источника (включая `LoopMode.one`), плавное затухание идёт в последние 8 секунд текущей композиции, счётчик N треков уменьшается на каждом реальном переходе; `ProcessingState.completed` остаётся резервом для последнего источника | `providers/player_provider.dart`, `widgets/sleep_timer_dialog.dart` |
| **R-145-06** | `removeFromQueue` / `deleteTrack`: уведомление UI и виджетов при удалении последнего трека, сохранение паузы при удалении текущего, точечный `removeAudioSourceAt` для не-текущих в `deleteTrack` | `providers/player_provider.dart` |
| **R-145-09/10/11** | `PlayerAudioHandler` слушает `processingStateStream` и `speedStream`; исправлена гонка `AudioVisualizer.ensureStarted()`; `LoudnessEnhancer` отключается при off; `CoverFlowHomeScreen` переведён на `context.select` и `albumEntries` | `services/audio_handler.dart`, `services/audio_visualizer.dart`, `features/home/cover_flow/cover_flow_home_screen.dart` |
| **тесты** | Добавлены регрессионные тесты для палитры, Cardwave, снимков, Repeat A-B, удаления очереди, MediaSession, окончания отдельного трека, `LoopMode.one`, fade-out и счётчика N композиций | `test/palette_controller_test.dart`, `test/card_wave_swipe_test.dart`, `test/v145_player_fixes_test.dart` |

---

## 0. v144 — шторка снова показывает текущий трек

| ID | Что сделано | Файлы |
|---|---|---|
| **N3** | При переходе за границу нативного окна MediaSession оставалась старая очередь: новый `MediaItem` мелькал, затем `queueIndex` возвращал название и обложку прошлого трека. Окно теперь синхронизируется после `seek`, а `mediaItem` публикуется вместе с очередью по явному provider-индексу | `providers/player_provider.dart`, `services/audio_handler.dart` |
| **N4** | Поздняя загрузка обложки старого трека больше не перезаписывает метаданные нового: арт публикуется только если трек всё ещё текущий | `services/audio_handler.dart` |
| **тесты** | Добавлен тест замены окна MediaSession: очередь, текущий `MediaItem` и `queueIndex` должны переключиться вместе | `test/media_session_queue_test.dart` |

---

## 0. v143 — Cardwave: колоды плейлистов и альбомов

| ID | Что сделано | Файлы |
|---|---|---|
| **C-playlist-deck** | Плейлисты в Cardwave показаны как колоды: три карты со сдвигом, верхняя с обложкой первого трека, золотым кантом, счётчиком и отдельной кнопкой play | `features/library/card_wave_deck.dart`, `features/library/library_tabs.dart` |
| **C-album-deck** | Альбомы в сетке используют тот же deck-компонент с обложкой, исполнителем, числом треков и меню альбома; для Cardwave сетка включена по умолчанию | `features/library/card_wave_deck.dart`, `features/library/library_tabs.dart` |
| **C-deck-style** | Заголовок плейлистов, кнопка создания, сортировка, фильтры альбомов и строки списка перекрашены под тёмный стол с золотом | `features/library/library_tabs.dart` |
| **тесты** | Smoke-тест колоды: текст, play не открывает коллекцию, длинное название помещается в компактную плитку | `test/card_wave_deck_test.dart` |

---

## 0. v142 — Cardwave: стол дилера и нижняя навигация

| ID | Что сделано | Файлы |
|---|---|---|
| **C-nav** | Cardwave-дом переведён на компактную нижнюю навигацию: 5 пунктов + «Ещё», мини-плеер и общий нижний отступ библиотеки вместо верхнего скролла из 9 вкладок | `features/home/card_wave/card_wave_home_screen.dart` |
| **C-table** | Полноэкранный Cardwave-плеер собран как стол дилера: карта 2:3 с золотым кантом, веер соседних треков, карточные контролы и золотой прогресс | `features/now_playing/card_wave/card_wave_player_body.dart`, `card_wave_now_playing_screen.dart` |
| **C-swipe** | Свайп влево сдаёт следующую карту, вправо возвращает предыдущую; короткий жест возвращает карту на место, срабатывает haptic | `features/now_playing/card_wave/card_wave_player_body.dart` |
| **C-back** | Тап переворачивает карту рубашкой: следующие треки колоды, счётчик и переход в полную очередь | `features/now_playing/card_wave/card_wave_player_body.dart` |
| **C-theme** | Палитра Cardwave вынесена в общий файл, чтобы дом и плеер не дублировали цвета и не создавали циклические импорты | `features/now_playing/card_wave/card_wave_theme.dart` |
| **тесты** | Направление свайпа и smoke-тесты стола на 360×800 и 320×640; проверены лицевая сторона, рубашка и отсутствие overflow | `test/card_wave_swipe_test.dart`, `test/card_wave_player_test.dart` |

---

## 0. v141 — P0: компактная навигация и настройки

| ID | Что сделано | Файлы |
|---|---|---|
| **U-nav** | Нижняя навигация вместо скролла из 9 вкладок: 5 крупных целей — «Треки», «Плейлисты», «Альбомы», «Исполнители», «Ещё». Редкие разделы (Папки, Избранное, История, DNA, Категории) открываются в аккуратной шторке с отметкой текущего; ничего не обрезается | `features/library/library_bottom_nav.dart` |
| **U-nav2** | Навигация показывает «Ещё» активной для любого вторичного раздела и открывает шторку повторным нажатием; переходы сохраняют прежний `TabController` библиотеки | `features/library/library_bottom_nav.dart` |
| **U-style** | Выбор стиля интерфейса — сетка 2×2 с иконкой, названием и коротким описанием вместо `SegmentedButton`, где ломались «Простой», «Кино» и «Неон» | `features/settings/settings_screen.dart` |
| **U-palette** | Палитры выстроены сеткой 4 колонки без горизонтального скролла и обрезанного последнего цвета; «Своя» стоит рядом с пресетами | `features/settings/settings_screen.dart` |
| **U-version** | В «О приложении» показывается настоящая версия из `PackageInfo` вместо захардкоженной 1.0.0 | `features/settings/settings_screen.dart`, `pubspec.yaml` |
| **U-longpress** | Подсказка про долгое нажатие теперь соответствует поведению: Neon и Cinematic используют общий `MiniPlayer`, поэтому long-press переключает стиль во всех четырёх стилях | `features/home/neon/neon_home_screen.dart`, `features/home/cinematic/cinematic_home_screen.dart` |
| **тесты** | Добавлены тесты компактной навигации и шторки «Ещё» на ширине 360 px; `flutter analyze` чист, 70 тестов проходят | `test/library_bottom_nav_test.dart` |

---

## 0. v140 — неоновый мини-плеер: только play/pause и свайпы

| ID | Что сделано | Файлы |
|---|---|---|
| **U-neon-mini** | Для стиля neon добавлен отдельный мини-плеер: одна кнопка play/pause, без prev/next. Свайп влево — следующий трек, вправо — предыдущий; короткие касания открывают полноэкранный плеер | `features/mini_player/neon/neon_mini_player.dart`, `features/home/neon/neon_home_screen.dart` |
| **U-swipe** | Свайп с интерактивным сдвигом карточки, порогом по расстоянию/скорости, haptic-откликом и плавной анимацией смены трека; отмена жеста сбрасывает сдвиг | `features/mini_player/neon/neon_mini_player.dart` |
| **тесты** | Добавлены тесты направления свайпа; `flutter analyze` чист, 68 тестов проходят | `test/neon_mini_swipe_test.dart` |

---

## 0. v139 — простой полноэкранный splash

| ID | Что сделано | Файлы |
|---|---|---|
| **U-splash2** | Исправлена левая половина экрана: `AnimatedSwitcher` давал splash loose-констрейнты, и внутренний `Stack` сжимался до ширины контента. Теперь `layoutBuilder` использует `StackFit.expand`, а splash — `SizedBox.expand`; добавлен тест на полный размер и центрирование | `features/boot/boot_gate.dart`, `test/boot_gate_test.dart` |
| **U-clean** | Splash упрощён: убраны тяжёлые фоновые painter'ы и волна, остались аккуратный логотип, мягкое свечение, прогресс и подпись стиля. Анимация перестраивает только логотип, а не весь `Scaffold` | `features/boot/boot_gate.dart` |
| **тесты** | `flutter analyze` чист, 65 тестов проходят | `test/` |

---

## 0. v138 — независимая JSON-страховка настроек и стилевой splash

| ID | Что сделано | Файлы |
|---|---|---|
| **R-rescue** ⏳ | Критичные настройки (`ui_style`, `cinematic_theme`, `palette_mode`, `palette_custom`, `theme_mode`, `sort_order`, `favorite_ids`, `repeat_mode`, `shuffle_mode`, `x_boost`) дублируются в `neonwave_rescue.json` в `Android/media/com.example.audio_player`. При старте выбирается более свежая копия: файл новее prefs или prefs пусты. Это обходит потерю/зависание SharedPreferences; требует проверки на устройстве | `rescue_store.dart`, `MainActivity.kt` |
| **R-native** | Нативный канал `neonwave/rescue`: `load` читает JSON, legacy `FlutterSharedPreferences`, `rescue_saved_at` и пишет диагностическую строку; `save` атомарно (temp+rename) обновляет JSON. Диагностика: `neonwave_diagnostics.log`, читается из Termux без root | `MainActivity.kt` |
| **R-145-07** | Время снимка берётся из `savedAt` в JSON; Android и Dart используют mtime файла только при отсутствии корректного timestamp в payload. Это не зависит от точности `setLastModified()` на файловой системе | `MainActivity.kt`, `rescue_store.dart` |
| **R-145-08** | Избранное сохраняет устойчивые `favorite_keys` по пути или нормализованным метаданным. Старые `favorite_ids` мигрируют на первом сканировании; далее ID пересчитываются, чтобы их повторное использование не отмечало чужую композицию | `player_provider.dart`, `favorite_identity.dart` |
| **R-wire** | `main.dart` создаёт `RescueStore`, передаёт его провайдеру и контроллерам; `_bootstrap` ждёт rescue; на `paused/detached` вызывается `flush()`. Провайдер при недоступных prefs грузит избранное/сортировку/repeat/shuffle/X-Boost из rescue | `main.dart`, `player_provider.dart` |
| **R-ui** | Стиль, cinematic-тема, палитра и light/dark читаются из rescue до ожидания prefs; prefs-ожидание ограничено 2 с. Смена стиля/палитры пишется в оба хранилища | `ui_style.dart`, `palette_controller.dart` |
| **U-splash** | Экран загрузки теперь отдельный для каждого стиля: Simple (градиент/кольца), Cover Flow 3D (стопка обложек), Cinematic (letterbox/луч/кинолента), Neon (сетка/волны/scanlines). Стиль берётся из `UiStyleController` до открытия HomeScreen | `features/boot/boot_gate.dart` |
| **R-install** | Важно: локальная сборка без `key.properties` подписана debug-ключом, а CI — release. Установка локального APK поверх CI требует удаления приложения и стирает data. Для проверки использовать только APK из CI, не удаляя приложение | `tool/build_apk.sh`, README |
| **тесты** | Полный прогон после R-145-07: 89 тестов passed; избранное дополнительно проверено 4 тестами идентичности и 5 тестами `v145_player_fixes_test.dart`. `dart analyze` по изменённым Dart-файлам — без замечаний | `test/rescue_store_test.dart`, `test/favorite_identity_test.dart` |

---

## 0. v137 — prefs загружаются раньше аудио (регрессия с v135)

| ID | Что сделано | Файлы |
|---|---|---|
| **R-prefs** | Найдена причина сброса стиля/избранного/сортировки: с v135 `_attachPlayerStreams()` и `setSpeed()` уходили в platform channel **до** `SharedPreferences.getInstance()`. На части устройств инициализация ExoPlayer/аудиоэффектов задерживала `getAll()`, prefs не успевали за таймаут, и все записи молча пропадали | `player_provider.dart` |
| **R-order** | `SharedPreferences.getInstance()` теперь запускается в `main()` сразу после `ensureInitialized()` — до создания `AudioPlayer`, equalizer и loudness. Провайдер и контроллеры получают один и тот же future, а аудио-стримы/audio_session стартуют только после запроса prefs | `main.dart`, `ui_style.dart`, `palette_controller.dart` |
| **R-speed** | Убран ранний `setSpeed()` из `_attachPlayerStreams()`: скорость применяется в `_loadSettings()` после prefs, как в рабочей v131/241 | `player_provider.dart` |
| **тесты** | Добавлены тесты: стиль и палитра, выбранные до `init()`, сохраняются после загрузки prefs | `test/prefs_race_test.dart` |

---

## 0. v136 — сортировка, избранное и поздняя загрузка настроек

| ID | Что сделано | Файлы |
|---|---|---|
| **P-state** | Устранена гонка старта: если `SharedPreferences` приходят позже 3 с, запоздавший `_loadSettings` теперь пересортировывает уже загруженную библиотеку и сбрасывает `_visibleCache`/`_favoriteCache`; выбор сортировки, сделанный до загрузки, не перетирается (`_sortTouched`) и сохраняется после | `player_provider.dart` |
| **P-fav** | `_loadFavorites` больше не оставляет пустой кеш: после загрузки он инвалидирует производные кеши, обновляет флаги `isFavorite` у треков и сохраняет объединённый список. Тапы по сердечку до готовности prefs складываются в очередь и применяются поверх сохранённых | `player_provider.dart` |
| **P-collections** | Плейлисты и история, изменённые до готовности prefs, не теряются: используются dirty-флаги, слияние и отложенная запись после загрузки; `clearHistory` не воскрешает старую историю. Запись коллекций до загрузки больше не может затереть сохранённое пустым списком | `player_provider.dart` |
| **P-repeat** | Repeat/shuffle/X-Boost теперь сохраняются и восстанавливаются; поздняя загрузка не перетирает выбор, сделанный в первые секунды | `player_provider.dart` |
| **P-ui** | `UiStyleController` и `PaletteController` не перезаписывают стиль/палитру/тему, если пользователь успел их сменить до завершения `init()` | `ui_style.dart`, `palette_controller.dart` |
| **P-resume** | Если prefs загрузились поздно, «продолжить слушать» восстанавливает сохранённую очередь/позицию, но только если пользователь ещё не начал воспроизведение | `player_provider.dart` |
| **P-del** | Удаление трека сразу сохраняет изменения избранного и плейлистов | `player_provider.dart` |
| **—** | Чтение критичных prefs стало типобезопасным (`_readBool/_readDouble/_readInt/_readString`), один битый ключ не срывает загрузку остальных настроек | `player_provider.dart` |
| **тесты** | `flutter analyze` чист, 58 тестов проходят | `test/` |

---

## 0. v135 — прогресс/seek и сохранность данных

| ID | Что сделано | Файлы |
|---|---|---|
| **C4** | Подписки на `positionStream`/`durationStream` создаются до любых `await`; `audio_session` грузится в фоне с таймаутом 5 с, `SharedPreferences` — 3 с. Раньше зависшая инициализация оставляла UI без потока позиции: звук играл, а время показывало `0:00` и seek не работал (в шторке прогресс шёл отдельно) | `player_provider.dart` |
| **H-history** ⏳ | Установка была **поверх** старой версии, значит данные не должны были удалиться. В v137 prefs загружаются до аудио-инициализации; dirty-флаги и отложенная запись остаются. Нужно проверить на устройстве, сохраняются ли новые изменения | `player_provider.dart`, `main.dart` |
| **V-wave** | Неоновый визуализатор переработан: вместо плотного частокола — плавная зеркальная волна с градиентом, свечением, центральной осью и мягким спектральным фоном; реальные 48 полос пересэмплируются в 40 | `live_equalizer.dart` |
| **—** | При старте трека длительность сразу берётся из метаданных, а позиция сбрасывается в 0 — слайдер работает даже до первого события `durationStream` | `player_provider.dart` |
| **тесты** | `flutter analyze` чист, 58 тестов проходят | `test/` |

---

## 0. v134 — брендированный экран загрузки

| ID | Что сделано | Файлы |
|---|---|---|
| **U-boot** | Вместо чёрного ожидания при старте показывается NeonWave-splash с пульсирующим логотипом, эквалайзером и подписью «Запускаем плеер…». HomeScreen открывается после прогрева настроек/провайдера (максимум 4 с) и библиотеки при уже выданном доступе (максимум 3 с), аудио-сервис догружается в фоне | `features/boot/boot_gate.dart`, `main.dart` |
| **—** | Нативная launch-тема больше не чисто чёрная: фон `#0B0C16` и иконка приложения по центру ещё до первого кадра Flutter | `android/app/src/main/res/drawable/launch_background.xml` |
| **H-history** ⬜→⏳ | История и ДНК опустели после обновления поверх старой версии. Данные лежат в `SharedPreferences` (`history`); исправление загрузки/prefs и слияние истории — в v135. Нужно проверить на устройстве | `player_provider.dart` |

---

## 0.1 v133 — защита от чёрного экрана на старте ⏳

| ID | Что сделано | Файлы |
|---|---|---|
| **C3** | UI запускается до тяжёлой инициализации: `palette/uiStyle` грузятся с лимитом 2 с, `PlayerProvider.ready` — 4 с, `AudioService.init` — после первого кадра. Раньше любой зависший `SharedPreferences`/`audio_session`/сервис навсегда блокировал `runApp` → чёрный экран. Требует проверки на устройстве, где воспроизвелась 242 | `lib/main.dart` |
| **—** | Таймауты логируются в `DebugLog`, а ошибка инициализации провайдера показывается в диагностике; UI остаётся доступным | `lib/main.dart` |

---

## 0.2 v132 — плейлисты, мультивыбор и авторелизы

| ID | Что сделано | Файлы |
|---|---|---|
| **F-p1** | Из экрана плейлиста можно сразу добавить треки: кнопка в шапке, пункт меню и CTA в пустом плейлисте. Уже добавленные треки показываются неактивными с подписью | `playlist_detail_screen.dart`, `track_pick_sheet.dart` |
| **F-p2** | Пакетное добавление треков в плейлист: одна запись в prefs и один notify вместо цикла; дубли игнорируются; используется также при импорте M3U и промпт-плейлистах | `player_provider.dart` |
| **F-u1** | Long-press + drag в списках «Треки» и «Избранное»: выделяется непрерывный диапазон, якорь и базовая выборка сохраняются, есть haptic feedback | `library_tabs.dart`, `selection_range.dart` |
| **F-u2** | Видимая кнопка «Выбрать несколько» в шапке; мультивыбор больше не спрятан только за long-press; действия «В плейлист / В избранное / Удалить» применяются к выбранному | `library_tabs.dart` |
| **CI** | Push в `master` теперь публикует GitHub Release с `NeonWave.apk` (последний релиз — `--latest`), артефакт CI сохранён | `.github/workflows/build-apk.yml` |
| **тесты** | 58 тестов (+5 на range-выделение), `flutter analyze` чист | `test/selection_range_test.dart` |

---

## 0.3 v131 — merged-пакет PR #2 и UX-полировка

| ID | Что сделано | Файлы |
|---|---|---|
| **B9** | MediaSession получает только текущее нативное окно очереди (`setQueueWindow`), а не 6k+ `MediaItem`; локальный индекс MediaSession маппится в индекс провайдера для `skipToQueueItem`; окно синхронизируется при attach/rebuild/insert | `audio_handler.dart`, `player_provider.dart` |
| **B5** | Оптимистичный `_currentIndex` пишется только если запрос `playAt` ещё актуален (`_playReqSeq` + границы очереди) — проверено, закрыто | `player_provider.dart` |
| **F10** | Android Auto: browse-дерево (все треки, избранное, недавние, плейлисты) с пейджингом + `automotive_app_desc.xml` и meta-data в манифесте. Нужна проверка на устройстве/эмуляторе AA | `audio_handler.dart`, `AndroidManifest.xml` |
| **F4** | Sleep timer: добавлен режим «после N дослушанных треков» (1/3/5/10), счётчик уменьшается на завершении трека, работает с fade-out; минуты и треки взаимоисключающие | `player_provider.dart`, `sleep_timer_dialog.dart` |
| **F3** | Устранён двойной gain: поправка трека идёт только через `setVolume`, X-Boost — только через `LoudnessEnhancer`; Auto Balance off больше не применяет выученную поправку | `player_provider.dart` |
| **—** | Crossfade обложек: `CachedArtwork` плавно меняет арт при смене трека (stale-while-revalidate + 260 мс) | `cached_artwork.dart` |
| **—** | Очередь открывается рядом с текущим треком, а не с начала (важно для 6k) | `queue_sheet.dart` |
| **—** | Ошибки воспроизведения видны в диагностике; битая custom-палитра не роняет старт; lazy-load библиотеки для cold start Android Auto; M3U-матчинг стал path-aware; вынесены `RecommendationEngine`, `M3uMatcher` | несколько файлов |
| **тесты** | 53 теста (было 33): media session window, palette, M3U, recommendation engine, очередь; `flutter analyze` чист | `test/` |

---

## 1. Уже исправлено (не искать повторно)

| ID | Версия | Что было | Файл |
|---|---|---|---|
| **C1** | v94 | `currentIndex`/`currentTrack` возвращали индекс внутри нативного окна без `_nativeOffset` → на очередях >81 играл «не тот» трек (мини-плеер, шторка, виджет, подсветка) | `player_provider.dart` (геттеры) |
| **C2** | v94 | `AndroidManifest.xml` в репо был не тот, что собирал CI: не было `WAKE_LOCK`, `FOREGROUND_SERVICE(_MEDIA_PLAYBACK)`, `POST_NOTIFICATIONS`, `<service AudioService foregroundServiceType="mediaPlayback">` → локальные сборки без фонового воспроизведения | `AndroidManifest.xml`, `build-apk.yml` |
| **H1** | v94 | `Permission.audio` на Android ≤12 всегда denied (вне скоупа: целевая платформа 13+) | `player_provider.dart` |
| **H2** | v94 | Удаление трека «успешно» до подтверждения системного диалога → UI врал при «Отмене» | `MainActivity.kt` (`onActivityResult`) |
| **H3** | v94 | `_switchingSource` без `try/finally` → «залипал», плеер переставал реагировать до перезапуска | `player_provider.dart` |
| **M1** | v94 | `playbackState.add` на каждый тик (~5 Гц) → маршалинг + перерисовка шторки | `audio_handler.dart` (троттл 1 Гц) |
| **M2** | v94 | Полный список id очереди писался в SharedPreferences каждые 5 с | `player_provider.dart` |
| **M3** | v94 | `isFavorite` — линейный поиск по списку избранного (O(n·m) на тап ♥) | `player_provider.dart` (`Set<int>`) |
| **M4** | v94 | `_allTracks.indexWhere` внутри циклов по истории (до ~2 млн сравнений) | `player_provider.dart` (`_tracksById`) |
| **M7** | v94 | Неограниченные кэши обложек (байты + temp-файлы) | `widget_service.dart`, `audio_handler.dart` (LRU 24/40) |
| **P1** | v115 | Свайп-кнопки не подходили под стиль плеера | `swipe_reveal.dart` (стили simple/3D/neon/cinematic) |
| **R1** | v116 | Гонка пересборки окна: два быстрых `next()` → `setAudioSources` завершались не в том порядке → `seek` по чужому offset | `_sliceBuildSeq`, `_playReqSeq` |
| **R2** | v116 | `_extendRadio` без guard → дубли треков при двойном next на конце | `_radioExtending` |
| **L5** | v116 | Skip-счётчик срабатывал на `previous()` (навигация ≠ «не понравилось») | `player_provider.dart` |
| **D1** | v116 | Resume по индексу, а не по track id → «продолжить» могло стартовать чужой трек | `last_track_id` + фолбэк |
| **D2** | v116 | Рост `_skipCount`/букмарок без лимита | caps 800→500, 30/трек, 400 треков |
| **S1** | v117 | **ANR при перемотке**: `Slider.onChanged` → `seek()` на каждый пиксель → `positionStream` → `positionTick` → ребилд → `onChanged` → бесконечная петля, переполнение платформенного канала | все 4 экрана → `SeekSlider` (`lib/widgets/seek_slider.dart`) |
| **N0** | v118 | «В очередь» перезапускала играющий трек (`_rebuildPlaylist` → `setAudioSources`) | `insertAudioSource(s)` вместо пересборки |
| **N1** | v118 | `_nativeLength` не обновлялся после вставки → на коротких очередях лишний `setAudioSources` (рестарт текущего трека) | `_nativeLength += tracks.length` |
| **N2** | v118 | Шторка/локскрин/виджет не узнавали о вставке в очередь | `_audioHandler?.setQueue(_playlist)` |
| **N3** | v118 | Пакетное «в очередь» **разворачивало порядок** альбома (цикл `insert(cur+1, …)`) | `addManyToQueueNext(List)` |
| **S2** | v119 | **Кнопки свайпа не нажимались** («В очередь»/«Избранное»/«Скрыть»): полоса лежала ПОД тайлом, а у тайла `GestureDetector(behavior: opaque)` на всю ширину; `Transform.translate` двигает только отрисовку → тап доставался `_toggleClose` | `swipe_reveal.dart` (полоса перенесена ПОВЕРХ, выезжает через `Transform.translate`) |

Дополнительно (v117): умные автоплейлисты («Топ недели», «Свежее», «Часто пропускаемые», «Неизведанное»), импорт M3U/M3U8, `schema_version=2`.

### v122 — пакет «аудио»

| ID | Что сделано | Файл |
|---|---|---|
| **B1** | Настоящий shuffle: порядок — перестановка Фишера–Йетса (`_shuffleOrder`/`_shufflePos`), раунд проигрывается целиком, повторов нет; `previous()` идёт по порядку раунда. Было: случайный индекс по модулю времени | `player_provider.dart` |
| **B2** | Repeat-one нативно: `setLoopMode(LoopMode.one)` (раньше — ручной `seek` уже ПОСЛЕ старта следующего трека, слышен хвост). Ручной путь оставлен фолбэком (`_nativeLoopOne`) | `player_provider.dart` |
| **B4** | Визуализатор глушится при уходе с экрана: `AudioVisualizer.acquire()/release()` (счётчик потребителей), `stop()` сбрасывает `_requested` и уровни; отказ в разрешении больше не «защёлкивает» поток | `audio_visualizer.dart`, `live_equalizer.dart` |
| **F6** | EQ/X-Boost пере-применяются после звонка (конец interruption) и смены устройства вывода; гейт `_lastEqApplied` сбрасывается | `player_provider.dart` |

### v123 — перф/логика

| ID | Что сделано | Файл |
|---|---|---|
| **B10** | Поиск с debounce 200 мс (`Timer` + отмена в `dispose` и на «очистить») — раньше каждый символ прогонял всю библиотеку ×3 `toLowerCase()` | `library_tabs.dart` |
| **B23** | Ложный «skip» убран: автопереход доигравшего трека (`_onTrackComplete`) вызывает `next(userInitiated: false)`; статистика пропусков теперь отражает только действия пользователя | `player_provider.dart` |

### v124 — фичи

| ID | Что сделано | Файл |
|---|---|---|
| **F4** | Таймер сна: **плавное затухание** (~8 c, 20 шагов, громкость восстанавливается после паузы) + опция **«дослушать текущий трек»**. Переключатели в диалоге, выбор сохраняется в prefs (`sleep_fade`, `sleep_until_end`) | `player_provider.dart`, `sleep_timer_dialog.dart` |
| **F1** | **Экспорт M3U** (симметрично импорту): `exportM3U()` / `queueAsM3U` / `playlistTracks()`, диалог в настройках — очередь или любой плейлист → в буфер обмена | `player_provider.dart`, `settings_screen.dart` |
| **F3-задел** | Появилось управление громкостью: `_volume` + `setVolume()` (сохраняется в prefs) — база для регулятора в плеере и ReplayGain | `player_provider.dart` |

---

### v130 — очередь drag&drop + «сохранить как плейлист» (P2 / F7)

| ID | Что сделано | Файл |
|---|---|---|
| **F7** | Drag&drop очереди: `ReorderableListView.builder` + `onReorderItem` (актуальный API — `onReorder` устарел после v3.41), `buildDefaultDragHandles: false` + ручка `ReorderableDragStartListener`, поэтому тап по строке по-прежнему запускает трек | `queue_sheet.dart` |
| **F7** | `moveInQueueRaw(oldIndex, target)`: `ReorderableListView` отдаёт `target` уже скорректированным по удалению (повторно не вычитаем); порядок списка меняется **синхронным** срезом, нативно — `moveAudioSource(fromLocal, toLocal)` внутри окна, при выходе за окно — `_rebuildPlaylist()`; корректируются `_currentIndex` и shuffle-раунд | `player_provider.dart` |
| **F7** | `saveQueueAsPlaylist(name)`: очередь → именованный плейлист через `createPlaylist` (дедуп имён B15: повтор имени вернёт существующий id) + кнопка с диалогом имени в шапке очереди | `player_provider.dart`, `queue_sheet.dart` |
| **N8** | Найдено тестом: **перерисовка очереди ждала нативный ответ** — `_notify` стоял после `await moveAudioSource`, поэтому порядок в UI (и нативный) обновлялся только по возврату платформенного вызова. Теперь состояние публикуется сразу после мутации списка, нативная работа — следом | `player_provider.dart` |
| **N9** | Найдено тестом: **пока перенос в полёте, `currentIndex`/`currentTrack` указывали на соседний трек** — геттеры читают числовой индекс just_audio, который пересчитывается только по завершении `concatenatingMove`. Добавлен флаг `_queueMoving` (+`_queueMoveSeq`): на время переноса отдаём собственный `_currentIndex` | `player_provider.dart` |
| **N10** | Найдено тестом: строки очереди вызывали framework-assertion `ListTile background color or ink splashes may be invisible` (ListTile внутри декорированного `Container` без `Material`) → ink-эффекты тапа не рисовались. Обёрнуто в `Material(type: transparency)` | `queue_sheet.dart` |
| **тесты** | `test/queue_sheet_integration_test.dart` — реальные `PlayerProvider` + `QueueSheet` на заглушке аудио-каналов: (1) жест за ручку меняет очередь в провайдере и в UI; (2) реальный `onReorderItem` двигает нативную очередь (`moves`) **без** перезагрузки (`loads` = 1). Удалён `queue_reorder_test.dart`: он копировал старый контракт `onReorder` вместо вызова кода | `test/` |

### Проверено кодом (v130) — закрыто попутно, из реестра перенесено

| ID | Что проверено | Файл |
|---|---|---|
| **B3** | Удаление **не текущего** трека идёт без пересборки окна: `removeAudioSourceAt(local)` + `_nativeLength -= 1` + `setQueue`; за границей окна — фолбэк на `_rebuildPlaylist()` | `player_provider.dart` |
| **B6** | Свайп «В очередь» с `await` + `try/catch` → snackbar «Не удалось добавить в очередь» (не fire-and-forget) | `library_tabs.dart` |
| **B7** | `SeekSlider.onChangeEnd` сразу фиксирует `_displayPos` — микро-отскока ползунка нет | `seek_slider.dart` |
| **B13** | `AudioTrack.copyWith` умеет сбрасывать nullable-поля через `AudioTrack.unset` и `_sentinel` | `models/audio_track.dart` |
| **B14** | `_loadFavorites` пропускает непарсящиеся записи (`int.tryParse` + `whereType<int>`) — id=0 в избранное больше не попадает | `player_provider.dart` |
| **B15** | `renameQueueSnapshot(old, new)` (уникальность имён: занятое имя вытесняет старого владельца) + UI переименования в очереди | `player_provider.dart`, `queue_sheet.dart` |
| **B16** | Контроллеры диалогов «по ссылке» и «текст/имя» диспозятся в `.then((_) => …dispose())` | `settings_screen.dart` |
| **B18** | `playlist!` убран — в колбэке меню локальная non-null переменная | `screens/playlist_detail_screen.dart` |
| **B20** | `DateTime.now()` в build-путях заменён кэшем `_today` на уровне State; оставшийся вызов — в обработчике выбора даты | `library_tabs.dart`, `music_dna_tab.dart` |
| **B12** | `SwipeAction.tooltip` больше не мёртвое поле: иконка действия обёрнута в `Tooltip` (long-press подсказка + семантика) | `swipe_reveal.dart` |

---

## 2. Открытые баги

###  Критичные / блокирующие
Пока не найдено открытых. Все критичные (C1, C2, S1, S2) закрыты.

### 🟠 Высокие

| ID | Симптом | Причина / где | Как фиксить |
|---|---|---|---|
| **B24** | **Плавающий:** в стиле Neon после удаления текущего трека всё приложение однажды стало тёмным/чёрным; следующий трек слышно. Перезапуск не помог, пока воспроизведение продолжалось; после остановки музыки интерфейс появился. Повторить сразу не удалось | Версия приложения: **1.1.300**. Один подтверждённый эпизод; повтор без сбоя. Возможна зависимость от состояния устройства/плеера, причина не установлена. Не считать связь с визуализатором доказанной | При следующем эпизоде до остановки музыки снять `adb logcat` и Flutter diagnostics; записать модель Android, было ли выдано RECORD_AUDIO и тип удаления (системное подтверждение/без него). Затем повторить в другом стиле и сверить |
| **B1** | **Shuffle — не shuffle.** Трек может сыграть дважды, пока не сыграют все; модульное смещение | `_playRandom()`: `index = microsecondsSinceEpoch % _playlist.length`, защита только от немедленного повтора | При включении shuffle — копия пула + Knuth shuffle, идти по ней; при исчерпании новый раунд |
| **B2** | **Repeat-one: слышен хвост следующего трека** (~200–800 мс) | `_handleIndexEvent` ловит автопереход и делает `seek(0, index: back)` уже после старта следующего | Нативный `setLoopMode(LoopMode.one)`; ручной путь — фолбэк |
| **B5** | ✅ v131: оптимистичный индекс пишется только под `if (req == _playReqSeq)` и после проверки границ очереди | `playAt()` | — |

**✅ Пакет v122 закрыл B1, B2, B4 (переведены в раздел 1).**

### 🟡 Средние

| ID | Симптом | Причина / где | Как фиксить |
|---|---|---|---|
| **B8** | ✅ v125: дубли drag-логики перемотки устранены — cinematic/cover-flow NP + cover-flow home переведены на единый `SeekSlider` (−270 строк дублей) | `cinematic_player_body.dart:1171`, `cover_flow_now_playing_screen.dart:230`, `cover_flow_home_screen.dart:313` | — |
| **B9** | ✅ v131: MediaSession получает bounded-окно, а не всю очередь; `skipToQueueItem` маппится через `providerOffset` | `audio_handler.dart` | — |
| **B10** | ✅ v123: поиск с debounce 200 мс (`Timer` + cancel в `dispose`/clear) | `library_tabs.dart` | — |
| **B11** | `NumpadSheet`: проверить UX ввода (0/ведущие нули, закрытие при успехе) | `lib/widgets/numpad_sheet.dart` | Ручной прогон ⏳ |

### 🟢 Низкие

| ID | Симптом | Где |
|---|---|---|
| **B17** | Диагностический каркас в прод-коде: 4 kill-switch + `DebugLog.rebuild` в 18 `build()` | `debug_log.dart` + экраны |
| **B19** | ✅ v125: `didUpdateWidget` — пере-подписка на positionTick при смене `player` | `lib/widgets/seek_slider.dart:77-86` |
| **B21** | `settings_screen.dart` — 1936 строк в одном файле (то же, что F13 для провайдера) | `lib/features/settings/settings_screen.dart` |
| **B22** | История/избранное читаются единым `String` из prefs; при росте истории вынести тяжёлый стейт в отдельный файл | `player_provider.dart` |
| **B23** | Автопереход внутри окна идёт мимо `next()`; ложный skip для треков <25 c из `_onTrackComplete` | ✅ v123 (`next(userInitiated: false)`) |
| **P-10** | `context.watch` осталось 31: почти все — по одному в диалогах/шитах (транзиентные, ок), 4 в `cinematic_player_body`, экраны уже на `select` |  |
| **P-6** | Ленивые списки: 6 `ListView.builder`; единственный неленивый `ListView(` — маленький список плейлистов в bottom-sheet | ✅ |

## 3. Производительность

| ID | Что | Статус |
|---|---|---|
| **P-1** | `loadTracks` в изоляте (`compute`) — MediaStore-запрос + маппинг не на UI-потоке | ✅ сделано |
| **P-2** | Персист позиции — только 3 скаляра каждые 5 с (не весь список id) | ✅ сделано |
| **P-3** | Список id очереди пишется только при реальной смене состава | ✅ сделано |
| **P-4** | `_tracksById` вместо `indexWhere` в циклах по истории | ✅ сделано |
| **P-5** | LRU-кэш обложек + пул из 8 одновременных запросов | ✅ сделано |
| **P-6** | Ленивые списки (`ListView.builder`) — проверено на «Истории»; **проверить остальные табы** | ⏳ |
| **P-7** | Троттл `playbackState` (шторка) до 1 Гц | ✅ сделано |
| **P-8** | `setQueue` на все MediaItem (B9) | ✅ v131 (bounded window) |
| **P-9** | Поиск без debounce (B10) | ✅ v123 |
| **P-10** | `context.watch<PlayerProvider>()` в экранах: большая часть переведена на `select` (мини-плееры, queue_sheet); **проверить остальные** | ⏳ |

---

## 4. Функциональные пробелы (что можно добавить)

| ID | Фича | Зачем | Оценка |
|---|---|---|---|
| **F1** | Экспорт плейлистов/очередей в M3U (импорт уже есть) | симметрия, перенос между устройствами | ✅ v124 |
| **F2** | Crossfade / gapless | «дорогое» звучание, без паузы между треками | 1–2 дня (нужен пакет/ветка) |
| **F3** | Громкость в плеере + автобаланс (ReplayGain) | разная громкость треков — частая жалоба | ✅ v131 (регулятор + автобаланс без двойного gain) |
| **F4** | Sleep Timer: fade-out + «до конца трека» / «через N треков» | сейчас резкая пауза | ✅ v131 (fade + до конца трека + N треков) |
| **F5** | Статистика с графиками (часы пика, дни недели, жанры) | данные уже есть в агрегатах | 1 день |
| **F6** | EQ/X-Boost: пере-применение при потере аудио-сессии/смене гарнитуры (E1/E2) | пресет молча слетает на Flat | ✅ v122 |
| **F7** | Очередь: drag&drop + «сохранить как плейлист» + rename снимков | UX | ✅ v130 (drag&drop + плейлист; rename снимков — осталось) |
| **F8** | Редактирование тегов/обложек (MediaStore.update) | «взрослый» плеер | 2–3 дня |
| **F9** | Last.fm / ListenBrainz скробблинг | автостатистика + рекомендации | 1 день |
| **F10** | Android Auto (AAOS) | отдельная причина держать приложение | ✅ v131 (browse + playback; нужен device-test) |
| **F11** | Подкасты/аудиокниги (RSS) | новый класс контента | 4–6 дней |
| **F12** | Интерактивный seek на виджете рабочего стола | виджет уже есть | 1 день |
| **F13** | Refactor `PlayerProvider` (~3200 строк) на контроллеры | главный антидот к регрессиям | 2–3 дня |

**Пакет v120 (сделано):** B3 (удаление из очереди без пересборки окна), B6 (await + ошибка в свайпе), B7 (ползунок без отскока), B12 (мёртвый код свайпа убран).

---

## 5. Визуал

| ID | Что | Зачем |
|---|---|---|
| **V1** | Единый токен-слой (`ThemeExtension<NeonWaveColors>`) — сейчас ~100+ захардкоженных `Color(0x..)` по виджетам (`0xFFA855F7` ×15, `0xFF06B6D4` ×9 и т.д.) | одно место правки, консистентность «список ↔ сцена» |
| **V2** | Полная light-тема во всех 5 стилях (сейчас в основном simple) | |
| **V3** | Crossfade обложек на now-playing (`AnimatedSwitcher` + blur/scale) | |
| **V4** | Аудио-реактивные акценты в неоне (пульс свечения от `AudioVisualizer.energy`) | |
| **V5** | 3D-parallax обложки в Cover Flow | |
| **V6** | Cinematic letterbox-переходы | |
| **V7** | Ночной режим now-playing (затемнение) | |
| **V8** | Прогресс-бар со стилевым свечением в каждом стиле | |

---

## 6. Проверено — ОК (не перепроверять)

| Что | Вывод |
|---|---|
| `PlayerProvider.dispose()` | подписки `_subs` отменяются, `positionTick`/`_audioPlayer` диспозятся ✅ |
| `jsonDecode` (12 мест) | все вызовы внутри `try/catch`; HTTP-ответы проверяют `statusCode` ✅ |
| `firstWhere` (5 мест) | везде есть `orElse` ✅ |
| `palette_controller` (`_custom!`) | защищено `_custom ??= active` ✅ |
| `ArtworkCache` | LRU 200 записей + пул 8 запросов + дедуп pending ✅ |
| `WidgetService._syncTicker` | таймер корректно отменяется при паузе ✅ |
| Инвалидация кэшей при сортировке | `sortOrder` → `_invalidateFolderCache()` чистит album/artist/search/visible кэши ДО ре-сорта ✅ |
| `_queueSnapshots` | cap 20 ✅ |
| **D4** (старый аудит) | Ручная смена жанра: `setManualGenre`/`clearManualGenre` → `_invalidateCategoryCache()` → чистит `_primaryGenreCache` (стр. 1329) ✅ **не баг** |
| Тяжёлые вкладки (DNA/Категории) | используют `context.select((p) => p.dataEpoch)` — пересчёт только при смене данных ✅ |
| `setQueue`/`sortOrder`/`_maybeResume` | инварианты и инвалидации проверены ✅ |
| Манифест APK vs репо | паритет подтверждён `aapt2` (разрешения + `AudioService foregroundServiceType=mediaPlayback`) ✅ |
| `flutter analyze` / `flutter test` | чисто / 33 из 33 ✅ (v130) |

---

## 7. Рекомендуемый порядок работ

1. **Пакет «очередь/плеер» (0.5–1 день):** B3 (удаление без пересборки) → B5 (индекс) → B6 (await) → B7 (ползунок) → B12 (мёртвый код).
2. **Пакет «аудио» (1 день):** B2 (нативный repeat-one) → B1 (настоящий shuffle) → B4 (stop визуализатора) → F6 (пере-применение EQ).
3. **Пакет «перф» (1 день):** B9 (окно в `setQueue`) → B10 (debounce поиска) → P-6 (ленивые списки) → P-10 (`select`).
4. **Пакет «фичи» (2–3 дня):** F4 (sleep fade) → F3 (громкость/ReplayGain) → F1 (экспорт M3U) → F5 (графики).
5. **Стратегия:** V1 (токены) → F7 (drag&drop очереди) → F13 (рефактор провайдера) → F8/F9.

---

*Обновлять: при каждом фиксе менять `⬜` → `✅` и переносить строку в раздел 1.*

# Liberated Beats — Flutter Frontend

The cross platform Flutter client for **LibreBeats**, a dark-first music player with its own sound-bar design language, streaming from one or more self hosted [Supabase](../backend-self-hosted/) backends.

> Status: search, streaming playback (background included), media notifications and beatmix browsing all work against real servers. Likes, downloads and playlists are separate things: a like streams, a download puts the file on the device, and a playlist can be kept offline with one switch. Home shows your listening history, a streak and a daily goal, your most played songs and mixes (counted on device) and a server health digest. See [Feature status](#feature-status).

## Quick start

```bash
cd src/frontend
flutter pub get
flutter run \
  --dart-define=LIBREBEATS_SEED_URLS=https://your-server.example.com \
  --dart-define=LIBREBEATS_SEED_KEYS=sb_publishable_yourkey
```

The app needs Flutter 3.38.4 or newer and Dart 3.12 or newer. `pubspec.yaml` only says `>=3.0.0`, but `pubspec.lock` records `dart >=3.12.0` and `flutter >=3.38.4`. CI uses the Flutter `stable` channel, and release builds pin Flutter `3.44.4`.


The seed defines register your first server(s) on a fresh install. After that, servers are managed in Settings and persist on device. No login ships in the app. A fresh install opens a first-run screen with an "Add your first server" button and a "Set your login" button. For a local build you can bake a dev login into a git-ignored `env.json` (`flutter run --dart-define-from-file=env.json`). See [Configuration](#configuration).

## Architecture

The app is layered: UI → providers (state) → service/repositories → Supabase / just_audio.

```
┌───────────────────────────────────────────────────────────┐
│  Screens & widgets                                        │
│  main_scaffold (IndexedStack tabs) · mini/full player     │
└───────────────┬───────────────────────────┬───────────────┘
                │ watch/read                │
┌───────────────▼───────────┐ ┌─────────────▼──────────────┐
│  BackgroundAudioProvider  │ │  LibreProvider (catalog)   │
│  playback state for UI    │ │  search + beatmix loading  │
└───────────────┬───────────┘ └─────────────┬──────────────┘
                │                           │
┌───────────────▼───────────┐ ┌─────────────▼──────────────┐
│  AudioPlaybackService     │ │  BeatRepository            │
│  BaseAudioHandler         │ │  BeatMixRepository         │
│  (audio_service +         │ │  (extend BaseRepository)   │
│   just_audio)             │ └─────────────┬──────────────┘
└───────────────┬───────────┘               │
                │ streams audio from        │ PostgREST (`librebeats`
                │ `streamingurl`            │ schema) + `menu` Edge Function
                └───────────►  Supabase server(s)  ◄──┘
```

Repositories reach the servers through `ServerRegistry`, so everything above it works against one or many backends without caring. All of it is wired up in [`main.dart`](lib/main.dart) with a single `MultiProvider`.

### Startup (`lib/main.dart`)

Turns off runtime font downloads, calls `runApp` with a lightweight startup screen, then migrates preferences and loads the theme and persisted server list in the background. Audio service setup and local provider hydration also happen after the first frame; server sign-ins continue without blocking the app shell. Debug builds log elapsed startup times for the first frame and each bootstrap stage. After preference migration, the saved track restores paused from a compact resume snapshot, without waiting for audio service setup. Its full queue is loaded when playback resumes, the queue sheet opens, or shuffle/repeat is changed before playback.

## File structure

```
lib/
├── main.dart                          # Entry: server seed, audio service, MultiProvider
├── app.dart                           # MaterialApp + Material 3 dark theme
├── config/
│   ├── app_version.dart               # Release version/build label from dart-defines
│   └── helpers.dart                   # PrintLog and JSON mapping helpers
├── theme/
│   ├── app_theme.dart                 # dark and light ColorSchemes + component themes
│   └── lb_tokens.dart                 # ThemeExtension with brand tokens and radius scale
├── models/
│   ├── beat_models.dart               # Beat, BeatMix, SearchResult, SearchOutcome, gradient palette, sample data
│   ├── beat_visibility.dart           # hides disliked songs from lists read from the stores
│   ├── listening_summary.dart        # streak, daily totals and goal math
│   └── store_models.dart              # PlayStateRecord (saved playback state)
├── providers/
│   ├── app_startup_provider.dart       # first-frame startup gate
│   ├── background_audio_provider.dart # playback state facade for the UI
│   ├── catalog_provider.dart          # LibreProvider, the merged beatmix catalog + cache
│   ├── liked_provider.dart            # likes, downloads, library playlists, hidden songs, plays-from-disk lookup
│   ├── listening_summary_provider.dart # streak, today's listening and the daily goal for the home header
│   ├── open_beatmix_provider.dart     # the playlist open over the tabs (null when none is)
│   ├── play_stats_provider.dart       # most played songs/mixes for the home screen
│   └── theme_provider.dart            # ThemeController: dark / light / system, persisted
├── services/
│   ├── audio_playback_service.dart    # BaseAudioHandler over just_audio
│   ├── beat_download_service.dart     # background_downloader behind a small interface
│   ├── play_threshold_counter.dart    # when a listen-through counts as a play
│   └── queue_removal.dart             # pure queue-index updates when a song is hidden
├── data/
│   ├── server_registry.dart           # multi-server registry: connections, health checks, persistence
│   ├── catalog_cache_store.dart       # disk store for per-server results + fetch timers
│   ├── history_store.dart             # recently played beats (shared_preferences)
│   ├── listening_history_store.dart   # every counted play with its time, length and source (sembast)
│   ├── play_state_store.dart          # compact resume snapshot + lazily loaded queue (shared_preferences)
│   ├── liked_store.dart               # sembast db for liked songs, library playlists and hidden songs
│   ├── play_stats_store.dart          # sembast db for all-time play counts
│   ├── offline_media_store.dart       # the offline folder: paths, sizes, orphan sweep
│   ├── base_repository.dart           # repository base, access to the registry
│   ├── beat_repository.dart           # live beat title search
│   └── beatmix_repository.dart        # menu edge function fetch + live mix title search
├── screens/
│   ├── main_scaffold.dart             # Bottom nav + IndexedStack host + MiniPlayer, playlist overlay, system back
│   ├── home_screen.dart               # Greeting, streak and goal, history, on repeat, heavy rotation, server health
│   ├── search_screen.dart             # Sticky search header, sectioned results, browse grid
│   ├── library_screen.dart            # Shuffle all, Liked Songs entry + the liked playlists
│   ├── liked_screen.dart              # Liked hero + the real liked list, plays from disk
│   ├── disliked_screen.dart           # Hidden songs with per-song and Restore all, shown inside Settings
│   ├── first_run_screen.dart          # shown until the first server is added
│   └── settings_screen.dart           # Appearance, servers, listening (daily goal), songs, storage and about
└── widgets/
    ├── mini_player.dart               # Docked compact player above the nav bar
    ├── full_player.dart               # Full-screen "now playing" sheet
    ├── queue_sheet.dart               # Queue view, in playback order
    ├── sleep_timer_sheet.dart         # Sleep timer options
    ├── daily_goal_sheet.dart          # Daily goal choices (Off, 15, 30, 60 minutes)
    ├── beat_tile.dart                 # Reusable beat list row (heart toggle, download status glyph, actions sheet)
    ├── home_beat_card.dart            # Card for the History row on Home
    ├── beatmix_view.dart              # Full-screen mix view: cover, offline switch, counts, actions, tracks
    ├── browse_mix_card.dart           # Cover card for the browse grid
    ├── lb_brand.dart                  # Brand widgets: BrandRule, SectionHeader, LbEmblem, PlayingBarsIndicator, GradientPillButton
    ├── add_server_scan.dart           # QR scanner for adding servers (+ manual fallback dialog)
    ├── servers_section.dart           # Expandable server management card in settings
    ├── search_result_tile.dart        # SearchTile rows for song/playlist results + matchSpans
    └── widget_builder.dart            # image helper, the mix dialog, shared like/format helpers
```

## Domain models (`lib/models/beat_models.dart`)

- `Beat`: id, sourceId, title, artist, thumbnailUrl, duration, a gradient fallback color and an optional `audioUrl` (the streaming url, null in sample data which makes those unplayable, `playBeat` skips them)
- `BeatMix`: a playlist/mix with its beats embedded, plus thumbnailUrl and trackCount
- `SearchResult`: holds either a beat or a beatmix, cached beats also remember which playlists they sit in
- `SearchOutcome`: a result list plus where it came from, cache or live servers, and how old the cache is

Ids are only unique per server, so both `Beat` and `BeatMix` carry a `sourceId` (the server url) and expose `key` (`"sourceId:id"`). Active-track highlighting, play/pause toggling and the audio queue tags all use `key`.

The file also keeps the eight gradient palette and the `sampleTracks` / `samplePlaylists` data. Nothing in `lib/` reads them; only tests do.

## Playback

### `AudioPlaybackService` (`lib/services/audio_playback_service.dart`)

A real `BaseAudioHandler` (with `SeekHandler`) around a `just_audio` `AudioPlayer`:

- `setBeatSource(beat)` plays a single beat, `setBeatMix(mix, initialBeat)` builds the whole queue and starts at the tapped one. Both wait for the source to load and return false when a server is down or a url is dead, so the UI never says "playing" over nothing. Beats without a stream url (sample data) get skipped.
- the queue itself is just_audio's job: tracks advance on their own, repeat one/all loop natively, and when the whole queue runs out playback rewinds and pauses
- the playing flag follows the player's `playingStream`. Pauses from the notification, a headset or losing audio focus all land there too, so the UI stays in sync. The system sends explicit play/pause commands, so those handlers don't toggle.
- an `audio_session` music session pauses when headphones unplug or a call comes in (resumes after the call), and ducks volume when the OS asks
- every track that starts playing lands in `recentBeats`: newest first, capped at 15 (`_maxRecents`), replaying something moves it back to the top. Saved through `HistoryStore` so it survives a restart. Home shows the whole stored list.
- a **play is counted** once a track has been listened to for 30 seconds or half its length, whichever comes first (`PlayThresholdCounter` accumulates position deltas, so paused time and seeks don't count and a listen-through counts exactly once; repeat-one loops count per loop). Counted plays go out through `setPlayCountedCallback` to `PlayStatsProvider`. It appends the play to `ListeningHistoryStore` (see [Listening history](#listening-history)) and updates `PlayStatsStore` (sembast, one record per song and per mix), which feeds the home screen's On repeat and Heavy rotation sections. A failed history write is logged and dropped, the play count and playback carry on.
- the queue it plays from (mix, Liked Songs, shuffle all or a single track), its complete order, shuffle and repeat are saved through `PlayStateStore` (shared_preferences). The compact resume snapshot and position record carry the queue revision, and preference writes are serialized so a restart cannot combine a current track with a stale queue. Track changes and position checkpoints never replace the full queue with the temporarily playable subset. Position is saved on play/pause, seek, app backgrounding and about every 5 seconds while playing.
- at startup the saved track is shown from the compact resume snapshot, paused. The full queue is loaded when playback resumes, the queue sheet opens, or shuffle/repeat is changed before playback; audio sources are loaded only when playback resumes. A restored shuffled queue rotates the saved shuffle walk to the current track without randomizing it again. Downloaded tracks play without a server. A streamed track waits for the servers to connect, and a track that can not play is skipped for the next one while the canonical queue remains intact. Older queue records are read once to create the compact resume snapshot. The old single-key record (`librebeats_play_state_v2`) is migrated and removed.
- playback gain stays at the player's default; users adjust loudness with the device's system volume controls. The app does not restore an independent volume setting.
- progress comes from the player's `positionStream`, `playbackEventStream` is piped into `playbackState` for the notification controls, and `AudioService.init` runs after the first frame. Playback source loading waits for audio service initialization.

### `BackgroundAudioProvider` (`lib/providers/background_audio_provider.dart`)

A thin `ChangeNotifier` facade the widgets watch. Exposes `currentBeat`, `isPlaying`, `progress`, `elapsed`, `shuffle`, `repeatMode` and `recentBeats`, and registers itself with the service so position ticks and history changes reach the UI. `playBeat(beat)` plays solo, `playBeatMix(mix, beat)` starts queue playback, both toggle play/pause when the tapped beat is already the current one instead of restarting it. Device volume controls set loudness.

## Catalog & data access

### Multi-server sources (`lib/data/server_registry.dart`)

`ServerRegistry` (a `ChangeNotifier`) owns the list of Supabase sources. Each `ServerConnection` tracks its url, publishable key, signed-in client, health (connecting / healthy / failed) and an optional login override. Servers added via Settings are validated by an actual sign-in and persisted with `shared_preferences`. On startup the persisted list is reloaded and reconnected, the dart-define seed covers fresh installs.

Opening the home tab (and returning to the app on it) re-verifies the whole fleet with `checkHealth`: one tiny authenticated select per healthy server, while failed servers (and ones that never signed in) get a fresh sign-in attempt — which also repairs a session the server has revoked. Checks are throttled to once a minute and each server's check is capped by a timeout so one hung request can't wedge the whole thing. Healthy servers that stopped answering get flagged, recovered ones rejoin, and `lastCheckedAt` feeds the "Last checked" line on the home screen's health digest.

Sign-in uses the default login (set under Settings → Servers → Default login, persisted on device) unless a server has its own override, set from the server detail sheet or delivered by a QR code that includes logins. No account ships in the app itself.

### Repositories (`lib/data/`)

- `BaseRepository`: thin base that gives repositories the registry and an `isConnected` flag
- `BeatRepository.findByTitle`: title search over `librebeats.beat` on every healthy server, runs when the cache has no match
- `BeatMixRepository`: fetches all mixes (beats embedded) from one server via its `menu` edge function with a 10s timeout, plus the same live title search for the beatmix table

### `LibreProvider` (`lib/providers/catalog_provider.dart`)

Owns the merged catalog. Every server has its own 20 minute timer, and `ensureCatalog()` (runs when the search tab opens) only refetches the ones whose timer ran out:

- cold start with nothing cached: fetch every healthy server in parallel and drip the shuffled results into the grid one tile at a time (200ms apart)
- still fresh: serve the cache instantly, no loading state
- expired: keep showing the current grid, refetch just those servers in the background (failed ones get a reconnect attempt first) and swap the merged list in silently. A server that fails keeps its stale entry.

The cache has two modes, switched from the search screen header (choice persisted). Disk, the default, stores each server's results + fetch time through `CatalogCacheStore` so a restart reads them back and the timers keep counting across runs. In-memory keeps everything per run and wipes the disk copy when selected.

While the search tab is on screen and the app is foregrounded, a watcher checks every 30s and refreshes expired servers on its own, with a dismissible "Playlists were updated" banner. Everywhere else refreshing stays lazy and happens on the next visit.

`findAllByTitle(query)` searches the cached catalog first (mix titles and the beats inside them) and only queries the servers live when the cache finds nothing. Results come back as a `SearchOutcome`: cached beats remember which playlists they came from (tapping one queues that playlist), and the screen shows where results came from and how fresh the cache is.

## Liked beats & offline

Likes, downloads and library playlists are three separate things. The records live in a small [sembast](https://pub.dev/packages/sembast) database ([`liked_store.dart`](lib/data/liked_store.dart), file `librebeats_liked.db` in app support). Files go to `<app support>/offline/tracks` and `offline/art`.

- **Like.** The heart on a row, in the full player or in the actions sheet adds the song to Liked Songs and it streams. Nothing downloads. Unliking removes the record and any file nothing else needs.
- **Download.** Download in a song's ⋮ sheet (or its long press sheet) saves the file and also likes the song, so it shows up in Liked Songs. A failed download keeps the like with a failed state, and startup or pull to refresh retries it. Playback switches to the file on disk once it is there. The song keeps playing after its server is removed.
- **Playlist in the library.** The heart next to Shuffle in a playlist's view only adds a reference to the library. Nothing downloads. The playlist shows in the Library, with its songs' metadata stored so it still lists when the server is gone.
- **Available offline.** The switch in a playlist's view downloads the playlist's cover and every song that is not hidden. A playlist that is not in the library yet is added first. Turning the switch off deletes the files nothing else needs. The Library shows the state as Offline, or Offline with a count while downloads are missing.

Records keep a metadata snapshot plus relative file paths (relative because absolute paths go stale on iOS). Files are shared by identity: a song liked on its own and also inside an offline playlist exists once on disk, and it is only deleted when nothing points at it any more. Long pressing a playlist in the Library removes it behind a confirm. Songs you liked on their own stay.

Offline is Android-only for now, because the servers ship Opus and iOS can not decode it. Everywhere else (iOS, desktop, web) the "Available offline" switch is shown disabled with the reason in a tooltip, the download entries are left out of the sheets, and Settings explains why. Likes and playlists still work there, they just stream. The one check in code is `offlineSupported` in `lib/config/helpers.dart`, which is `defaultTargetPlatform == TargetPlatform.android && !kIsWeb`.

On startup [`LikedProvider`](lib/providers/liked_provider.dart) reloads everything, sweeps files nothing points at anymore, and retries downloads that failed or never finished. The offline folder stays out of backups: Android has `allowBackup=false` anyway, iOS gets the do-not-back-up attribute through a small `librebeats/backup` channel in the Runner.

### Hidden songs

A song can be hidden with Hide song in its actions sheet. Hiding is client side only, nothing is sent to a server. A hidden song is removed from every list in the app: Liked Songs, the Library count, playlists and their counts, the queue view, search results and Home. Hiding also unlikes the song and removes its files unless something else still needs them. An undo is offered right after.

Hidden songs are kept in `librebeats_liked.db`. Settings > Songs > Disliked songs lists them, newest first, each with a Restore button, and a Restore all button at the top behind a confirm. Restoring a song that an offline playlist holds downloads it again. Liking a hidden song un-hides it.

The stored history, play counts and catalog still contain hidden songs. The filter is applied when a list is shown, so restoring a song brings it back everywhere without any data being lost.

### Shuffle all playlists

The Shuffle all playlists button in the Library starts one shuffled queue over every track in every playlist in the library, offline and streaming alike. A song that is in several playlists plays once per queue. Hidden songs are left out, and so are Liked Songs (they are not part of any playlist). The button is disabled, with a tooltip, when the library has no playable track.

### Listening history

Every counted play (see [Playback](#playback)) is appended to `librebeats_history.db` in the app support folder ([`listening_history_store.dart`](lib/data/listening_history_store.dart), sembast). Each record has the time, the song's details, the seconds counted and the playlist it was played from, if any. The seconds are the threshold that counted the play (30 seconds, or half of a shorter track), not the exact position. Nothing in this database is sent to a server.

From it [`ListeningSummaryProvider`](lib/providers/listening_summary_provider.dart) works out:

- **Streak.** The number of days in a row, ending today, with at least 5 minutes listened. If today is not there yet, the streak counts from yesterday, so it is not broken before the day is over.
- **Daily goal.** Today's listened time against a goal, shown as a ring with "x / y min" on Home. The goal is set in Settings > Listening > Daily goal: Off, 15, 30 or 60 minutes. The default is 30. It is saved in shared_preferences. At Off, the ring is hidden.

The summary is read once on startup and again after every counted play.

## Screens

| Screen | Data source | Notes |
|---|---|---|
| **Home** | `recentBeats` + `PlayStatsProvider` + `ServerRegistry` | Greeting with the brand rule, then the streak badge and the daily goal ring (see [Listening history](#listening-history)), then a History row that scrolls sideways: the played beats, newest first (up to 15 are kept, all of them are shown), persisted on device. Hidden songs are left out of History and On repeat. **On repeat** ranks your top 10 most played songs (real on-device counts, a play is 30s or half the track) as tappable rows, **Heavy rotation** your most played mixes with "plays · songs played" counts and tap-through to the catalog mix — both show a "Listen to songs/playlists to see this update" hint until something counted. **From your servers** shows the health digest (fleet status + last checked, refreshed on visiting the tab and on pull to refresh). It is hidden when no servers are saved. |
| **Search** | All servers via `LibreProvider` | Sticky pinned header. Search runs as you type, 250 ms after the last key, and at once on submit. The search only runs again when the query or the playlist list changes, so an unchanged catalog does not bring the spinner back. Results come sectioned (songs, playlists) as uniform rows with the match tinted green, liked/downloaded glyphs, and a freshness line at the bottom. Songs from a cached playlist play inside it, skip walks the list. Clearing the field restores the browse grid: sharp square covers with the title below, a heart badge on mixes already in the library, still shuffled per refresh with the drip-in. Tapping a beatmix opens the full-screen mix view: cover, counts, shuffle/heart/play row (synced with the player, download progress when liked) and the track list with the playing beat highlighted. |
| **Library** | `LikedProvider` | The Liked Songs entry (real count, jumps to the Liked tab) and the playlists in the library: cover from disk, Offline or "Offline · x of y" status. Tap opens the playlist view, long press removes behind a confirm. A "Shuffle all playlists" button starts one shuffled queue over every playlist in the library, offline and streaming (see [Shuffle all playlists](#shuffle-all-playlists)). |
| **Liked** | `LikedProvider` | The real liked list, newest first, without hidden songs. The header counts songs and total playtime. Play and Shuffle queue the whole list, rows carry the unlike heart (undo in a snackbar) and the on-disk glyph. |
| **Settings** | `ServerRegistry` + `LikedProvider` + `ThemeController` | Appearance (Dark / Light / System, dark default, persisted), servers, listening (Daily goal), songs (Disliked songs, the list of hidden songs with restore), storage, about. The Servers card is expandable: collapsed a problem-first summary ("1 unreachable · 11 connected"), expanded the fleet grouped by status with the error and its age on unreachable rows, Add/Share pills, an amber Retry all and the default login, filter field past 8 servers. The detail sheet has retry, copyable url/key, a login override and remove-behind-confirm. Storage shows what the downloads take on disk with a usage bar. Clear downloads states its numbers before deleting, and it removes only the downloaded files. Liked songs and library playlists stay (they stream again), and hidden songs stay hidden. About displays and copies the workflow's release version; prereleases include the GitHub run number. |

The `MiniPlayer` docks above the nav bar once something plays and opens the `FullPlayer` sheet: artwork with a paused-scale animation, seek slider (seeks on release), shuffle/repeat, skip previous/next against the current queue, a **sleep timer** (15/30/45 min, 1 h, or end of track — playback pauses when it runs out, the label counts down while armed; session-only), and a **queue view**: a tall sheet with the whole queue in the order it will actually play (the shuffled walk when shuffle is on), scrolled to the current song. Loudness follows the device's system volume controls. Tapping a row jumps the player there without rebuilding or reshuffling anything, the current row toggles play/pause. The heart likes the current song (no download), and the More button opens the same actions sheet as a song row: Download or Retry download, Like or Unlike, Hide song.

### Song actions

A song row (in search, On repeat, Liked and a playlist view) has a heart, which likes or unlikes it in one tap, and a ⋮ button. A long press on the row opens the same actions sheet as ⋮. History cards on Home have the ⋮ button and the long press, without the heart. The sheet has:

- Download, or Retry download after a failure. Left out when the song is already on disk, downloading, or on a platform without downloads.
- Like or Unlike.
- Hide song (see [Hidden songs](#hidden-songs)).

Unlike and Hide song both show a snackbar with an Undo action. The rows in Liked Songs offer Unlike and Hide song in the sheet. They do not offer Download, because the list is already the liked songs and downloads are reached from the other lists.

## Dependencies

| Package | Used for |
|---|---|
| `provider` | State management (`MultiProvider`, `context.watch/read`) |
| `supabase_flutter` | Auth, PostgREST queries, Edge Function calls |
| `just_audio` | Audio engine (sources, queues, shuffle/loop, position stream) |
| `audio_service` | Background playback + media notification (`BaseAudioHandler`) |
| `audio_session` | Audio focus: pause on unplugged headphones and calls, ducking |
| `cached_network_image` | Thumbnail/artwork loading with caching |
| `mobile_scanner` | QR scanning in the Add server flow |
| `qr_flutter` | Rendering the Share-servers QR code |
| `google_fonts` | Plus Jakarta Sans across the whole theme (bundled in `assets/google_fonts/`, runtime fetching disabled) |
| `shared_preferences` | Persistence: server list and logins, default login, catalog cache, recent history, playback state, daily goal, theme |
| `sembast` | The liked/hidden-songs, play-count and listening-history databases (pure Dart, tests run it in memory) |
| `background_downloader` | Downloads liked beats, keeps going when the app gets backgrounded |
| `path_provider` | The offline media folder and the sembast database files in app support |
| `shared_preferences_platform_interface` | Test support: the in-memory `SharedPreferencesAsync` used by the tests. Listed under `dependencies` |
| `flutter_lints` (dev) | Lint rules, included by `analysis_options.yaml` |
| `flutter_launcher_icons` (dev) | Generates the launcher icons, see [App icon](#app-icon) |

## Configuration

Servers are managed at runtime from **Settings → Servers** and persisted with `shared_preferences`. Adding servers scans a QR code whose payload is JSON — a single server or a list:

```json
{"url": "https://your-server.example.com", "key": "sb_publishable_…"}
```

```json
[{"url": "https://a.example.com", "key": "…"}, {"url": "https://b.example.com", "key": "…"}]
```

Entries can optionally carry `"email"` and `"password"` for servers that use their own account. The Share action in settings renders your current server list in that same format, with an "Include logins" toggle so another device picks up the whole fleet, credentials included, with one scan (the passwords are in the QR in plain text, hence the toggle). Manual url/key entry is available as a fallback on the scanner screen.

On a fresh install, [`main.dart`](lib/main.dart) seeds servers from the `LIBREBEATS_SEED_URLS` and `LIBREBEATS_SEED_KEYS` dart-defines. Both are comma-separated lists, paired by position. The seed is used only when no server list has been saved yet.

Sign-in credentials: **no login ships in the app.** On first run, the first-run screen shows a "Set your login" button and the line "No login set yet, servers need one to sign in". The Default login row under Settings → Servers shows "Not set, servers need this to sign in" until you save one. Logins can also arrive via a QR scan. Each server can have its own login in its detail sheet (Login button). Saved logins are stored in plain text in `shared_preferences` on the device.

For local development you can bake values into your own builds with a git-ignored `env.json` (copy [`env.json.example`](env.json.example) as a starting point). The file is read with `--dart-define-from-file`:

```json
{
  "LIBREBEATS_DEV_EMAIL": "you@example.com",
  "LIBREBEATS_DEV_PASSWORD": "yourpassword",
  "LIBREBEATS_SEED_URLS": "https://your-server.example.com",
  "LIBREBEATS_SEED_KEYS": "sb_publishable_yourkey"
}
```

```bash
flutter run --dart-define-from-file=env.json
```

- `LIBREBEATS_DEV_EMAIL` and `LIBREBEATS_DEV_PASSWORD` are read in `lib/data/server_registry.dart` with `String.fromEnvironment`. They are the default login until you save one on the device. A saved default login replaces them.
- `LIBREBEATS_SEED_URLS` and `LIBREBEATS_SEED_KEYS` are read in `lib/main.dart` and used as the seed servers.
- Against the self-hosted backend, `LIBREBEATS_SEED_URLS` is the stack's `SUPABASE_PUBLIC_URL` (your reverse-proxied domain) and `LIBREBEATS_SEED_KEYS` is its `SUPABASE_PUBLISHABLE_KEY` (`sh run.sh secrets` in [`src/backend-self-hosted`](../backend-self-hosted/)).

The About row reads its label from [`lib/config/app_version.dart`](lib/config/app_version.dart). Local builds default to `0.1.0` (the current `pubspec.yaml` version). The release workflow supplies `LIBREBEATS_VERSION`, `LIBREBEATS_BUILD_NUMBER` and `LIBREBEATS_IS_PRERELEASE` to both Android and web builds. Main-branch production builds show the semantic version only; other branches are prereleases and show the version plus the GitHub run number. To preview that prerelease label locally, add defines to the run command:

```bash
flutter run --dart-define-from-file=env.json \
  --dart-define=LIBREBEATS_VERSION=1.2.3-alpha-release \
  --dart-define=LIBREBEATS_BUILD_NUMBER=456 \
  --dart-define=LIBREBEATS_IS_PRERELEASE=true
```

> Keep `env.json` out of git (it is in `.gitignore`). Values baked in this way do end up in that build's binary, so treat dev builds accordingly. Point the seed values at your own self-hosted stack from [`src/backend-self-hosted`](../backend-self-hosted/).

## Platforms and native setup

Platform folders: `android`, `ios`, `macos`, `linux`, `windows`, `web`.

- **Android:** `applicationId` and `namespace` are `com.librebeats.audio` (`android/app/build.gradle.kts`). Java and Kotlin target JVM 17. The release workflow builds with JDK 21. The manifest asks for `INTERNET`, `WAKE_LOCK`, `FOREGROUND_SERVICE` and `FOREGROUND_SERVICE_MEDIA_PLAYBACK`. The audio service runs with `foregroundServiceType="mediaPlayback"`. `allowBackup` is `false`.
- **iOS:** bundle identifier `com.librebeats.audio`, deployment target 13.0. `Info.plist` sets `UIBackgroundModes` to `audio` and has an `NSCameraUsageDescription` for QR scanning. `Info.plist` allows portrait only, matching the portrait lock in `main.dart`. CI does not build iOS. The release workflow says so, because an iOS build needs an Apple certificate and provisioning profile.
- **Linux:** the binary is named `frontend` and the application id is `com.librebeats.audio` (`linux/CMakeLists.txt`).

## App icon

All launcher icons come from one 1024px image, `assets/images/librebeats-icon-1024.png`. They are generated with [flutter_launcher_icons](https://pub.dev/packages/flutter_launcher_icons), the config sits in `pubspec.yaml`. After changing the base image run:

```bash
dart run flutter_launcher_icons
```

That takes care of Android (including adaptive icons), iOS (alpha stripped, the App Store wants that), web (favicon, PWA icons, manifest colors), Windows and macOS. Linux has no icon slot in the project, there the icon is set in the `.desktop` entry when packaging. One thing to keep in mind for adaptive icons: launchers mask them to a circle, so keep the artwork roughly in the center two thirds of the image.

## Feature status

| Area | State |
|---|---|
| Streaming playback (single beat + beatmix queue) | Working |
| Background audio + media notification | Working |
| Skip / shuffle / repeat / seek | Working, queue based; loudness follows system volume |
| Beatmix browse + full-screen track dialog | Working, menu edge function per server |
| Multi-server sources (add/remove in settings, health dots) | Working, persisted, bulk QR add/share, per-server retry |
| Catalog cache (20 min per-server timer, silent refresh) | Working, disk or in-memory, toggle on search |
| Search for beatmixes | Working, filters the cached merged catalog |
| Search for beats | Working, cached catalog first, live server query when that finds nothing |
| Supabase auth | Partial, sign-in only (default login + per-server overrides), no registration |
| Play history (up to 15 kept, all shown on Home) | Working, persisted on device |
| Resume on startup | Working, restores the last track, position, full queue, shuffle walk and repeat mode, paused. Streams come back only when their server is reachable |
| Play counts (On repeat / Heavy rotation on Home) | Working, counted on device (30s or half the track), all-time, persisted |
| Listening history, streak and daily goal | Working, every counted play stored on device, goal Off / 15 / 30 / 60 min (default 30) |
| Server health digest (on Home) | Working, probed on visiting the tab, throttled to once a minute |
| Home screen | Working — greeting, streak and goal ring, history, On repeat + Heavy rotation from real play counts, server health digest |
| Song actions (heart, ⋮ and long press sheet) | Working, Download / Like / Hide song, Undo after unlike and hide |
| Hidden songs | Working, client side only, Settings > Songs > Disliked songs with per-song and Restore all |
| Playlists open over the tabs | Working, the mini player and bottom bar stay visible |
| Theme (dark default, light + system optional) | Working, icon-derived tokens, persisted in Settings → Appearance |
| Sleep timer (full player) | Working, duration or end-of-track, session-only |
| Queue view (full player) | Working, playback order incl. the shuffle walk, tap to jump without reshuffling |
| Liked songs (heart) | Working, persisted, streams. Downloads are separate, from the ⋮ sheet (Android, see quirks) |
| Playlists in the library (heart next to Shuffle) | Working, added without a download, long press removes |
| Available offline (playlist switch) | Working, downloads the playlist's songs that are not hidden (Android, see quirks) |
| Library screen | Real playlists + Liked entry + Shuffle all playlists (offline and streaming) |
| Playlists (user-owned) | Not implemented |

### Known quirks

- Live search only kicks in when the cache has zero matches, so partial cached hits can hide newer server content until the next refresh.
- Offline playback is Android-first: iOS AVPlayer cannot decode the opus files the backend produces (streamed or local), so iOS needs an AAC/M4A rendition server-side or a different player backend before downloads work there.
- Hiding a song removes it from the active queue immediately. If it is the current song, playback advances to the next visible queue item, or pauses on the first remaining item when nothing follows (unless repeat-all is on).
- Clear downloads in Settings > Storage removes only the files. Likes and library playlists are kept (their songs stream again) and offline playlists switch off. Hidden songs are kept.
- The Shuffle all playlists button shows the "Add a playlist to your library first" tooltip when the library has no playable track as well, not only when it is empty.

## Testing

CI runs these steps on every pull request, in this order (`.github/workflows/librebeats_client.yml`):

```bash
cd src/frontend
flutter pub get
dart format --output=none --set-exit-if-changed .
flutter analyze
flutter test --coverage
```

A formatting failure fails the build. `--coverage` writes `coverage/lcov.info`.

Tests run offline, no device or camera needed. Shared fakes are in `test/fakes.dart`. Widget tests must not hit the network or a real server. Fake the repository, not the provider (see [`AGENTS.md`](AGENTS.md)). Server connectivity is faked through the registry's `connector`, and the provider takes small `cacheTtl`/`dripInterval` values in tests.

Covered so far: the models (key identity across servers, playability), ServerRegistry (persistence, add/remove, reconnect logic, the health check: probe vs sign-in, recovery, the throttle), CatalogCacheStore and HistoryStore (round trips, corrupt data), PlayThresholdCounter (the 30s / half-track rule, seeks, pauses, repeat-one) and the service's play counting, PlayStatsStore and PlayStatsProvider (round trips, ranking, distinct songs per mix, restart hydration), LibreProvider (multi-server merge, drip loading, cache ttl, failure recovery, the visible-page watcher, the two-phase search with playlist provenance), LikedStore and LikedProvider (download lifecycle, shared files between songs and mixes, unlike-while-downloading, restart recovery, the orphan sweep, clearAll), match highlighting, the row-heart undo flow, the QR payload parser, the manual add-server dialog, BeatTile, the browse grid, the home screen sections (empty and populated), the library screen, the queue (the ordering function, the service's queue bookkeeping and the sheet itself), the settings servers + storage sections, the sleep timer and the theme controller. Also the listening history store, the streak and goal maths, the listening summary, the hidden-songs filter, the open playlist provider, the main scaffold (the mini player stays docked, back closes an open playlist first), play-state save and restore (stale revisions, full-queue preservation, saved shuffle order and initial resume position), the full player and the Home history cards.

Not covered yet: the scanner screen itself (camera), the audio engine on a device, and end-to-end verification that the release workflow's version defines match the Settings label.

## Design language

The theme is derived entirely from the launcher icon and lives in [`lib/theme/`](lib/theme): `app_theme.dart` holds the dark (default) and light `ColorScheme`s plus every component theme, `lb_tokens.dart` a `ThemeExtension` with the brand tokens (now-playing green, brand gradient, title rule, emblem bars, warning/success, artwork placeholder) and the radius scale (8 artwork / 12 cards / 16 heroes / pill buttons). Dark mode: page `#0E0E0E`, cards `#171717` with a mint hairline outline, text in icon-mint `#EDFFF4`, greens `#1EC85C`/`#24E068`. Light mode mirrors it on mint-tinted whites; the choice (Dark / Light / System, dark default) sits in Settings → Appearance and persists.

The identity is the icon's five sound bars, expressed through the shared widgets in [`lb_brand.dart`](lib/widgets/lb_brand.dart): a gradient `BrandRule` under every screen title, `SectionHeader` (bar glyph + sentence case) for every section, a `PlayingBarsIndicator` equalizer on the playing row's artwork plus a green edge bar (the playing title turns green), the five-bar `LbEmblem` wherever the old design used Spotify's purple, and `GradientPillButton` for primary actions. Screens pull everything from `Theme.of(context)` — no hardcoded hex outside `theme/`. Subtitles app-wide show the owning beatmix (`Beat.mixTitle`, artist fallback). Artwork falls back to a two-color gradient palette when images are unavailable. Navigation is a five-tab `NavigationBar` (Home, Search, Library, Liked, Settings) with a gradient underline on the active tab, over an `IndexedStack`, so each tab keeps its scroll position.

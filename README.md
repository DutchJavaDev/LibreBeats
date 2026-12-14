# LibreBeats

> “Why did Spotify increase their price again …. How does Spotify work …. LibreBeats …” — how this project came to be.

[![LibreBeats Client Test](https://github.com/DutchJavaDev/LibreBeats/actions/workflows/librebeats_client.yml/badge.svg)](https://github.com/DutchJavaDev/LibreBeats/actions/workflows/librebeats_client.yml)

[![LibreBeats Audio Service Test](https://github.com/DutchJavaDev/LibreBeats/actions/workflows/audio_service_selfhosted.yml/badge.svg)](https://github.com/DutchJavaDev/LibreBeats/actions/workflows/audio_service_selfhosted.yml)

[![LibreBeats Migration Service Test](https://github.com/DutchJavaDev/LibreBeats/actions/workflows/migration_service_selfhosted.yml/badge.svg)](https://github.com/DutchJavaDev/LibreBeats/actions/workflows/migration_service_selfhosted.yml)

**LibreBeats** is a self-hosted music streaming platform: a Spotify-style client you run yourself, backed by your own catalog and infrastructure instead of a commercial subscription.

## Overview

The project is split in three:

- [`src/frontend`](src/frontend): cross platform Flutter app (Home, Search, Library, Liked, Settings + mini/full player UI)
- [`src/backend-self-hosted`](src/backend-self-hosted): self-hosted [Supabase](https://supabase.com/docs/guides/self-hosting/docker) plus Go services for SQL migrations and audio ingest
- [`src/backend`](src/backend): [Supabase CLI](https://supabase.com/docs/guides/local-development) project with the same migrations and the `menu` edge function, for pushing to a running Supabase instance. The Go services don't work there, so no ingest

**Current state:** the app streams audio from one or more Supabase backends, with search, beatmix browsing, background playback and QR-based multi-server management. The catalog is cached for 20 minutes per server. Liking a song or beatmix starts an offline download on supported platforms (Android; iOS keeps likes as streaming bookmarks because it cannot decode the server's Opus files). Home shows recent plays, on-device play counts and server health; Library holds liked beatmixes. The self-hosted backend includes a worker that ingests YouTube URLs into Postgres and Supabase Storage. See [`src/frontend/README.md`](src/frontend/README.md) for frontend details.

### Prerequisites

- [Flutter](https://docs.flutter.dev/get-started/install) SDK, Dart `>=3.0.0 <4.0.0`
- [Docker](https://docs.docker.com/get-docker/) with Docker Compose for the Supabase stack
- [Go](https://go.dev/dl/) `1.25.5` for the migration and audio services
- Bash for the `src/backend-self-hosted/docker/*.sh` helper scripts; the bootstrap installer is Linux-only
- [Supabase CLI](https://supabase.com/docs/guides/local-development) for `src/backend` (local stack + deploys)

## Architecture

```mermaid
flowchart TD
    listener(["Listener / self-hoster<br/>streams from their own servers<br/>instead of paying a subscription"])

    subgraph system["LibreBeats"]
        app["Flutter app<br/>src/frontend<br/>Home · Search · Library · Liked · Settings · player<br/>background playback, multi-server catalog (20 min cache),<br/>offline downloads (Android)"]

        subgraph backend["Supabase backend, 1..n of these: the self-hosted stack (src/backend-self-hosted) or any instance deployed from the CLI project (src/backend)"]
            gateway["API gateway<br/>Envoy by default in self-hosted; Kong optional"]
            svcs["Auth · PostgREST · Realtime · Studio<br/>sign-in, REST access to the catalog, admin UI"]
            menu["menu<br/>edge function (Deno), the catalog api:<br/>BeatMix records with their beats embedded"]
            db[("PostgreSQL<br/>Librebeats schema: catalog,<br/>staging, logs, migrations")]
            storage[("Storage<br/>Opus audio + thumbnails,<br/>clients stream from here")]
            pgmq[["PGMQ<br/>audiopipe-input (work) / audiopipe-dlq (failed)<br/>message shape { url: https://… }"]]
            migration["Migration service<br/>Go, self-hosted only,<br/>SQL scripts on startup"]
            audio["Audio ingest worker<br/>Go, self-hosted only:<br/>queue → yt-dlp → Storage → catalog"]
        end
    end

    yt["YouTube<br/>videos and playlists,<br/>ingested by URL"]
    ext["Navidrome / Jellyfin<br/>not started"]

    listener -- "searches, plays, likes,<br/>adds servers via QR scan" --> app
    app -- "login (existing accounts only),<br/>merged catalog, audio from Storage" --> gateway
    gateway --> svcs
    gateway --> menu
    svcs --> db
    svcs --> storage
    menu --> db
    migration -- "records runs in<br/>Librebeats.Migrations" --> db
    audio -- "pgmq.read,<br/>delete on success" --> pgmq
    audio -- "Opus + thumbnails" --> storage
    audio -- "RawBeat → Beat,<br/>BeatMix + junction" --> db
    audio -- "yt-dlp" --> yt
    app -. "planned" .-> ext
```

### Intended flow

1. Ingest: URLs get enqueued on `audiopipe-input`, the Go audio worker downloads them with yt-dlp, uploads to Storage and writes the catalog rows.
2. Catalog: clients fetch `BeatMix` records (with their beats embedded) from every registered server via the `menu` edge function, merged and cached in the app.
3. Play: the app streams from catalog URLs; liked songs and beatmixes can be downloaded for offline playback on Android.
4. Library: liked beatmixes and liked songs. Multiple LibreBeats servers can be added in Settings with a QR scan; Navidrome/Jellyfin support is not started.

## Project structure

```
LibreBeats/
├── README.md
└── src/
    ├── frontend/
    │   ├── README.md                  # Frontend docs: architecture, config, testing
    │   ├── lib/
    │   │   ├── main.dart              # Entry point: server seed, audio service, providers
    │   │   ├── app.dart               # MaterialApp + Material 3 dark theme
    │   │   ├── config/                # serialization and helpers
    │   │   ├── models/                # Beat/BeatMix/SearchResult and persisted-state models
    │   │   ├── providers/             # playback, catalog, liked media, play stats, theme
    │   │   ├── services/              # audio playback, download adapter, play counting
    │   │   ├── data/                  # repositories, server registry, playback/history/liked stores
    │   │   ├── screens/               # first run, main tabs and their screens
    │   │   ├── theme/                 # dark/light themes and brand tokens
    │   │   └── widgets/               # players, queue, beat/mix views, server scanner
    │   └── test/                      # Flutter unit + widget tests
    ├── backend-self-hosted/
    │    ├── README.MD                     # Self-hosted backend overview
    │    └── docker/
    │        ├── setup.sh / run.sh         # Bootstrap and manage a deployment
    │        ├── update.sh / reset.sh      # Upgrade or remove deployment data
    │        ├── docker-compose.yml        # Supabase stack + LibreBeats services
    │        └── service/
    │            ├── migration/            # Go migration runner and numbered SQL scripts
    │            └── audio/                # Go PGMQ consumer and ingest pipeline
    └── backend/
        ├── README.md                  # CLI project docs: local stack, deploys, reverts
        ├── deploy.sh / .ps1           # deploy to the linked project
        ├── deploy-no-login.sh / .ps1  # same, env var driven (CI, servers)
        ├── revert.sh / .ps1           # tear a deployment down (+ no-login variants)
        ├── revert.sql                 # the teardown sql
        └── supabase/
            ├── config.toml            # local stack + what config push sends
            ├── migrations/            # initial, dlq, storage buckets, listener user
            └── functions/menu/        # the catalog api
```

## Frontend (`src/frontend`)

Flutter app with a dark, Spotify-like shell.

| Screen | Purpose |
|--------|---------|
| **Home** | Recent play history (last 10, persisted), On repeat songs, Heavy rotation beatmixes and a server health digest |
| **Search** | Song and beatmix search across registered servers, plus a browse grid of beatmixes |
| **Library** | Liked Songs entry, liked beatmixes, and a shuffle queue over downloaded mix tracks; long press removes a mix |
| **Liked** | Liked songs, newest first, with total playtime; play or shuffle the list. Songs download on Android and remain streamable on iOS |
| **Settings** | Appearance (dark/light/system), server management (including QR add/share and health), offline storage and About |

Screens talk to providers, providers to the playback service and the data layer, only the data layer talks to the servers:

```mermaid
flowchart TD
    screens["screens/<br/>main_scaffold, home (history row),<br/>search (results + browse grid), library, liked, settings"]
    widgets["widgets/<br/>mini + full player, beat tiles, QR server scanner"]
    providers["providers/<br/>BackgroundAudioProvider, LibreProvider (merge + 20 min cache),<br/>LikedProvider, PlayStatsProvider, ThemeController"]
    service["services/<br/>AudioPlaybackService: just_audio + audio_service,<br/>background playback, notifications, interruptions"]
    data["data/<br/>ServerRegistry, repositories,<br/>disk stores: cache, play state, history, liked, offline files, play stats"]
    models["models/ + main.dart + app.dart<br/>Beat / BeatMix / SearchResult, server seed,<br/>Material 3 dark theme"]
    backend[("Supabase backend, 1..n")]

    screens --> widgets
    screens --> providers
    providers --> service
    providers --> data
    data --> backend
    models -. "wired in main.dart" .-> providers
```

Where it stands: single songs and beatmix queues stream with media notifications and background playback; audio focus pauses or ducks playback when the OS requests it. Playback state stores the last song, position, mix/queue metadata and app-volume setting; startup reloads the song paused and seeks to its saved position. Servers are added through QR code and persisted on device. Search merges server catalogs and caches them for 20 minutes. Home keeps the last 10 plays and shows on-device song/mix play counts. Liked songs and beatmixes download for offline playback on Android and remain streaming bookmarks on iOS. Full details, configuration and feature status live in [`src/frontend/README.md`](src/frontend/README.md).

## Backend (`src/backend-self-hosted`)

More backend detail in [`src/backend-self-hosted/README.MD`](src/backend-self-hosted/README.MD): setup and deployment commands, both Go services, schema, and operational quirks.

### Supabase stack

[`src/backend-self-hosted/docker`](src/backend-self-hosted/docker) contains the official **self-hosted Supabase** Docker Compose stack plus the LibreBeats services. Envoy is the default API gateway; Kong and other options are Compose overrides configured with `sh run.sh config add <name>`. See [Self-Hosting with Docker](https://supabase.com/docs/guides/self-hosting/docker).

- Run `sh setup.sh [--project-dir <name>]` from the `docker/` checkout to create a deployment directory (default: `supabase-project/`). The bootstrap script is Linux-only.
- In that deployment directory, use `sh run.sh start|stop|status|logs [svc]|secrets|config`. `sh run.sh secrets` prints credentials and API keys; keep its output private.
- `sh update.sh` upgrades a deployment; `sh reset.sh` deletes its data.

### Go services

| Service | Package path | Responsibility |
|---------|----------------|----------------|
| **migration** | [`docker/service/migration`](src/backend-self-hosted/docker/service/migration) | One-shot Go runner applies numbered SQL scripts and records them in `Librebeats.Migrations` |
| **audio** | [`docker/service/audio`](src/backend-self-hosted/docker/service/audio) | Go worker consumes `audiopipe-input` (PGMQ), runs yt-dlp, uploads to Storage, writes `Beat` / `BeatMix` |

### Database schema (`Librebeats`)

Defined in [`0 initial.sql`](src/backend-self-hosted/docker/service/migration/scripts/0%20initial.sql):

```mermaid
erDiagram
    RawBeat ||--o| Beat : "promoted to"
    BeatMix ||--o{ BeatMixBeat : contains
    Beat ||--o{ BeatMixBeat : "appears in"
```

`Beat` points at its `RawBeat` (the raw download: source, storage locations, duration) through `RawBeatId` and adds title, artist, tags and the streaming/thumbnail urls, `AudioOutputLog` and `Migrations` don't reference anything.

| Table | Purpose | Client access |
|-------|---------|----------------|
| `RawBeat` | Staging: source URL, storage keys, duration | Authenticated **SELECT** (`menu` reads durations from here) |
| `Beat` | Published track metadata + streaming URLs | Authenticated **SELECT** |
| `BeatMix` | Playlist / mix metadata | Authenticated **SELECT** |
| `BeatMixBeat` | Beat ↔ mix junction | Authenticated **SELECT** |
| `AudioOutputLog` | Ingest / processing log | Service role only |
| `Migrations` | Applied migration tracking | Service role only |

**PGMQ** queues: `audiopipe-input` (work), `audiopipe-dlq` (failed jobs) — message shape `{ "url": "https://..." }`. The audio worker uses **visibility timeout** (`pgmq.read`); messages are only deleted on success (`pgmq.delete`). Transient failures retry until `QUEUE_MAX_READ_COUNT`; poison or exhausted messages move to the DLQ.

### Audio pipeline

1. Poll PGMQ for a URL message.
2. Detect single video vs playlist (`playlist?` in URL).
3. Download with **yt-dlp** (Opus + thumbnails).
4. Upload to Supabase Storage buckets.
5. Insert `RawBeat` → `Beat`; for playlists, `BeatMix` + `BeatMixBeat`.

Same flow, one box per file:

```mermaid
flowchart LR
    main["main.go<br/>consumer loop,<br/>polls the queue"] --> queue["queue.go<br/>pgmq.read with visibility timeout,<br/>delete only on success"]
    queue --> helpers["pipeline.go<br/>parses { url } messages,<br/>video vs playlist"]
    helpers --> downloader["sourceHelper.go<br/>yt-dlp, Opus + thumbnails"]
    downloader --> uploader["storage.go<br/>Storage uploads"]
    uploader --> writer["database.go<br/>RawBeat → Beat,<br/>BeatMix + junction for playlists"]
    queue -. "read count ≥ QUEUE_MAX_READ_COUNT<br/>or poison" .-> dlq[["audiopipe-dlq"]]
```

## Backend (`src/backend`)

The same backend as a Supabase CLI project: the migrations (schema, queues, storage buckets and a seeded listener user) plus the `menu` edge function, deployable to any Supabase instance, the hosted free tier works fine. The big difference with the self hosted stack is that the Go programs don't work here. A hosted project has nowhere to run your own containers, `db push` does what the migration runner did and the audio worker has no place to live, so no ingest.

- `supabase start` gives a trimmed local dev stack (realtime, analytics and the mail catcher are turned off)
- `deploy.sh` / `deploy.ps1` push everything to the linked project, the `deploy-no-login` variants do the same driven by env vars for CI or servers that never ran `supabase login`
- `revert.sh` / `revert.ps1` (+ no-login variants) take a deployment out again, listener user and buckets included

How to use the scripts, the current cli version mess and baselining instances the Go runner already migrated is all in [`src/backend/README.md`](src/backend/README.md).

## Testing

Both the Go services and the Flutter app have unit tests, none of them need Docker, Postgres, yt-dlp or a device.

```bash
# Migration helpers + script naming
cd src/backend-self-hosted/docker/service/migration
go test ./...

# Pipeline parsing, file utilities, env guards, models
cd src/backend-self-hosted/docker/service/audio
go test ./...

# Frontend unit + widget tests
cd src/frontend
flutter test
```

| Package | What is tested |
|---------|----------------|
| `migration` | Migration filename ID parsing, “migrations table missing” detection, `scripts/` naming convention |
| `audio` | Queue JSON URL parsing, playlist URL detection, directory/file helpers, archive lookup, `ProgressState`, required env panics |
| `frontend` | Models, ServerRegistry (persistence/reconnect), catalog provider (merge/drip/cache/failures/search), liked store + provider (downloads, shared files, sweep), disk stores, QR payload parsing, add-server dialog, BeatTile, browse grid, library, settings servers + storage cards |

The Go and Flutter tests above run without Docker. Docker-backed stack checks are available under [`src/backend-self-hosted/docker/tests`](src/backend-self-hosted/docker/tests) and require Docker.

## Getting started

### Backend, self hosted

Run the bootstrap from [`src/backend-self-hosted/docker`](src/backend-self-hosted/docker) on Linux. It creates a separate deployment directory (default `supabase-project/`); operate the stack from there.

After setup, place a private yt-dlp cookies file at `<deployment-dir>/service/audio/cookies.txt` before the audio image is built. Keep the file out of Git and do not share its contents.

```bash
cd src/backend-self-hosted/docker
sh setup.sh --project-dir supabase-project
cd supabase-project
sh run.sh start
sh run.sh status
```

Use `SUPABASE_PUBLIC_URL` for the API and Studio. Manage services with `sh run.sh stop`, `sh run.sh logs [svc]` and the other `run.sh` commands. Run `sh update.sh` to upgrade (`sh update.sh --dry-run` previews an upgrade) and `sh reset.sh` only when intentionally deleting deployment data.

### Backend, hosted Supabase project

From [`src/backend`](src/backend), deploys schema, buckets, listener user and the `menu` function to a project on supabase.com (the free tier is enough):

```bash
supabase login
supabase link --project-ref <ref>
./deploy.sh
```

No ingest this way (the audio worker only exists in the self-hosted stack), fill the catalog through the SQL editor or point the app at a self-hosted server as well. Details and the no-login variant in [`src/backend/README.md`](src/backend/README.md).

> **Production:** Default Supabase self-host settings are not production-safe. Rotate secrets, review CORS and network access, and follow the [upstream security notes](src/backend-self-hosted/docker/README.md#security) before exposing the stack.

### Frontend

```bash
cd src/frontend
flutter pub get
flutter run \
  --dart-define=LIBREBEATS_SEED_URLS=https://your-server.example.com \
  --dart-define=LIBREBEATS_SEED_KEYS=sb_publishable_yourkey
```

The dart-defines hold the first-run server seed. No login ships in the app: the sign-in account is set up in settings on first run (a default login plus per-server overrides), can arrive via a QR scan, or can be baked into local dev builds with a git-ignored `env.json`. More in [`src/frontend/README.md`](src/frontend/README.md).

## Roadmap

| Area | Target | Current |
|------|--------|---------|
| Playback | Stream from Storage / signed URLs | Done, with background playback + media notification |
| Catalog | Read `Beat` / `BeatMix` from Supabase | Done, menu edge function merged across servers with a 20 min cache |
| Auth | Supabase Auth in Flutter | Wired for existing users, can't register (jet) |
| Music servers | LibreBeats / Navidrome / Jellyfin | Multiple LibreBeats servers via QR in settings, Navidrome/Jellyfin not started |
| Likes + offline | Like songs and beatmixes; play downloaded audio without a server | Android downloads; iOS likes stream because Opus playback is unsupported |
| Ingest | Queue YouTube URLs → catalog | Worker with VT + DLQ; app not connected |
| Tests | CI + integration tests for DB/queue | Go + Flutter unit/widget tests |

Audio worker env (optional): `QUEUE_VISIBILITY_TIMEOUT_SEC` (default 600), `QUEUE_MAX_READ_COUNT` (default 5), `QUEUE_DLQ_NAME` (default `audiopipe-dlq`). Container `restart: unless-stopped`.

## License & upstream

- Supabase self-host files: upstream licensing and docs in [`src/backend-self-hosted/docker/README.md`](src/backend-self-hosted/docker/README.md).
- Other components (Flutter, yt-dlp, Go modules, etc.) carry their own licenses, check each dependency before distribution.

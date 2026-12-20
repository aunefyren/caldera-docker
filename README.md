# caldera-docker

Dockerfile and pre-built images for [Caldera Music headless](https://caldera.homes/music/headless/) - a Plex-powered music daemon for Linux.

This repository is a fork of [`anatosun/plexamp-docker`](https://github.com/anatosun/plexamp-docker), rebuilt for Caldera Music, which replaced Plexamp headless.

## Architectures

| Architecture | Available | Tag                     |
| :----------: | :-------: | ----------------------- |
|  Multi-arch  |    ✅     | latest, \<version tag\> |
|    x86-64    |    ✅     | amd64-\<version tag\>   |
|    arm64     |    ✅     | arm64v8-\<version tag\> |
|    arm32     |    ✅     | arm32v7-\<version tag\> |

The `latest` and version tags are multi-architecture manifests that automatically select the appropriate image for your platform.

### Beta

`ghcr.io/aunefyren/caldera-music:beta` follows Caldera's beta channel, the same
build `install.sh --beta` installs: whichever is newer of the latest beta and
the latest stable release. While a beta is ahead you get the beta; once a stable
release overtakes it, `:beta` moves to that stable release until the next beta
appears. It is multi-arch, with per-arch `amd64-beta`, `arm64v8-beta` and
`arm32v7-beta` tags. Each beta also gets its own version tag, such as
`1.2.0-beta.38`, published as a GitHub prerelease.

`:latest` never picks up a beta. To try one, change `image:` in the compose
file below to `ghcr.io/aunefyren/caldera-music:beta`.

## Authentication

Caldera does **not** use Plex claim tokens. It authenticates with a Plex auth
token, which does not expire in four minutes - so unlike the old Plexamp image,
a slow first pull can no longer cause a failed start.

Authenticate once, interactively. The token is written to your config volume and
reused on every subsequent start.

If you already have the compose file below, the simplest way is to let Compose
supply the volume, devices and environment:

```bash
docker compose run --rm caldera-music --login --player-name "Living Room"
```

Or standalone:

```bash
docker run --rm -it \
  -v ./config:/config \
  --device /dev/snd \
  ghcr.io/aunefyren/caldera-music:latest --login --player-name "Living Room"
```

This prints a QR code plus a short code to enter at
[plex.tv/link](https://plex.tv/link); you have 15 minutes to complete it. The
`-it` flags matter, since without a TTY you cannot see the code.

`--device /dev/snd` matters too: after the PIN step, `--login` goes on to pick an
audio output, and with no sound devices visible it stops with "No audio output
devices found" and `Setup aborted. Token saved`. The token really is saved at
that point, so re-running the command with the device mapped picks up where it
left off and skips the PIN.

Once it completes, start the container normally, with no `CALDERA_TOKEN` set.

If you already have a Plex auth token, skip the interactive step and set
`CALDERA_TOKEN` instead (see below).

## Compose file

```yaml
services:
  caldera-music:
    container_name: caldera-music
    image: ghcr.io/aunefyren/caldera-music:latest
    devices:
      - "/dev/snd:/dev/snd"
    volumes:
      - ./config:/config
    environment:
      - CALDERA_PLAYER_NAME=Living Room
      # Only needed if you did not authenticate with --login above:
      # - CALDERA_TOKEN=xxxxxxxxxxxxxxxxxxxx
    ports:
      - 32500:32500
      - 32412:32412/udp
      - 9999:9999/udp
      - 44201:44201/udp
    restart: unless-stopped
```

Note the unquoted values. In Compose's `- KEY=value` list form, quotes are kept
as part of the value, so `- CALDERA_PLAYER_NAME="Living Room"` produces a player
literally named `"Living Room"`, and a quoted `CALDERA_DEVICE` becomes an ALSA
device name that does not exist. Spaces need no quoting in this form. If you
prefer quotes, use the mapping form instead, which strips them:

```yaml
    environment:
      CALDERA_PLAYER_NAME: "Living Room"
```

Control playback by casting from Plexamp, Plex iOS, or the Plex web app - the
daemon appears as a Plex player on your network.

## Environment variables

| Variable               | Description                                                                      |
| ---------------------- | -------------------------------------------------------------------------------- |
| `CALDERA_TOKEN`        | Plex auth token. Optional once a token is saved in the config volume.              |
| `CALDERA_PLAYER_NAME`  | Name shown in the Plex remote UI. Defaults to `Caldera Music (<hostname>)`.        |
| `CALDERA_DEVICE`       | ALSA output device UID. List them with `--list-devices` (below).                   |
| `CALDERA_EXTRA_ARGS`   | Extra flags passed verbatim, e.g. `--sample-rate 96000 --verbose`.                 |
| `CALDERA_CONFIG`       | Config directory inside the container. Defaults to `/config`.                      |
| `PUID`                 | User id to run the daemon as. Unset means root. See below.                         |
| `PGID`                 | Group id to run the daemon as. Unset means root. See below.                        |

Any arguments passed to the container are forwarded to the daemon instead of
starting it, which is how one-off commands work:

```bash
docker run --rm --device /dev/snd ghcr.io/aunefyren/caldera-music:latest --list-devices
```

## Running as a non-root user

By default the container runs as root, which is what this image has always
done. Set `PUID` and `PGID` to run the daemon as an ordinary user instead:

```yaml
    environment:
      - PUID=1000
      - PGID=1000
```

The entrypoint creates (or adopts) that uid/gid, hands it ownership of the
config volume, and then drops privileges before starting the daemon.

Audio keeps working: the entrypoint reads the group of each node under
`/dev/snd`, recreates those groups inside the container, and joins them. That
is the part people usually have to solve by hand with `group_add`, because a
host audio gid normally has no counterpart in the container.

Notes:

- Both default to `0` if only one is given, so set them together.
- `PUID=0` / `PGID=0` explicitly keeps root.
- The recursive `chown` of the config volume is skipped when ownership already
  matches, so a large warm cache is not re-walked on every restart.

## Ports

| Port         | Purpose                                                      |
| ------------ | ------------------------------------------------------------ |
| `32500/tcp`  | Plex Companion - remote control                                |
| `32412/udp`  | GDM discovery - how Plex clients find this player              |
| `9999/udp`   | xita - multi-room audio between Caldera nodes                  |
| `44201/udp`  | Snapjack - node discovery (multicast `224.0.0.234`)            |

The two discovery ports are multicast and do not usefully cross Docker's bridge
network. If the player does not appear in your Plex apps, that is the usual
reason: use `network_mode: host`.

## Remarks

- **Multi-room sync needs multicast.** Caldera nodes discover each other over
  multicast, which does not cross Docker's default bridge network. If you want
  several nodes to stay in lock-step, add `network_mode: host` and remove the
  port bindings. A single standalone player works fine on the default bridge.
- **"No audio output devices found".** The container can see no ALSA device.
  Either `/dev/snd` was not mapped into that particular `docker run` (easy to
  miss on a one-off `--login`), or the card is held open by something on the
  host such as PipeWire or PulseAudio, or you set `PUID`/`PGID` and the sound
  groups did not resolve. Check what the host itself sees with `aplay -l`, and
  what the container sees with `--list-devices`.
- **`/dev/snd` is needed to play audio, not to run the daemon.** Without it the
  container still starts, registers with Plex, binds all its ports and waits for
  commands -- it simply has no local output to play to. Map it for any instance
  that drives speakers or a DAC, which is the normal case and what the compose
  file above assumes. Running as root, mapping it is enough. Running with
  `PUID`/`PGID`, the entrypoint joins the host's sound groups for you, so
  `group_add` should not be needed; `privileged: true` remains the blunt
  fallback if a setup still refuses.
- **The audio cache lives in the config volume**, at `/config/cache`. Upstream
  it defaults to `$HOME/.cache`, which in a container is lost on every recreate
  and is unwritable under `PUID`/`PGID`; this image points it at `/config`
  instead. It is bounded by the `cache.maxSizeBytes` preference, 512 MiB by
  default, so size your volume with that in mind.
- **Auto-updates are disabled in this image, deliberately.** Upstream, the
  daemon updates itself in place; in a container those writes land in the
  ephemeral layer, vanish on recreate, and get re-downloaded after every
  release. The image is the source of truth instead, and it is rebuilt
  automatically whenever upstream publishes a new version.

## Building

```bash
docker build -t caldera-music .
```

Upstream publishes every release under its own versioned URL but provides no
checksums, so the build verifies instead of trusting: it downloads the requested
version, then compares the version inside the tarball against it and **fails on
a mismatch**. The image is therefore either exactly the version it advertises,
or it does not build.

By default the version comes from `version.json`. To build another one,
including a beta, name it explicitly:

```bash
docker build --build-arg CALDERA_VERSION=1.0.47 -t caldera-music .
docker build --build-arg CALDERA_VERSION=1.2.0-beta.38 -t caldera-music:beta .
# or accept whatever the stable lane is currently serving:
docker build --build-arg CALDERA_VERSION=latest -t caldera-music .
```

## Trademark notice

Caldera Music is a product of Caldera Homes, LLC. Plex is a trademark of Plex,
Inc. This project is an unofficial Docker image and is not affiliated with,
endorsed by, or sponsored by either.

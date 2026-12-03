# Deployment

Project Racing runs on the maintainer's Scaleway machine, at `https://<domain>/`, served at the
root of that domain (see [the machine as it is since 2026-11-17](#the-machine-since-2026-11-17)).
The site was down for part of 2026-11-17, the machine reinstalled; the old domain no longer
points at it. The machine is set up once, by a script that lives outside this repository because
it sets up the whole host, or by hand in the same layout; after that a deployment only replaces
the build.

There are two ways to deploy, and they do the same three things to the machine:

- **The "Deploy" workflow**, started by hand from the Actions tab (until 2026-11-17 a push to
  `main` started it; CI no longer deploys on its own, by the global rule for every repository). See
  [Continuous integration](ci.md#deploying).
- **`./deploy/deploy.ps1`**, from a Windows machine with the repository. This is how a build goes
  online without a commit, and how one goes online when GitHub is having a bad day. `-SkipBuild`
  uploads what was built last time, `-UploadOnly` stops once the archive is on the machine, and
  `-Key` and `-WebPath` point it somewhere else. `-Server root@<host>` is required since
  v1.0.0-rc1: no host is written in the repository, and the Deploy workflow reads its own from the
  repository's `DEPLOY_HOST` variable. The Windows game is no longer packed here since v1.0.0-rc6: the site offers the installer
  of the latest GitHub release ([The installer](installer.md)); only the game servers to download
  are.
- **`./deploy/deploy.sh`**, the same from Linux or macOS (since v1.0.0-rc.29, when the work moved
  to a Linux machine), with the same options in shell form: `--server root@<host>`, `--game-only`,
  `--web-path`, `--skip-build`, `--upload-only`, `--key`, and `--build-only`, which builds and
  packs without a host and uploads nothing. It needs the musl and wasm targets (added when
  missing), `wasm-bindgen` at the version of `Cargo.lock` and, to shrink the module, `wasm-opt`
  (`cargo install wasm-opt`). It cannot build the Windows game server offered on the site's download
  page, which needs a Windows toolchain: without `--game-only` the Linux one alone is packed, with a
  warning. The machine of 2026-11-30 takes `--game-only --web-path /project-racing`, so this does not
  matter there.

All of them build the game server for Linux and the client for the browser, upload them, and run
`deploy/install.sh` as root on the machine.

## What a deployment replaces, and what it never touches

`deploy/install.sh` replaces exactly three things:

```text
/home/project-racing/project-racing-server   the binary, renamed over the old one
/home/project-racing/data/               tracks and car tuning, reloaded while it runs
/var/www/html/project-racing/            the web client: index.html, the bindings, the module
```

then restarts the service and checks it is still up two seconds later, so a binary that dies on
startup fails the deployment instead of passing for one.

The ranked ladder, `/home/project-racing/ratings.ron`, and the player accounts,
`/home/project-racing/accounts.ron` (since v0.1.38), and every player's experience,
`/home/project-racing/progress.ron` (since v0.1.69, see [Rewards](rewards.md)), sit beside them and are
not part of a build: a
deployment restarts the server, which reads them back (see [Quick play and ranked](ranked.md) and
[Protocol](protocol.md#accounts-and-guests)). The accounts file holds password hashes, never
passwords, and is the one file on the machine that cannot be lost without locking players out:
it is worth a copy now and then.

Feedback from the beta panel (since v0.1.5) is kept beside them in `/home/project-racing/feedback.log`,
and mailed on when `/home/project-racing/mail.netrc` holds the mailbox's login, a file the user writes
there and nobody else (see [The beta panel and feedback](feedback.md)).

It **never** touches the `project-racing` user, the systemd unit, the Apache configuration, the TLS
certificate, or anything under the document root that is not its own directory. Those belong to
the machine, not to the repository: a deployment that rewrote the virtual host could take the
whole site down, and the game is the least important thing on it. So `install.sh` checks they are
there and **stops with a message instead of creating them**. Creating them is
the machine's own `setup-server.sh`'s job (see [below](#setting-the-machine-up-once)), and a
deliberate act.

The two replacements that are not a single rename are staged beside their target and swapped in:
a deployment that fails halfway leaves the running server with the tracks it already had, and
nobody loading the page gets half a module.

## Setting the machine up, once

Not from this repository. The machine serves more than this game, and a script that creates the
`project-racing` user and edits the shared virtual host is the machine's business rather than one
game's — so it lives with the maintainer, as `~/Documents/setup-server.sh`, and it knows about
every game on the host.

```sh
scp ~/Documents/setup-server.sh root@<host>:/tmp/
ssh root@<host> sh /tmp/setup-server.sh --ci-key "$(cat ~/.ssh/deploy.pub)"
```

It sets up every game on the host: for each one, the system user, the home, the web directory, the
systemd unit on its own loopback port, the Apache configuration, and one `Include` line inside the
`SSLEngine on` block of the virtual host. It enables the Apache modules the games need, installs
`apache2` on a machine that has none — the only package it ever installs — and ends by allowing
the deployment key.

**It never upgrades the system and never touches TLS.** Keeping the machine patched, and holding
a certificate, are the maintainer's business and not a setup script's. It reads the virtual host
certbot wrote, to add a line to it, and that is the whole of its dealings with either. Where
certbot has not run yet it does everything else and says what is missing, so either order works:
the certificate then this script, or this script, the certificate, and this script again.

It is idempotent, which is also how the machine is changed afterwards: run it again after adding
a game, moving a port, or getting the certificate. `--dry-run` says what it would change and
changes nothing; `--only project-racing` restricts it to this game. Anything it overwrites is backed up
beside itself with a timestamp first, and the virtual host is `configtest`ed before Apache is
reloaded, then put back as it was if the check fails — a broken configuration there takes down
every site on the machine, not just the game.

The one thing it will not do is choose between two TLS virtual hosts that could both serve the
domain. It stops and says so instead.

### The deployment key

Generate the pair on your own machine, give the public half to the setup script above, and the
private half to GitHub:

```sh
ssh-keygen -t ed25519 -N "" -C "project-racing deploy" -f ~/.ssh/deploy
```

In the repository: **Settings → Secrets and variables → Actions → New repository secret**, named
`DEPLOY_SSH_KEY`, holding the whole of `~/.ssh/deploy` — the private file, `BEGIN`/`END` lines
included. That is the only thing the workflow needs; it is in the repository already and appears
in the Actions tab by itself. The same key serves the other game's repository.

### What the setup script leaves for this game

```text
/etc/systemd/system/project-racing.service   its own user, loopback port 8081, RUST_LOG=info
/etc/apache2/project-racing.conf             the WebSocket proxy, the wasm media type, the directory
<the TLS virtual host>                   one Include line, inside the SSLEngine block
/home/project-racing/                        the server's home, owned by the project-racing user
/var/www/html/project-racing/                where the web client goes
```

The port is 8081 and not the default 8080, which belongs to the other game on the same machine.
Nothing there writes to `/var/www/html` itself: the document root and whatever landing page sits
in it belong to the site.

### The machine since 2026-11-30

The site's machine went offline about 2026-11-30, its domain no longer resolving. On 2026-11-30 the
user gave a new machine and a new domain, with the word "Nouveau serveur frais, nouveau domaine
[...]. Je veux le jeu simplement à [le domaine]/star-racer. Tu as l'install, setup etc... à
refaire": the game alone, no site around it, at `/star-racer/` of a domain whose root is another
site of the user's (a Rails application behind Apache, its `ProxyPass /` sending everything to it).
Ubuntu 26.04, 2 cores, 2 GB, a disk of 35 GB; Apache, a certbot certificate and that site were
already there. Set up by hand that day:

- the `star-racer` system user and home, `/var/www/html/star-racer/`, and the unit as above, on
  port 8081, enabled;
- `/etc/apache2/star-racer.conf`, included in the TLS virtual host **before** the other site's proxy
  configuration, whose `ProxyPass /` would otherwise take `/star-racer` too (the virtual host before
  it kept beside it, `.before-star-racer.<date>`; `proxy` and `proxy_http` were already enabled):

```apache
ProxyPass /star-racer/ws http://127.0.0.1:8081/ws upgrade=websocket
ProxyPass /star-racer !
Alias /star-racer /var/www/html/star-racer
<Directory "/var/www/html/star-racer">
	Options -Indexes
	AllowOverride None
	Require all granted
	AddType application/wasm .wasm
</Directory>
```

`deploy.ps1` is given `-GameOnly -WebPath /star-racer` there (`deploy.sh`, `--game-only --web-path /star-racer`): the game's page at the root of the web
directory, no site and no downloads around it, and the check fetches `/star-racer/` and its module.
The page plays on `/star-racer/ws`, the server beside it (`settings::game_directory`), and the native
client's default server is the GitHub variable `GAME_SERVER`, set to that address with its path.

### The machine since 2026-12-02

The machine was made again on 2026-12-02, about 15:00: Ubuntu 26.04, one core, 950 MB, a disk of
8 GB, Apache with a certbot certificate for the domain, a page at the document root and another
game of the user's, project-mmo, on 8082. Nothing of this game was left on it, the accounts,
ladder and progress of the machine before included. It was found so on 2026-12-03 by the
**Inspect the machine** workflow (`.github/workflows/inspect-machine.yml`), which lists what is
there without changing anything: the user had no PC, so neither a shell on the machine nor
`deploy.sh` was at hand, and every look at the machine goes through GitHub's runners.

Since v1.0.0-rc.33 the Deploy workflow sets such a machine up itself: `deploy/setup.sh`, run
before `install.sh`, makes the `project-racing` user and home, `/var/www/html/project-racing/`,
the unit (the server on 127.0.0.1:8081) and `/etc/apache2/project-racing.conf`, included in the
TLS virtual host before the first other game's Include or proxy, with `apache2ctl configtest` and
the virtual host put back if it fails; once that is done it does nothing. The conf also keeps
`/star-racer/ws` proxied to the server, for the first Android APK, and redirects `/star-racer`'s
pages to `/project-racing/`. The workflow's key is one made for it on 2026-12-02, which the user
added to the machine.

Since v1.0.0-rc.35 the Deploy workflow puts the site there again, at the user's word on
2026-12-03 (asked whether to bring the home page back, "Oui"): `site/` at `/project-racing/`, the
game inside it at `/project-racing/play/` (it plays on `/project-racing/ws`, one level up), and the
Linux game server packed into `downloads/`, as `deploy.sh` does without `--game-only`. The site's
links are relative, since it is no longer served at a domain's root; its downloads point at the
latest GitHub release of `primo-games/project-racing`, Android's APK among them; the Windows game
server, which needs a Windows build, is shown as coming back.

### Renamed project-racing (2026-12-02)

The game is called project-racing for now (the user's word on 2026-12-02: "Le projet est maintenant
et temporaire project-racing"), served at `/project-racing/` of the machine of 2026-11-30. Since the
name `install.sh` derives everything from is `project-racing`, the machine follows once, before
the first deployment under the new name. From v1.0.0-rc.32 `deploy/migrate.sh` was to do it, run by the
Deploy workflow before `install.sh`, but the machine was made again before it ran (see above) (the user has no PC for a while, so deployments go through
GitHub; the workflow's key is one made for it that day, added to the machine by the user from
Scaleway's console); it does nothing once the move is done:

- stop and disable `star-racer.service`; make the `project-racing` user, move
  `/home/star-racer` to `/home/project-racing` (the accounts, the ladder, the progress, the
  feedback and `mail.netrc` go with it) and give it to that user; the unit
  `project-racing.service` as above with the new paths, on the same port 8081, enabled;
- `/etc/apache2/project-racing.conf` as above with `/project-racing` for `/star-racer`, included
  where the old one was, and `RedirectMatch permanent "^/star-racer(/.*)?$" "/project-racing/"` so
  the old address leads to the new one, and `ProxyPass /star-racer/ws http://127.0.0.1:8081/ws
  upgrade=websocket` kept before it, since a WebSocket does not follow a redirect and the first
  Android APK (docs/android.md) plays on `/star-racer/ws`; `apache2ctl configtest`, then a reload;
- `/var/www/html/project-racing/` made, empty: the deployment fills it;
- then `deploy/deploy.sh --server root@<host> --game-only --web-path /project-racing`, and the
  `GAME_SERVER` variable pointed at the new path for the native client.

What players keep is not renamed, so nobody loses anything to a temporary name: the native data
directory (`%APPDATA%\Star Racer\data`), the browser's `star-racer/identity` key, the signing
context of the handshake (so the protocol did not change) and the installer's id `StarRacer`, which
installed games update by. The GitHub repository keeps its name.

### The machine since 2026-11-17

The machine was reinstalled again on 2026-11-17 (Ubuntu 26.04, one core, 950 MB): Apache and a
certbot certificate for `<domain>` only, its TLS virtual host
(`sites-available/000-default-le-ssl.conf`) serving `/var/www/html`, plain HTTP redirecting to it,
and nothing of the game. The game was set up by hand that day, in the setup script's layout: the
`star-racer` system user and home, `/var/www/html/star-racer/`, and the unit:

```ini
# /etc/systemd/system/star-racer.service
[Service]
User=star-racer
Group=star-racer
WorkingDirectory=/home/star-racer
ExecStart=/home/star-racer/star-racer-server --data-dir /home/star-racer/data --port 8081
Environment=RUST_LOG=info
Restart=on-failure
RestartSec=2
```

The game is served at the root of the domain, so the page finds its server at `/ws`. The TLS
virtual host gained one line, `Include /etc/apache2/star-racer.conf`, after certbot's own (the file
before it is kept beside it, `.before-star-racer.<date>`), and `proxy` and `proxy_http` were
enabled:

```apache
# /etc/apache2/star-racer.conf
DocumentRoot /var/www/html/star-racer
<Location "/ws">
	ProxyPass "http://127.0.0.1:8081/ws" upgrade=websocket
</Location>
<Directory "/var/www/html/star-racer">
	Options -Indexes
	AllowOverride None
	Require all granted
	AddType application/wasm .wasm
</Directory>
```

`deploy.ps1` is given this machine since then (`-Server root@<host>`, the page at the root).

On 2026-11-24 the machine was made again by the user (Ubuntu 26.04, 2 cores, 3.9 GB, a disk of
17 GB, Apache and a certbot certificate for the site's domain only), and the game set up on it by
hand in exactly the layout above: the user, the home, the web directory, the unit (now with an
`[Install]` section, enabled so it starts with the machine), `/etc/apache2/star-racer.conf`
included after certbot's line in `000-default-le-ssl.conf` (the file before kept beside it), and
`proxy` and `proxy_http` enabled. No `mail.netrc` yet: feedback is kept on the machine, not mailed
(docs/feedback.md).
What follows is the machine before.

### The machine from November 2026 to 2026-11-17

The machine was reinstalled on 2026-11-05 (Ubuntu 26.04, one core, under a gigabyte of memory),
with Apache, a certbot certificate and another site, and nothing of the game. The setup script was
not at hand, so the game was set up on it by hand on 2026-11-06, with the same user, home, web
directory and unit as the script's, but wired into Apache the way the other site on the machine
is, which leaves the virtual host certbot wrote untouched:

```text
/etc/apache2/conf-available/star-racer.conf   enabled with a2enconf, so every virtual host has it
```

```apache
<Location "/star-racer/ws">
	ProxyPass "http://127.0.0.1:8081/ws" upgrade=websocket
</Location>
<Directory "/var/www/html/star-racer">
	Options -Indexes
	AllowOverride None
	Require all granted
	AddType application/wasm .wasm
</Directory>
# The game was Space Race until 2026-11-11: its old address leads to the new one.
RedirectMatch permanent "^/space-race(/.*)?$" "/star-racer/"
```

On 2026-11-11 the machine followed the renaming to Star Racer: the `star-racer` user, home, web
directory and unit were made by hand in the same layout, the `space-race` service stopped and
disabled, its conf swapped for the one above, and v0.1.26 installed with `install.sh`. The old
user, home, unit file and web directory were removed the same day, at the maintainer's word.

### The site's own domain

The domain `<domain>` points at the same machine and serves the game at its root, from the
same directory, so the page reaches its server at `/ws`
([it finds it from its own address](#the-web-client-finds-its-own-server)):

```text
/etc/apache2/sites-available/002-plain-project-racing.conf   enabled with a2ensite
```

```apache
<VirtualHost *:80>
	ServerName <domain>
	DocumentRoot /var/www/html/project-racing
	<Location "/ws">
		ProxyPass "http://127.0.0.1:8081/ws" upgrade=websocket
	</Location>
</VirtualHost>
```

The page always connects over `wss://`, so the name needed a certificate of its own, which is the
maintainer's: they requested it the same day (`certbot --apache -d <domain>`, which writes
the TLS virtual host from this one and redirects plain HTTP to it). Since then
`https://<domain>/` serves the game and `wss://<domain>/ws` reaches its server. A deployment needs no change: both names serve the one directory `install.sh`
replaces.

`upgrade=websocket` lets `mod_proxy_http` carry the WebSocket by itself (Apache 2.4.47 and
later), so no other module is needed. Ubuntu's own configuration already compresses
`application/wasm`: the 52 MB module of the time went over the wire as 14.5 MB (it is 23.9 MB since v0.1.26, see
[Web build](web.md#size)). Checked through Apache both
ways, the browser over `wss://` and the native client over plain `ws://` through an SSH tunnel to
the machine's port 80.

## The site

Since v0.1.7, at the user's word ("Un site pour [le domaine] qui englobe le jeu"), the site's domain
is a site with the game inside it, rather than the game alone:

- `/` is `site/index.html`, laid out anew in v1.0.0-rc.20 as the game's first screen is (the user's word on 2026-11-27, "Améliore/refonds l'accueil"): a shot of the race full screen, and down the left the logo, BETA and BY JOKO GAMES, the title on one line, PLAY NOW and DOWNLOAD as the game's menu buttons, the release's countdown; then the game in three cards and three lines (turbo, garage, editor), HOW TO DRIVE with the default keys and buttons, the Hippodrome, and the beta with the ways in again; the studio's logo in the footer. Its shots (`hero.jpg`, `hippodrome.jpg`) are the client's `--clean` captures at 1920 by 1080, made JPEG with ffmpeg; `logo.png` and `joko.png` are the logos at 96 pixels. Before it: the poster behind the title, BETA, a countdown to the release on
  January 1, 2027, PLAY IN YOUR BROWSER and DOWNLOAD, the game in a few cards, the two circuits, the beta and how to send feedback. The game's look: black, neon
  blue, magenta, the beta's amber, and its own font, Saira, served from the site (`site/fonts`), so
  the site asks nothing of another server. Images in `site/img`, taken from the trailer's take.
- `/play/` is the game, `client/web` and the module, full page as before. A page served from a
  `play/` directory plays on the server one level up, `/ws` (`settings::game_directory`), so the
  proxy is unchanged.
- `/download.html` (`site/download.html`) offers, since v1.0.0-rc6, the Windows installer and the
  Linux build of the latest GitHub release, under the names that never change
  (`releases/latest/download/...`, [The installer](installer.md)), and the game servers `deploy.ps1`
  packs into `/downloads/`. macOS waits for a release GitHub finds a Mac for, and sends its
  players to the browser meanwhile. From v0.1.7 to v1.0.0-rc5, while GitHub was gone, `deploy.ps1`
  packed the Windows client itself into `/downloads/project-racing-windows-x86_64.zip`.

`deploy.ps1` lays it out: the site at the root of `web/`, the game in `web/play/`, and the download.
Until v0.1.14 the page also had the race looping silently behind the title (`media/loop.mp4`) and
the trailer (`media/trailer.mp4`), made here and not versioned; the user had them taken off on
2026-11-23, to be made again (see [The film](film.md#the-trailer)). `install.sh`
replaces the web directory whole, as before.

## Why nothing is built on the machine

Tried once, on 2026-11-23 (v0.1.11, the user's word "La compilation target se fera sur la target"),
and given up the same day at the user's word ("tu repasseras les compils ici"): the machine (2
cores, 3.9 GB of memory, a disk of 7.9 GB) built the game server in 1 min 49 s, but the web
client's fat link-time optimization reached 3.6 GB and was killed for want of memory, with a 1 GB
swap file, and the build cache left the disk at 92%. The cache and the swap file were removed;
Rust 1.100.0, `wasm-bindgen-cli` 0.2.130, `build-essential`, `pkg-config` and `binaryen` stayed
installed on the machine (about 1.2 GB in `/root/.rustup` and `/root/.cargo`).

Until September 2026 the machine had one core, a gigabyte of memory and no Rust toolchain; the
one that replaced it is larger, but still has no toolchain and no reason to grow one. The server
is cross-compiled to `x86_64-unknown-linux-musl`, from Windows by `deploy.ps1` and from a runner
by the workflow. Every crate the server uses is pure Rust and that target brings its own libc and
CRT objects, so no cross C compiler is needed -- but it still reaches for `cc` as its linker,
which a Windows machine does not have (``linker `cc` not found``). So `.cargo/config.toml` points
it at `rust-lld` instead, which ships with the toolchain and which rustc finds by name in its own
sysroot. The result is a `static-pie` ELF binary that depends on no library on the machine.

The mistake is easy to repeat: a Linux runner has a `cc`, so CI would have linked happily and
never shown the problem. The setting is committed rather than left to each machine, so Windows
and the runner build the same way.

That target and the wasm one each have a cache of their own, which is why both scripts name a
single crate with `-p` where the rest of the project builds the whole workspace.

## The web client finds its own server

A page served from the site connects to `wss://<the same host>/<its own directory>/ws` unless the
address says otherwise. Served at `/project-racing/index.html`, it reaches `/project-racing/ws`, which the
proxy forwards to the game server: a deployed page needs no `?server=` at all. A page served from
`127.0.0.1` is the exception — there is no proxy in front of a development server — and falls back
to `ws://127.0.0.1:8080/ws`. `?server=` still overrides both, and so does a server typed in the
settings. The native client plays on `<domain>` by default, over `wss://` like a page (see
[Protocol](protocol.md#the-servers-address)).

## Day to day

```sh
systemctl status project-racing        # is it running
journalctl -u project-racing -f        # what it is doing
systemctl restart project-racing       # after editing a track or the car by hand
```

Tracks and `car.ron` in `/home/project-racing/data` are reloaded within a second of being saved, so the
car can be tuned on the live server without restarting it. The next deployment overwrites them.

A deployment restarts the server, which drops everyone connected and ends any race in progress.
Nothing is persisted, so there is nothing to lose beyond the race itself.

## What this deliberately does not do

The machine is a personal one, running an unknown project: the setup is kept small rather than
hardened. The CI deploys as `root` over SSH with a key that has no command restriction, and the
host key is scanned rather than pinned. There is no staging environment, no rollback beyond
deploying the previous commit again, no firewall rule for the game (it is only reachable through
the loopback), no rate limiting, and no separate log file — journald keeps the logs.

The systemd unit does take the cheap protections: its own unprivileged user, `NoNewPrivileges`,
`PrivateTmp`, a read-only view of the filesystem (`ProtectSystem=strict`) with its own home as
the single writable path. They cost nothing and are already there.

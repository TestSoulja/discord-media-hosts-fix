# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html):
`MAJOR.MINOR.PATCH`.

- **MAJOR** — a change that breaks an existing setup or command line.
- **MINOR** — new behavior or options, backwards compatible.
- **PATCH** — fixes and documentation only, no behavior change.

Every release is a git tag `v<version>` (for example `v1.3.0`), and the release
archive `discord-media-hosts-fix.zip` (`discord-media-fix.zip` before 1.7.1)
always contains exactly the three working files:
`fix-discord-media.bat`, `fix-discord-media.ps1`, `remove-pins.bat`.
The workflow builds it with the same Windows PowerShell as the documented local
command, so the released archive is byte-identical to a local rebuild.

## [1.12.0] - 2026-12-20

### Added

- **DoH fallback when the range and the resolver find nothing.** After the
  normal sweep and the 12 s retry return no living address and `curl.exe` is
  present, the script asks `https://1.1.1.1/dns-query` for
  `media.discordapp.net`, keeps valid IPv4 answers that were not probed yet and
  probes only those. It prints
  `DoH returned N new address(es) for media.discordapp.net - probing them.` and
  still exits with code `2` when no new answer answers. A healthy hosts check
  or a successful sweep never calls DoH.
- **Per-address post-write verification.** After the write, every pinned name
  is requested through `hosts` and every pinned address is requested on its own
  with `--resolve` at `/attachments/0/0/probe.png`. A failure names the host and
  the address (`name via ip (...)`).
- **Console entry paths are tested through `cmd`.** The suite runs the real
  `.bat` files for the VPN menu choices 1 and 2, `remove-pins.bat` with and
  without a pin block, a declined elevation prompt and the script's refusal of
  a system hosts write without administrator rights. The Windows UAC dialog
  itself and an elevated double-click remain a manual check (see `BACKLOG.md`).

### Fixed

- **Dry-run verdict on an unstarted bypass.** A `-DryRun` with no live address
  and no running `winws` no longer says the bypass is running or blames the
  current config: it says the bypass was not started, names the config a real
  run would try, avoids the `another zapret config` advice, and ends with
  `Done (dry run) - nothing was changed.` (exit `0`). A real run and a dry run
  with zapret already running keep the existing verdict.

### Changed

- **Old curl builds get a bounded one-by-one probe queue.** Without
  `--parallel` the first pass probes at most 20 addresses at 6 s and the retry
  at most 4 at 12 s: 168 s for the 28-address list instead of 312 s. The cut is
  printed as `probe budget: checked X of Y addresses one by one, Z skipped`.
  `-ExtraIPs`, preferred and resolver answers stay inside the queue; the
  parallel path is not capped.
- **The post-write check treats HTTP 5xx as a failure and checks each pinned
  address.** On the missing-attachment path a node counts as serving the name
  only for HTTP 2xx, 3xx or 4xx other than `403`/`421`: `403`/`421` is still
  `refused this host (HTTP ...)`, a 5xx is `server error (HTTP ...)`, anything
  else is no answer. The block stays in `hosts` (undo with `remove-pins.bat`)
  and the run exits with code `1`.
- **Russian text comes first in user-facing documentation.** `README.md` now
  opens with the Russian header and Russian section, with English below;
  `dist/release-notes.md` (and the GitHub Release body built from it) starts
  with the Russian block from `RELEASE_NOTES.ru.md` and continues with the
  English `CHANGELOG.md` section. `CHANGELOG.md` remains English; the script
  and the three shipped files are unchanged.

## [1.11.2] - 2026-12-20

### Fixed

- **`-ExtraIPs` accepts IPv4 only.** An IPv6 literal or a typo in the list is
  now rejected before any probe or hosts write: the script lists the rejected
  values, prints `Stopped - nothing was changed.` and exits with code `1`.
  Valid IPv4 lists behave as before.
- **Pin sorting never fails on a non-IPv4 line.** Pin addresses are validated
  and sorted as IPv4; a non-IPv4 entry already in the pin block (for example an
  IPv6 literal) is dropped instead of crashing the run, and only IPv4 addresses
  are written to the block. The order for existing IPv4 inputs is unchanged.

### Changed

- **CI and release workflows use `actions/checkout@v7`** instead of `v4`,
  removing the Node.js 20 deprecation warning.

## [1.11.1] - 2026-12-04

### Added

- **Live progress while the run works.** Every address probe is announced with
  its position and timeout (`checking 2/5 162.159.130.233 (up to 4 s)`), every
  config with `Trying config 3/6: ... - up to a minute`, and the parallel range
  sweep and the wait for the bypass process with their time limits. The window
  title says `working` while the run is busy.

### Changed

- **Every run ends with one explicit marker.** Success prints
  `Done - you can close this window.`, a refusal prints
  `Stopped - see Next step above.`, a dry run prints
  `Done (dry run) - nothing was changed.`, and `-Remove` prints
  `Done - the pins are removed.` The title ends as `done` or `stopped`. Plain
  lines only: no carriage returns, ANSI codes or spinners, so redirected logs
  and the test suite stay clean.

## [1.11.0] - 2026-12-04

### Added

- **A diagnostics block in the report.** Before anything is written, the run
  compares the system resolver's answer for `media.discordapp.net` with the same
  question asked over DoH (`https://1.1.1.1/dns-query`, through the same
  `curl.exe`), reports whether the hosts have AAAA records and whether one of
  them accepts TCP 443, reads the WinINET system proxy, and keeps the existing
  TLS-interception check. Findings are stated, never silently "fixed": DNS and
  IPv6 settings are not changed by the script.
- **A closing summary block.** Every run ends with what was found (DNS, IPv6,
  VPN/proxy, TLS interception), what happened to `hosts`, what is still broken,
  and one next step. A failed run names that next step explicitly instead of
  leaving the person to sweep every zapret config at random.

### Changed

- **The launch contract is the bundle's own `general*.bat`.** The config that
  starts is the `.bat` the bundle ships (the user's choice, `general.bat` by
  default), not an executable guessed by name. The executable search is now used
  only to recognise the folder, name what is running and explain a failure. A
  folder that looks like zapret but has an unknown binary is accepted in
  hosts-only mode with that binary named, instead of being called "not zapret".
- **Already running and service-managed bypasses are left alone.** `winws2` and
  `winws` are both listed, and a bypass that belongs to a Windows service is
  neither stopped nor restarted; the run says so and moves on to the hosts work.
- **The three switches stay independent:** `-NoLaunch` never starts, stops or
  replaces zapret, `-NoRestartDiscord` never touches the Discord client, and
  `-NoRestart` remains the old synonym of `-NoRestartDiscord`.
- **A host verdict is evidence, not one sample.** The four media hosts are now
  checked per A-address: the records are queried from DNS directly (not through
  the current `hosts` pins), and every address gets its own `--resolve` request
  with a 3 s connect timeout and a 4 s total timeout. The verdict is "all
  answered" (not pinned), "some answered" (pin exactly those, name the silent
  ones) or "none answered" (not pinned, with a next step). A DNS answer order
  change cannot flip the result, and a stale pin is dropped even when the host
  itself answers.
- **Pins are sorted by IP, so a repeat run is a no-op.** The same set of
  addresses always produces the same block text. A second run with nothing to
  change says `the address list is already correct`, writes no file, creates no
  backup and does not restart Discord; a client restart now happens only when
  the hosts file actually changed.

## [1.10.2] - 2026-12-04

### Added

- **zapret 2.0.0 support.** `zapret-discord-youtube` 2.0.0 ships the zapret2 core
  as `bin\winws2.exe` and runs the `winws2` process. The script now recognises
  both `winws2` and `winws`, in `bin\` or in the bundle root, so detection, the
  service check, the start wait and the config restart work on the new build as
  well as on older ones (1.10.4 and earlier). One function returns the accepted
  executable and process names; every lookup goes through it.
- **`cdn.discordapp.com` is checked as a host in its own right.** Attachments
  are served from it. Each host now gets its own decision: a host that answers
  normally is not pinned, a broken host is pinned only when an alternative
  address actually answers for that host, and a host with no answering address
  is reported and left alone. A working host keeps an existing pin if it already
  had one, so fixing one host does not unpin another.

### Changed

- **A bundle with an unknown binary is named, not dismissed.** If the folder
  looks like zapret (`bin\`, `lists\` or `general*.bat`) but has no supported
  `winws2.exe`/`winws.exe`, the script prints the executable it found and
  continues in hosts-only mode. When zapret is not running, the output says so.

### Fixed

- **A healthy pin is no longer called a failure.** The post-write check asked
  for `https://media.discordapp.net/`, and the Discord CDN answers **403** on
  that bare root even when the node serves the name: TLS and the backend are
  fine, attachments load, but the run ended with "the names do not answer
  through them" and exit code 1. The check now asks for a missing attachment
  (`/attachments/0/0/probe.png`), where Discord itself answers 404 while a node
  that refuses the host answers 403/421. Reproduced live against
  `162.159.141.232` and three more addresses: root 403, attachment path 404
  with body `This content is no longer available.`

## [1.10.1] - 2026-11-25

### Fixed

- **1.10.0 did not start.** `fix-discord-media.bat` had an unescaped `)` inside
  the missing-`.ps1` message: cmd took it as the end of the `if not exist (...)`
  block and rejected the whole file with `then was unexpected at this time`,
  exit 255 — a double-click did nothing. The parentheses are escaped (`^(` and
  `^)`), the message reads exactly as before, and `remove-pins.bat` needed no
  change. 1.10.1 is published as the latest release in place of 1.10.0; the
  1.10.0 page keeps its archive and now opens with a warning that points here.
- Three execution checks now start the real `.bat` files through `cmd /c <nul>`:
  `-Version` prints the version and exits 0, and each `.bat` run without its
  `.ps1` names the missing file and exits 1. On the 1.10.0 entry point they fail
  with the same `was unexpected` error a person saw.

## [1.10.0] - 2026-11-25

**Broken entry point.** `fix-discord-media.bat` in this release does not start:
an unescaped `)` in the missing-`.ps1` message ends the `if` block and cmd
rejects the file (`then was unexpected at this time`, exit 255). Use 1.10.1.

The fix no longer gives up on a network where only a few addresses of the
Discord CDN range answer — the profile where a manual `curl --resolve` loop
shows a mix of success and `exit=28`.

**What a run looks like now.** Still one double-click and no questions, apart
from the VPN choice when a tunnel carries the default route. The run probes the
whole known range plus whatever the resolver returns for
`media.discordapp.net`, so it also recovers when the pinned addresses have
rotated. A network where a minority of the range answers ends with pins. A
network where no address answers, or where TCP connects but TLS dies by name,
is named as such and nothing is written (exit code `2`). A write that cannot be
confirmed through the names exits with code `1` instead of printing "Address
list updated" over pins that would leave images broken.

### Added

- The sweep probes the whole known range instead of the first eight addresses,
  in one `curl --parallel` process. A curl older than 7.66 falls back to one
  process per address, so the fix still works on Windows 10 1803–1909. Measured
  twice on a network where nothing answered: 57–58 s in total — 24 s for 28
  addresses in four waves of eight, 24 s for the 12-address retry at twice the
  timeout, 8 s for the diagnosis that follows. Without `--parallel` the same
  range takes just over five minutes (28 × 6 s + 12 × 12 s ≈ 312 s), because
  the waves become one probe after another. That path says so on the console:
  `this curl has no --parallel - checking one address at a time (slower)`.
- Resolver answers for `media.discordapp.net` are probed too, so an address
  outside the hardcoded range can be used when the pins rotated.
- After the write, every pinned name is requested through `hosts`. A node that
  answers `403`/`421` refuses the host, and a name that does not answer at all
  is a failure now: the run no longer prints "Address list updated" over a pin
  that cannot work.

### Fixed

- The parallel pass never produced usable output in 1.10.0 before its first
  release. The record separator was built as ``'…%{url_effective}' + "`n"`` inside
  an array literal, and PowerShell's comma binds tighter than `+`: the newline
  became an argument of its own, `-w` lost it, every record was glued to the
  next, and the greedy parser credited the whole line to the last address in
  it. The rest of the list had no result and was probed one process per address,
  which is where the twenty-minute runs came from. The format now carries a
  literal `\n` that curl expands itself, the argument list is built without a
  newline, and a line with two `?probe=` tags is refused instead of guessed.
- When the parallel pass returns fewer records than it was given, the script
  says `the parallel probe reported N of M addresses - at most six of the rest
  are retried one by one` and probes no more than six of the missing addresses
  singly, so a broken batch cannot turn into minutes of separate processes again.

### Changed

- Dead addresses are reported as one summary line instead of one line each.
- The Russian safety list names the antivirus and firewall, as the English one
  already did; the `.bat` explains a `fix-discord-media.ps1` taken by an
  antivirus; troubleshooting says when the HTTPS-interceptor line can appear
  and that a blocked WinDivert driver is only visible indirectly.
- A test guards that the entry point still sets `DISCORD_MEDIA_FIX_MENU` before
  it runs the script, so the VPN choice cannot vanish from a release unnoticed.

## [1.9.1] - 2026-11-25

### Added

- When a VPN carries the default route, the `.bat` now asks which way to go
  instead of only stopping: the classic run, or continuing with the VPN on.
  `-IgnoreVpn` answers the same question from a script or a shortcut, and
  `-NoPrompt` removes it. Nothing is asked when no tunnel carries the traffic.

### Changed

- The stop message no longer advertises `-IgnoreVpn` as a way to "try anyway".
  That hint was the reason people forced a run that could not work: inside a
  tunnel the pinned addresses are unreachable and zapret does not work either.
  The message now states the three honest options instead.
- A run that continues with the VPN on says what it measured: every probe went
  through the tunnel, so the report no longer blames the provider. When nothing
  answers in that mode, it says the tunnel is in the way (and that pins cannot
  work inside a tunnel), instead of one of the four provider verdicts.

## [1.9.0] - 2026-11-24

### Added

- When nothing answers, the script now says **what exactly is blocked** instead
  of one generic verdict. It probes ports `443`, `2053`, `2083`, `2087` and
  `2096` on the same addresses and reports one of four things: only port 443 is
  cut (a local redirect could still work), the addresses themselves are dropped
  (only a tunnel helps), the TCP connection opens but the TLS handshake is
  killed (blocked by name — no port and no address helps), or this machine
  refuses the connection itself (a local firewall or antivirus, not the
  provider).
- The certificate issuer of a working HTTPS site is checked. When an antivirus
  or proxy re-signs it with its own root, the script names that product, because
  HTTPS inspection alone can break the media hosts. It reads nothing from the
  antivirus: no logs, no settings, no exceptions — the certificate is proof
  enough.
- A rewritten `hosts` file is read back and verified. If a security product
  restores the old file right after the write, the script says so and exits
  with code 1 instead of reporting a success that did not happen. The same check
  runs after `-Remove`.
- A started config that never shows `winws.exe` now distinguishes the two
  reasons: the file was deleted (antivirus) or the file exists but no process
  starts (a block or a broken bundle).
- Without `curl.exe` the script no longer pins a known-good list blind: it says
  the addresses cannot be checked and leaves `hosts` unchanged with exit code 2.
  `-Force` still pins the list, and now says that the result is unverified.
- Tests: four verdict branches, the TLS interceptor hint, the unverified-write
  path, the no-curl stop and its `-Force` override, the deleted `winws.exe`
  message, and a static guard that the script never touches
  `Add-MpPreference`/`Set-MpPreference`/`ExclusionPath`.

### Changed

- The `Details:` line in the "no address answered" report now says "TCP 443
  does not connect" instead of "refused": the old wording claimed a refusal for
  timeouts and resets too, which sent people to the wrong diagnosis.
- The port check runs only in the failure path, is bounded to two addresses and
  shortens the second one to a single port, so a dead network adds about half a
  minute, not a minute.

## [1.8.1] - 2026-11-24

### Added

- The closing output now states that nothing stays running: no service, no
  scheduled task, no autostart. The script is a one-shot run, and after it
  returns nothing of it remains in memory or on the startup path.
- The synopsis and the README say the same up front, next to what the run
  changes on the machine.
- The test suite now fails if a persistence mechanism (`schtasks`,
  `Register-ScheduledTask`, `CurrentVersion\Run`, `Startup`, `New-Service`,
  background jobs, `WScript.Shell`) appears in any shipped file, so this
  guarantee cannot be lost silently later.
- The test suite also checks the closing note and derives the expected version
  from `$AppVersion`, then asserts that README and CHANGELOG name that version.

### Changed

- No behavior change: the same fixes, options and files. Only the reassurance
  and the tests around it are new.

## [1.8.0] - 2026-11-24

### Added

- `build-release.ps1` builds the release archive reproducibly (CRLF, fixed zip
  timestamps) together with `SHA256SUMS` and release notes taken from this
  changelog; the same commit built with the same Windows PowerShell gives the
  same bytes. It refuses a tag that does not match `$AppVersion`, and stops on a
  PowerShell syntax error or a stale README/CHANGELOG version.
- `.github/workflows/release.yml` publishes a pushed `v*` tag: it builds from
  the tagged commit with that script and attaches the archive and `SHA256SUMS`
  to the GitHub release, so a release cannot be published without its files.
- `tests/fix-discord-media.tests.ps1` — a test suite that drives the real script
  against temporary `hosts` files with the network, the Discord client and admin
  rights stubbed out: 48 checks over the pins-fine branch, restart reasons,
  `-Remove`, VPN stop, BOM and read-only `hosts`, idempotency, backups and dry
  runs. `.github/workflows/ci.yml` runs it with a build on every push to `main`
  and on pull requests.
- **`-RestartDiscord`** — restart the Discord client even when nothing changed.
  Useful when a client has been open for a long time and keeps stale CDN
  connections; a client that is not running is still never launched. It also
  restarts after `-Remove`, where before the flag was silently ignored.
- The client is now also restarted when the bypass was started or replaced
  during the run while Discord was already open. Before, that happened only
  after `hosts` was rewritten, so the config sweep could leave an open client
  on connections that predate the new bypass.

### Changed

- Release artifacts are no longer left as untracked files: `dist/` and the
  archive names are listed in `.gitignore`. The archive is built, never
  committed.
- The "pins are fine, hosts left as is" path now says out loud when Discord is
  running and will keep its old addresses until restarted, instead of a generic
  hint at the end. It names the running client and suggests `-RestartDiscord`
  (or a full close, including the tray icon).
- `-NoRestart` and `-RestartDiscord` together are rejected before anything is
  changed, with exit code `1`.

## [1.7.1] - 2026-11-23

### Changed

- **The project is now `discord-media-hosts-fix`** - the GitHub repository, the
  README title, the console banner and the release archive. The name now states
  what the fix actually is: reachable addresses for the Discord media hosts,
  pinned in `hosts`. The problem it repairs stays the same: the CDN is blocked by
  destination address, so only a different address gets through.
- The download link printed by the `.bat` files and every repository link in the
  README point at the new name; the archive is now
  `discord-media-hosts-fix.zip`. Old `github.com/TestSoulja/discord-media-fix`
  links keep working through GitHub's redirect - do not create a new repository
  under the old name, or the redirect stops.
- The remembered zapret config lives in
  `%LOCALAPPDATA%\discord-media-hosts-fix\last-config.txt`. The old file is not
  read, so the first run after the update picks a config again; no other effect.

### Not changed on purpose

- File names (`fix-discord-media.bat`, `fix-discord-media.ps1`,
  `remove-pins.bat`), every option and the hosts marker
  `# >>> discord-media-pin (auto) >>>` stay as they were. Existing shortcuts
  keep working, a block pinned by an older version is still recognised and
  removed, and nothing has to be reinstalled or re-pinned.

### Fixed

- README (EN/RU) still showed `v1.6.1` after the 1.7.0 release; it now shows the
  current version.

## [1.7.0] - 2026-11-23

### Changed

- **The zapret folder is no longer guessed.** The script uses the folder it
  lives in, and `-ZapretDir` for every other case. The extra candidates - the
  parent folder and `%USERPROFILE%\zapret`, `C:\zapret`, `D:\zapret`, `C:\dis`,
  `D:\dis` - are gone. On a machine with several zapret copies the old search
  could pick the wrong one and then never start the bypass: it reported
  `No config (.bat) found in the zapret folder` and continued without zapret,
  while the real bundle sat in another folder that was not in the list.
- The console now names the folder it looked in and says the two ways to fix
  it: copy the three files into the zapret bundle, or pass `-ZapretDir`.
- README (EN/RU) drops the "auto-detected in the usual places" wording and the
  three-step search order; it states the single rule and when `-ZapretDir` is
  required.

## [1.6.1] - 2026-11-23

### Changed

- License notice travels with the shipped copies: every file in the archive
  (`fix-discord-media.bat`, `fix-discord-media.ps1`, `remove-pins.bat`) now
  carries `License: MIT, Copyright (c) 2026 TestSoulja` in its header, as the
  MIT terms require for copies. Comments only - no behavior change, no fourth
  file in the archive.

## [1.6.0] - 2026-11-23

### Added

- **Every config is tried, not just the first five.** When the media hosts still
  do not answer, the sweep now goes through the whole zapret folder: the
  remembered config, `general.bat`, every other `general*`, then the rest. The
  winner is remembered, so the full sweep is paid only once.
- `-MaxConfigs N` bounds the sweep for people who would rather not wait; the
  default is all configs. `-Config` still pins exactly one.
- The console says how many configs are queued, and after an exhausted sweep
  says so honestly ("All 12 configs were tried") and changes the next-step hint
  to "update zapret to a newer build", since there is no untried config left.

### Changed

- README (EN/RU) documents the full sweep, the time it can take and
  `-MaxConfigs`, instead of promising "up to 5".

## [1.5.1] - 2026-11-23

### Changed

- The closing lines now offer the second way to start zapret: run this file
  every day and the bypass is checked each time - config switching and
  re-pinning happen on their own, at the cost of a slower start. The README
  (EN/RU) compares both options side by side instead of deciding for the user.
- That note is only text: the script's behaviour is unchanged.

## [1.5.0] - 2026-11-23

### Added

- **Control probe for `discord.com`** next to the media probe. Two failures that
  used to look identical are now separated: "Discord works through the bypass,
  only the media hosts are cut off" (block by name) and "Discord does not load
  through the bypass at all" (this config is not beating the DPI). The verdict
  and the `Details:` line name the real culprit.
- `dns` handling: when `discord.com` does not resolve, the control probe is
  ignored instead of producing a false conclusion.

## [1.4.0] - 2026-11-23

### Added

- **VPN / TUN check before anything is changed.** If the default route goes
  through a tunnel, the script stops with exit code `3`, leaves `hosts`
  untouched and explains that the pinned addresses are unreachable that way;
  `-IgnoreVpn` continues anyway. A tunnel adapter that is up but does not carry
  the default route only gets a note, so split tunneling stays usable.
- **Automatic config fallback.** When the started config does not get the media
  hosts through, the bypass is restarted with the next config (up to 5,
  `general.bat` first) and the config that worked is remembered.
- **Failure diagnosis** from a raw TCP 443 probe: "blocked by name" (TCP
  connects, TLS dies) is now clearly separated from "the addresses themselves
  are dropped" (TCP never connects), so the advice matches the real block.
- `-IgnoreVpn`.

### Changed

- No questions in the normal run: the config menu is gone by default. `-Prompt`
  brings it back, `-Config` pins one config and disables the switching.
- The bypass is restarted when it is running but media does not answer through
  it; a working bypass is still left alone unless `-RestartZapret` is passed.
- A zapret installed as a Windows service is never killed and replaced.
- Timeouts are longer (`8 s`, then a slow retry with `12 s`) and the first probe
  waits until WinDivert has attached.
- "No address answered" is no longer blamed on the whole Cloudflare range.
- Console messages are written in plain language. The technical fact (which
  check failed, on which address) moved to a gray `Details:` line instead of
  being the headline, so support reports keep the same information.

### Fixed

- False "no answer" for every address on throttled networks: the old 5 s
  timeout, no retry and probes fired before the bypass was filtering.
- Misleading advice in the failure path.

## [1.3.2] - 2026-11-23

### Changed

- The README now opens with a plain one-time-fix note: run it once, then keep
  starting zapret with `general.bat` (or the usual shortcut) and open Discord
  normally. It is not a Discord launcher and not an everyday step.
- The console says the same in its first line.

## [1.3.1] - 2026-11-23

### Fixed

- Corrected the everyday-use guidance: after the first run the pins persist in
  `hosts`, so it is enough to start zapret with `general.bat` (or the usual
  shortcut) and open Discord normally. The script is needed again only when
  images break, not on every boot.

### Changed

- The closing summary no longer tells users to replace their usual zapret
  launcher. It now explains that the pins survive reboots and that the file is
  a repair tool to re-run when media breaks.

## [1.3.0] - 2026-11-23

### Fixed

- Running the file a second time did not start the zapret bypass: a healthy
  address check exited before the bypass was brought up. The bypass is now
  started first, on every run, and the check only decides whether `hosts` needs
  to be rewritten.
- Comma-separated list arguments (`-Hosts a,b,c`) are split correctly when the
  script is started through the `.bat` with `-File`.

### Changed

- The console now says plainly that this file starts the zapret bypass and that
  Discord is opened separately, from its usual shortcut.
- When everything already works, the summary is explicit: the pins are fine,
  the bypass is up, Discord is ready — instead of a terse "nothing to do".

### Added

- `-Version` prints the script version without touching anything or asking for
  administrator rights.
- The version is shown in the console banner.

## [1.2.0] - 2026-11-23

### Changed

- The release archive contains only the three working files. `README.md` and
  `LICENSE` live in the repository only, so unpacking the archive into a zapret
  folder never asks about replacing documentation files.
- README quick start now states that the archive holds only the three files.

## [1.1.0] - 2026-11-23

### Added

- README: what to do every day (start zapret with this file, open Discord as
  usual) and a warning that the fix does not work while a VPN or TUN tunnel is
  on.
- A red "do not close the minimized zapret window" warning right after
  `winws.exe` starts and at the end of the run.
- The `.bat` refuses to run with a clear message and a download link when
  `fix-discord-media.ps1` is missing next to it.

## [1.0.0] - 2026-11-23

### Added

- Automatic discovery of the zapret folder and its configs.
- Interactive numbered config picker with the last choice remembered in
  `%LOCALAPPDATA%\discord-media-fix\last-config.txt`.
- Probing of Cloudflare addresses for the Discord media CDN and pinning the
  ones that answer into a marked `hosts` block.
- Discord restart after the pins change.
- `-Remove` / `remove-pins.bat` to undo, `-DryRun`, `-Force`, `-NoZapret`,
  `-NoRestart`, `-RestartZapret`, `-ShowConfigs`.

#Requires -Version 5.1
<#
  fix-discord-media.ps1

  Discord shows "Failed to load image": avatars, stickers, emoji and attachments
  do not load, while text and voice still work. On many networks the Discord
  media CDN is blocked by destination IP, and no DPI desync can help there -
  only a different destination address can.

  So this script does two things in one run, without asking anything:

    1. makes sure your zapret bypass is up AND working: starts a config through
       the bundle's own general*.bat when the bypass process (winws2 on zapret
       2.0.0, winws on older builds) is not running, and
       if the Discord media hosts still do not
       answer through it, stops that config and tries the next one until one
       gets through - every config found in the zapret folder, in a sensible
       order. When TCP 443 does not connect to the CDN at all, another config
       cannot help and the switching is skipped;
    2. pins the addresses that actually answer for the Discord media CDN into
       the Windows hosts file, inside a marked block, and restarts Discord when
       it has something new to pick up: rewritten addresses or a new bypass.
       Each host gets its own decision; cdn.discordapp.com is pinned only when
       it does not answer normally.

  Running the .bat is the whole interaction: elevation, config choice, the
  bypass restart and the Discord restart are automatic. If nothing works, the
  script says WHY and leaves hosts unchanged instead of pinning dead addresses.
  It also says what exactly is blocked: only port 443 (a local redirect could
  still help), the addresses themselves (only a tunnel helps), or the TLS
  handshake (blocked by name - no port and no address help). When a local
  antivirus or proxy re-signs HTTPS, it names that too.

  It is a one-shot fix: no service, no scheduled task, no autostart, nothing
  left running after it returns. Run it again only when you choose to.

  It works with any zapret bundle layout (bin\winws2.exe for zapret 2.0.0;
  bin\winws.exe or winws.exe in the root for older builds). The config is always
  started through the bundle's own general*.bat, so a new core name needs no
  change here; an unknown binary is named and the run falls back to hosts only.
  It only uses the folder it lives in - copy the three files into the zapret
  bundle, or pass -ZapretDir - and never edits the zapret config itself.

  Usage (double-click the .bat, it asks for administrator rights itself):
      fix-discord-media.bat                 apply the fix
      fix-discord-media.bat -Remove         undo
      fix-discord-media.bat -ShowConfigs    list your zapret configs
      fix-discord-media.bat -DryRun         show what would change

  When zapret is not running yet, the script starts the best config it found
  (the last one that worked, else general.bat) and switches to the next config
  only if media still does not answer. Nothing is asked. The config that
  actually worked is remembered in %LOCALAPPDATA%\discord-media-hosts-fix\last-config.txt.

  A running Discord keeps the addresses it resolved and its open connections
  until the process restarts - closing it to the tray is not a restart. That is
  why the client is restarted after a hosts rewrite or after the bypass was
  started or replaced while Discord was already open, and why an untouched
  client is reported instead of leaving the user guessing.

  Options:
      -Remove          delete the pin block and exit
      -NoRestart       do not restart the Discord client (old name of -NoRestartDiscord)
      -NoRestartDiscord do not restart the Discord client
      -NoLaunch        do not start, stop or replace zapret; hosts only
      -RestartDiscord  restart the Discord client even when nothing changed,
                       and after -Remove
                       (a closed client is not launched, only a running one)
      -DryRun          print the result, change nothing
      -Force           re-probe and re-pin even if everything already works
      -NoZapret        do not touch zapret, only pin hosts
      -IgnoreVpn       continue even when a VPN carries the default route -
                       the same as answering 2 to the VPN question. The run then
                       says everything was measured through the tunnel.
      -ZapretDir PATH  zapret folder (default: the folder of this script)
      -Config NAME     use only this config, no automatic switching,
                       e.g. "general (ALT11).bat"
      -MaxConfigs N    stop the automatic sweep after N configs
                       (default: try every config in the folder)
      -RestartZapret   restart the bypass even when it already answers
                       (by default a working bypass is left alone)
      -Prompt          show the config menu instead of choosing automatically
      -NoPrompt        never ask anything: no config menu, no VPN question
      -ShowConfigs     list the configs found in the zapret folder and exit
      -HostsFile PATH  alternate hosts file (for testing)
      -Hosts NAME...   hostnames to pin (default: the three Discord media hosts)
      -ExtraIPs IP...  extra candidate addresses to probe first
      -Version         print the script version and exit

  Versioning: Semantic Versioning (MAJOR.MINOR.PATCH). The version is defined
  once below in $AppVersion, the tag is v<version>, and every change is written
  down in CHANGELOG.md. When releasing: bump $AppVersion, add a CHANGELOG entry,
  commit, tag v<version> and push the tag - build-release.ps1 runs in CI, builds
  discord-media-hosts-fix.zip and attaches it with SHA256SUMS to the release.

  License: MIT, Copyright (c) 2026 TestSoulja. See LICENSE in the repository.
#>
[CmdletBinding()]
param(
    [switch]$Remove,
    [switch]$NoRestart,
    [switch]$NoLaunch,
    [switch]$NoRestartDiscord,
    [switch]$RestartDiscord,
    [switch]$DryRun,
    [switch]$Force,
    [switch]$NoZapret,
    [switch]$IgnoreVpn,
    [switch]$ShowConfigs,
    [switch]$RestartZapret,
    [switch]$NoPrompt,
    [switch]$Prompt,
    [switch]$Version,
    [string]$ZapretDir = '',
    [string]$Config = '',
    [int]$MaxConfigs = 0,
    [string]$HostsFile = (Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'),
    [string[]]$Hosts = @(
        'media.discordapp.net',
        'images-ext-1.discordapp.net',
        'images-ext-2.discordapp.net',
        'cdn.discordapp.com'
    ),
    [string[]]$ExtraIPs = @()
)

# Console output is plain lines only: no carriage returns, no ANSI, no spinner.
# That keeps redirected logs and the test harness byte-stable. The title is a
# best effort: with redirected output there is no window, and that must never
# break a run.
function Set-WindowTitle {
    param([string]$Text)
    try {
        if ($Host -and $Host.UI -and $Host.UI.RawUI) { $Host.UI.RawUI.WindowTitle = $Text }
    }
    catch { }
}

function Write-Step {
    param([string]$Text, [string]$Color = 'Gray')
    Write-Host $Text -ForegroundColor $Color
}

# The final line of every run. A person who only sees the tail of the window
# still learns whether the work finished, and the title says the same.
function Write-Finish {
    param([string]$Text, [string]$Color = 'Green', [string]$Title = 'done')
    Write-Step ''
    Write-Step $Text $Color
    Set-WindowTitle ("Discord media fix - {0}" -f $Title)
}

# Strict dotted-quad IPv4 validation. -ExtraIPs, pin parsing and pin sorting
# all go through this so an IPv6 literal or a typo can never reach [version]
# or the pin block.
function Test-IPv4Address {
    param([string]$Value)
    if ([string]::IsNullOrWhiteSpace($Value)) { return $false }
    $parts = $Value.Split('.')
    if ($parts.Count -ne 4) { return $false }
    foreach ($part in $parts) {
        if ($part -notmatch '^\d{1,3}$') { return $false }
        if ([int]$part -gt 255) { return $false }
    }
    return $true
}

function Get-IPv4SortKey {
    param([string]$Value)
    $parts = $Value.Split('.')
    return ([int64]$parts[0] * 16777216) + ([int64]$parts[1] * 65536) +
        ([int64]$parts[2] * 256) + [int64]$parts[3]
}

# Same numeric order as the old [version] sort for valid IPv4, but a non-IPv4
# string is dropped instead of throwing. The pin block only ever gets IPv4.
function Sort-IPv4Addresses {
    param([string[]]$Addresses)
    $valid = @($Addresses | Where-Object { Test-IPv4Address ([string]$_) })
    return @($valid | Sort-Object { Get-IPv4SortKey ([string]$_) })
}

# Single source of truth for the version. Keep in sync with CHANGELOG.md.
$AppVersion = '1.12.0'

$ErrorActionPreference = 'Stop'

# -NoRestart is the old spelling of -NoRestartDiscord. -NoLaunch is separate:
# it forbids starting or restarting zapret, not touching the Discord client.
if ($NoRestartDiscord) { $NoRestart = $true }

if ($Version) {
    "fix-discord-media $AppVersion"
    Write-Finish 'Done - you can close this window.' 'Green' 'done'
    return
}

# When the script is started with -File (which is what the .bat does), PowerShell
# passes list arguments as one literal string: -Hosts a,b,c arrives as "a,b,c".
# Split and trim so both forms work.
$Hosts = @($Hosts | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$ExtraIPs = @($ExtraIPs | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$invalidExtraIPs = @($ExtraIPs | Where-Object { -not (Test-IPv4Address $_) } | Select-Object -Unique)
if ($invalidExtraIPs.Count -gt 0) {
    Write-Step ''
    Write-Step ("-ExtraIPs accepts IPv4 addresses only. Rejected: {0}" -f ($invalidExtraIPs -join ', ')) 'Red'
    Write-Step 'Use dotted-quad IPv4 addresses, for example: -ExtraIPs 162.159.141.232' 'Yellow'
    Write-Finish 'Stopped - nothing was changed.' 'Yellow' 'stopped'
    exit 1
}
$ExtraIPs = @($ExtraIPs | Where-Object { Test-IPv4Address $_ })

if (-not $Hosts -or $Hosts.Count -eq 0) {
    $Hosts = @('media.discordapp.net', 'images-ext-1.discordapp.net', 'images-ext-2.discordapp.net', 'cdn.discordapp.com')
}

$pinStart = '# >>> discord-media-pin (auto) >>>'
$pinEnd   = '# <<< discord-media-pin (auto) <<<'

# Adapter names/descriptions that mean "this is a tunnel, not the ISP link".
$vpnPattern = '(?i)vpn|wireguard|wintun|tap-|tap windows|openvpn|nordlynx|amnezia|outline|happ|tailscale|zerotier|globalprotect|anyconnect|wan miniport|sstp|pptp|l2tp|warp|sing-box|clash|tun2socks|nekoray|v2ray|xray'


$scriptDir    = Split-Path -Parent $MyInvocation.MyCommand.Path
$systemHosts  = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
$isSystemFile = ([IO.Path]::GetFullPath($HostsFile) -eq [IO.Path]::GetFullPath($systemHosts))
$curlPath     = Join-Path $env:SystemRoot 'System32\curl.exe'

# A real double-click goes through the .bat, which sets this variable: only then
# does the VPN choice appear. Tests, scripts and -NoPrompt never see a question
# they could not answer.
$menuEnabled     = ($env:DISCORD_MEDIA_FIX_MENU -eq '1') -and -not $NoPrompt
$continueWithVpn = $false

# Cloudflare anycast addresses that serve the Discord CDN. The first ones are
# known to answer even without a bypass; the rest of the range is scanned as a
# fallback. Addresses that do not answer are never written.
$preferred = @(
    '162.159.141.232',
    '162.159.131.233',
    '162.159.132.233',
    '162.159.133.233',
    '162.159.138.232',
    '162.159.137.232',
    '162.159.135.232',
    '162.159.128.233',
    '162.159.136.232',
    '162.159.129.233'
)

# Old curl builds (no --parallel) and a broken parallel batch probe one address
# at a time. The queue is bounded so a wide range cannot take five minutes: the
# first pass probes at most 20 addresses at 6 s, the retry at most 4 at 12 s.
# ExtraIPs, preferred and resolver addresses sit at the front and are always
# kept inside that queue; a longer list raises the cap to its length.
$sequentialFirstPassLimit = 20
$sequentialRetryLimit = 4

# Ports Cloudflare serves the same hostname on. Discord always uses 443; the
# others exist only to tell "the port is cut" from "the address is dropped".
$altPorts = @(2053, 2083, 2087, 2096)

# Vendors that re-sign HTTPS with their own root certificate to inspect it. A
# public CA is never named after security software, so a match is proof.
$tlsInterceptors = '(?i)kaspersky|eset|avast|avg|bitdefender|dr\.?web|avira|comodo|sophos|trend ?micro|zscaler|fortinet|palo ?alto|cisco|netskope|blue ?coat|mcafee|g ?data|emsisoft|adguard|qihoo'

# How long a started config gets to show the bypass process before the start
# counts as failed. Tests shorten it; 30 s is what a real machine needs with
# antivirus.
$bypassStartWaitSec = 40

function Test-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# The one place that knows what a zapret bypass binary is called. zapret 2.0.0
# (zapret2) ships bin\winws2.exe and runs as winws2; older bundles ship
# bin\winws.exe or winws.exe in the root and run as winws. Every lookup, process
# check, service check and message goes through these two functions.
function Get-ZapretBinaryInfo {
    return [pscustomobject]@{
        ExeNames     = @('bin\winws2.exe', 'winws2.exe', 'bin\winws.exe', 'winws.exe')
        ProcessNames = @('winws2', 'winws')
    }
}

function Get-ZapretExePath {
    param([string]$Dir)

    if (-not $Dir) { return '' }
    foreach ($name in (Get-ZapretBinaryInfo).ExeNames) {
        $path = Join-Path $Dir $name
        if (Test-Path -LiteralPath $path) { return $path }
    }
    return ''
}

function Get-ZapretRunningProcess {
    $names = (Get-ZapretBinaryInfo).ProcessNames
    return @(Get-Process -Name $names -ErrorAction SilentlyContinue)
}

function Test-Winws {
    return [bool](@(Get-ZapretRunningProcess).Count)
}

# Raw TCP connect, no SNI and no TLS: answers "is this address readable at all".
# Uses .NET directly so it works on any PowerShell 5.1 and never hangs.
function Test-TcpPort {
    param([string]$Address, [int]$Port = 443, [int]$TimeoutMs = 6000)

    $client = New-Object Net.Sockets.TcpClient
    try {
        $task = $client.ConnectAsync($Address, $Port)
        if (-not $task.Wait($TimeoutMs)) { return $false }
        return [bool]$client.Connected
    }
    catch { return $false }
    finally { try { $client.Close() } catch { } }
}

# True when a running bypass process belongs to a Windows service. Such a bypass
# is managed by the service manager, so the script must not kill and replace it.
# Both winws2 (zapret 2.0.0) and winws (older bundles) are checked.
function Test-ZapretService {
    try {
        $pids = @(Get-ZapretRunningProcess | Select-Object -ExpandProperty Id)
        if ($pids.Count -eq 0) { return $false }
        $svc = Get-CimInstance Win32_Service -ErrorAction SilentlyContinue |
            Where-Object { $pids -contains [int]$_.ProcessId }
        return [bool]$svc
    }
    catch { return $false }
}

# Tunnels that are up right now, by name or by driver description.
function Get-VpnAdapters {
    try {
        return @(Get-NetAdapter -ErrorAction Stop | Where-Object {
            $_.Status -eq 'Up' -and
            ($_.Name -match $vpnPattern -or $_.InterfaceDescription -match $vpnPattern)
        })
    }
    catch { return @() }
}

# The adapter that actually carries the default route. If it is a tunnel, every
# outbound connection goes through the VPN - pinned addresses included.
function Get-VpnDefaultRoute {
    try {
        $routes = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop |
            Sort-Object RouteMetric)
        foreach ($route in $routes) {
            $adapter = Get-NetAdapter -InterfaceIndex $route.InterfaceIndex -ErrorAction SilentlyContinue
            if (-not $adapter) { continue }
            if ($adapter.Name -match $vpnPattern -or $adapter.InterfaceDescription -match $vpnPattern) {
                return $adapter
            }
        }
    }
    catch { }
    return $null
}

function Stop-Winws {
    Get-ZapretRunningProcess |
        Stop-Process -Force -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt 20 -and (Test-Winws); $i++) { Start-Sleep -Milliseconds 250 }
}

# Starts a zapret config and waits until the bypass process is there and had a
# moment to attach WinDivert, otherwise the very first probe would run before
# filtering.
function Start-ZapretConfig {
    param([string]$Path)

    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $false }

    Stop-Winws
    Write-Step ("Starting the bypass: {0}" -f (Split-Path -Leaf $Path)) 'Gray'
    Write-Step ("Waiting for the bypass process - up to {0} s." -f $bypassStartWaitSec) 'Gray'
    Start-Process -FilePath $Path -WorkingDirectory (Split-Path -Parent $Path) | Out-Null

    $deadline = (Get-Date).AddSeconds($bypassStartWaitSec)
    while ((Get-Date) -lt $deadline -and -not (Test-Winws)) {
        Start-Sleep -Milliseconds 400
    }
    if (-not (Test-Winws)) {
        Write-Step ("The bypass process (winws.exe or winws2.exe) did not appear within {0} s." -f $bypassStartWaitSec) 'Yellow'
        # A missing file and a file that never starts look the same in the process
        # list but need different advice: one is an antivirus, the other a block
        # or a broken bundle.
        $folder = Split-Path -Parent $Path
        $exe = Get-ZapretExePath -Dir $folder
        if (-not $exe) {
            Write-Step 'The file itself is gone - something deleted it, usually an antivirus.' 'Yellow'
            Write-Step 'Restore the zapret bundle, or allow its folder in the antivirus.' 'Yellow'
        }
        else {
            Write-Step 'The file is there, but no process started - a security product may block it.' 'Yellow'
            Write-Step 'Check the antivirus log, or allow the zapret folder, then run this again.' 'Yellow'
        }
        return $false
    }
    Start-Sleep -Seconds 3
    return $true
}

function Test-ZapretFolder {
    param([string]$Dir)
    if (-not $Dir -or -not (Test-Path -LiteralPath $Dir)) { return $false }
    # A known binary or service.bat is enough, and so is a folder that only looks
    # like a bundle. The script starts the bundle's own .bat, so it does not need
    # to know the executable name to accept the folder.
    return [bool](Get-ZapretExePath -Dir $Dir) -or
           (Test-Path -LiteralPath (Join-Path $Dir 'service.bat')) -or
           (Test-ZapretLikeFolder -Dir $Dir)
}

# A folder that is clearly a zapret bundle even when its binary is not one this
# script knows: bin\, lists\ or general*.bat. Used only to explain what was found
# instead of claiming "this is not zapret".
function Test-ZapretLikeFolder {
    param([string]$Dir)
    if (-not $Dir -or -not (Test-Path -LiteralPath $Dir)) { return $false }
    if (Test-Path -LiteralPath (Join-Path $Dir 'bin')) { return $true }
    if (Test-Path -LiteralPath (Join-Path $Dir 'lists')) { return $true }
    if (@(Get-ChildItem -LiteralPath $Dir -Filter 'general*.bat' -File -ErrorAction SilentlyContinue).Count -gt 0) {
        return $true
    }
    return $false
}

# The executable a bundle actually has, to name it in the hosts-only message.
# Prefers a winws* file so an unrelated helper .exe does not hide the point.
function Get-ZapretUnsupportedExe {
    param([string]$Dir)

    $found = New-Object System.Collections.Generic.List[string]
    foreach ($sub in @('bin', '.')) {
        $folder = $Dir
        if ($sub -ne '.') { $folder = Join-Path $Dir $sub }
        if (-not (Test-Path -LiteralPath $folder)) { continue }
        foreach ($file in @(Get-ChildItem -LiteralPath $folder -Filter '*.exe' -File -ErrorAction SilentlyContinue)) {
            if ($sub -eq '.') { $found.Add($file.Name) }
            else { $found.Add("$sub\$($file.Name)") }
        }
    }
    $winws = @($found | Where-Object { $_ -match '(?i)winws' })
    if ($winws.Count -gt 0) { return $winws[0] }
    if ($found.Count -gt 0) { return $found[0] }
    return ''
}

# The zapret folder is never guessed: it is the folder this script lives in,
# or exactly what -ZapretDir points at. On a machine with several zapret copies
# a wider search could pick the wrong one, which is why nothing else is scanned.
function Find-ZapretDir {
    param([string]$Path)

    if (-not $Path) { $Path = $scriptDir }
    if ($Path -and (Test-ZapretFolder -Dir $Path)) { return (Resolve-Path -LiteralPath $Path).Path }
    return ''
}

function Get-ZapretConfigs {
    param([string]$Dir)

    if (-not $Dir) { return @() }
    $skip = '(?i)^(service|install|uninstall|remove|stop|remove_service|update|check)'
    return @(
        Get-ChildItem -LiteralPath $Dir -Filter '*.bat' -File -ErrorAction SilentlyContinue |
            Where-Object {
                $_.Name -notmatch $skip -and
                $_.Name -notmatch '(?i)vpn-guard|discord-media|start-discord'
            } |
            Sort-Object Name
    )
}

function Resolve-ZapretConfig {
    param([string]$Dir, [string]$Name)

    if ($Name) {
        if (Test-Path -LiteralPath $Name) { return (Resolve-Path -LiteralPath $Name).Path }
        $inDir = Join-Path $Dir $Name
        if (Test-Path -LiteralPath $inDir) { return (Resolve-Path -LiteralPath $inDir).Path }
        return ''
    }

    $configs = Get-ZapretConfigs -Dir $Dir
    if ($configs.Count -eq 0) { return '' }

    # general.bat is the safest default; alternative variants are used when it
    # is not there.
    $exact = $configs | Where-Object { $_.Name -ieq 'general.bat' } | Select-Object -First 1
    if ($exact) { return $exact.FullName }

    $general = $configs | Where-Object { $_.Name -match '(?i)general' } | Select-Object -First 1
    if ($general) { return $general.FullName }

    return $configs[0].FullName
}

function Get-SettingsFile {
    $base = $env:LOCALAPPDATA
    if (-not $base) { $base = $scriptDir }
    return (Join-Path (Join-Path $base 'discord-media-hosts-fix') 'last-config.txt')
}

function Get-LastChoice {
    try {
        $file = Get-SettingsFile
        if (Test-Path -LiteralPath $file) { return ([IO.File]::ReadAllText($file)).Trim() }
    }
    catch { }
    return ''
}

function Save-Choice {
    param([string]$Name)

    if (-not $Name) { return }
    try {
        $file = Get-SettingsFile
        $dir = Split-Path -Parent $file
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        [IO.File]::WriteAllText($file, $Name, [Text.Encoding]::Default)
    }
    catch { }
}

function Show-ConfigList {
    param([object[]]$Configs, [string]$Default)

    for ($i = 0; $i -lt $Configs.Count; $i++) {
        $mark = ''
        if ($Default -and $Configs[$i].FullName -ieq $Default) { $mark = '   <- default' }
        Write-Step ("  [{0}] {1}{2}" -f ($i + 1), $Configs[$i].Name, $mark) 'Gray'
    }
}

# Interactive picker. Returns a full path, '' when there is nothing to pick,
# or $null when the user cancels.
function Select-ZapretConfig {
    param([object[]]$Configs, [string]$Default)

    if (-not $Configs -or $Configs.Count -eq 0) { return '' }
    if ($Configs.Count -eq 1) { return $Configs[0].FullName }

    Write-Step ''
    Write-Step 'Configs found:' 'Gray'
    Show-ConfigList -Configs $Configs -Default $Default
    Write-Step ''
    Write-Step 'Which zapret config should be started?' 'Gray'
    Write-Step 'Enter = the default, q = cancel' 'DarkGray'

    while ($true) {
        $answer = Read-Host '  Number'
        if ($null -eq $answer) { return $null }
        $answer = $answer.Trim()
        if ($answer -match '^(q|quit|exit)$') { return $null }
        if ($answer -eq '') { return $Default }
        $n = 0
        if ([int]::TryParse($answer, [ref]$n) -and $n -ge 1 -and $n -le $Configs.Count) {
            return $Configs[$n - 1].FullName
        }
        Write-Step '  Type a number from the list.' 'Yellow'
    }
}

function Get-HostsText {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return @{ Text = ''; Kind = 'Default' }
    }

    $bytes = [IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        return @{ Text = [Text.Encoding]::UTF8.GetString($bytes, 3, $bytes.Length - 3); Kind = 'UTF8BOM' }
    }
    return @{ Text = [Text.Encoding]::Default.GetString($bytes); Kind = 'Default' }
}

function Remove-OldBackups {
    param([string]$Path)
    Get-ChildItem -Path ("{0}.bak-*" -f $Path) -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        Select-Object -Skip 5 |
        Remove-Item -Force -ErrorAction SilentlyContinue
}

function Save-HostsText {
    param([string]$Path, [string]$Text, [string]$Kind)

    $item = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
    $wasReadOnly = $false
    if ($item -and $item.IsReadOnly) {
        $wasReadOnly = $true
        Set-ItemProperty -LiteralPath $Path -Name IsReadOnly -Value $false
    }

    $backup = "{0}.bak-{1}" -f $Path, (Get-Date -Format 'yyyyMMdd-HHmmss')
    Copy-Item -LiteralPath $Path -Destination $backup -Force

    if ($Kind -eq 'UTF8BOM') {
        [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding($true)))
    }
    else {
        [IO.File]::WriteAllText($Path, $Text, [Text.Encoding]::Default)
    }

    if ($wasReadOnly) {
        Set-ItemProperty -LiteralPath $Path -Name IsReadOnly -Value $true
    }

    Remove-OldBackups -Path $Path
    return $backup
}

# Drops our marked block, if present, and keeps everything else in the file.
function Get-TextWithoutPin {
    param([string]$Text)

    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $pattern = '(?msi)^[ \t]*' + [regex]::Escape($pinStart) + '.*?^[ \t]*' + [regex]::Escape($pinEnd) + '[^\r\n]*\r?\n?'
    return [regex]::Replace($Text, $pattern, '')
}

# The one place that talks to curl. Every call site goes through it, so the test
# suite can stand in for the network without touching the invocation code.
function Invoke-CurlRaw {
    param([string[]]$CurlArgs)

    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        return @(& $curlPath @CurlArgs 2>$null | ForEach-Object { [string]$_ })
    }
    finally {
        $ErrorActionPreference = $saved
    }
}

# curl 7.66+ can run a whole list of transfers in one process. Windows 10 1803-
# 1909 ship older builds, so the answer decides how the sweep probes, not
# whether it works.
function Test-CurlParallel {
    if (-not (Test-Path -LiteralPath $curlPath)) { return $false }
    $line = ''
    $lines = @(Invoke-CurlRaw -CurlArgs @('--version'))
    if ($lines.Count -gt 0) { $line = $lines[0] }
    if ($line -notmatch 'curl\s+(\d+)\.(\d+)') { return $false }
    $major = [int]$Matches[1]
    $minor = [int]$Matches[2]
    return ($major -gt 7 -or ($major -eq 7 -and $minor -ge 66))
}

# Probes many addresses in one curl process and returns @{ ip = state } where
# state is ok / tls / odd / dead. Each request is tagged with ?probe=<ip>, so a
# transfer that never connected can still be attributed: curl's write-out prints
# the URL it belongs to. No exit code is read - with several transfers it belongs
# to the last one only, and the times carry the same information.
function Get-ProbeBatch {
    param(
        [string[]]$Addresses,
        [string]$HostName = 'media.discordapp.net',
        [int]$Port = 443,
        [int]$TimeoutSec = 6,
        [int]$MaxParallel = 8
    )

    $states = @{}
    if (-not $Addresses -or $Addresses.Count -eq 0) { return $states }
    if (-not (Test-CurlParallel)) { return $states }

    # The record separator is a literal \n, which curl expands itself. A real
    # newline must never be built into argv: '@(..., 'x' + "`n")' is the array
    # plus a string, so the newline becomes its own argument and -w loses it.
    $format = '%{http_code} %{time_connect} %{time_appconnect} %{url_effective}\n'
    $curlArgs = New-Object System.Collections.Generic.List[string]
    foreach ($part in @('-s', '--parallel', '--parallel-max', "$MaxParallel", '-m', "$TimeoutSec", '-w', $format)) {
        $curlArgs.Add($part)
    }
    foreach ($ip in $Addresses) {
        $curlArgs.Add('-o')
        $curlArgs.Add('NUL')
        $curlArgs.Add('--resolve')
        $curlArgs.Add("${HostName}:${Port}:$ip")
        $curlArgs.Add(("https://{0}:{1}/?probe={2}" -f $HostName, $Port, $ip))
    }

    foreach ($line in @(Invoke-CurlRaw -CurlArgs $curlArgs.ToArray())) {
        # http_code connect_time appconnect_time url
        # Exactly one tag per line or the line is dropped: a glued pair of records
        # would otherwise be credited to the last address in it - a wrong answer
        # is worse than a missing one.
        if (([regex]::Matches($line, '\?probe=')).Count -ne 1) { continue }
        if ($line -notmatch '^(\d{3}) (\d+\.?\d*) (\d+\.?\d*) \S*\?probe=([0-9.]+)$') { continue }
        $code = $Matches[1]
        $connect = [double]$Matches[2]
        $appconnect = [double]$Matches[3]
        $ip = $Matches[4]

        if ($connect -le 0) { $states[$ip] = 'dead' }
        elseif ($appconnect -le 0) { $states[$ip] = 'tls' }
        elseif ($code -match '^[1-5]\d\d$') { $states[$ip] = 'ok' }
        else { $states[$ip] = 'odd' }
    }
    return $states
}

# One HTTPS request that keeps the reason it failed. curl's exit code is the only
# thing that separates "nobody listens" (7) from "the connection is dropped" (28)
# from "TCP is fine, TLS is killed" (35/56) - and to the person reading the
# verdict those three are completely different problems.
function Get-HttpsProbe {
    param(
        [string]$ResolveTo = '',
        [string]$HostName = 'media.discordapp.net',
        [int]$Port = 443,
        [int]$TimeoutSec = 8,
        [string]$Path = '/'
    )

    if (-not (Test-Path -LiteralPath $curlPath)) { return @{ State = 'nocurl'; Http = ''; Exit = -1 } }

    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $curlArgs = @('-s', '-o', 'NUL', '-m', "$TimeoutSec", '-w', '%{http_code}')
        if ($ResolveTo) { $curlArgs += @('--resolve', "${HostName}:${Port}:$ResolveTo") }
        $curlArgs += ("https://{0}:{1}{2}" -f $HostName, $Port, $Path)

        $lines = @(Invoke-CurlRaw -CurlArgs $curlArgs)
        $exit = $LASTEXITCODE
        $code = ''
        if ($lines.Count -gt 0) { $code = $lines[-1] }

        if ($exit -eq 0) {
            if ($code -match '^[1-5]\d\d$') { return @{ State = 'ok'; Http = $code; Exit = 0 } }
            return @{ State = 'odd'; Http = $code; Exit = 0 }
        }
        if ($exit -eq 5 -or $exit -eq 6) { return @{ State = 'dns'; Http = $code; Exit = $exit } }
        if ($exit -eq 7) { return @{ State = 'refused'; Http = $code; Exit = 7 } }
        if ($exit -eq 28) { return @{ State = 'timeout'; Http = $code; Exit = 28 } }
        if (@(35, 51, 53, 54, 56, 58, 59, 60, 64, 66, 77, 80, 82, 83, 90, 91) -contains $exit) {
            return @{ State = 'tls'; Http = $code; Exit = $exit }
        }
        return @{ State = 'error'; Http = $code; Exit = $exit }
    }
    catch {
        return @{ State = 'error'; Http = ''; Exit = -1 }
    }
    finally {
        $ErrorActionPreference = $saved
    }
}

# The one rule for "this node serves the name": on the missing-attachment path
# an HTTP 2xx, 3xx or 4xx answer other than 403/421 means the CDN node knows the
# host. 403/421 is a refusal, 5xx is a server failure, and anything else
# (timeout, TLS failure, no HTTP code) is no answer.
function Get-PostWriteFailure {
    param($Probe)

    if ($null -eq $Probe -or [string]$Probe.State -ne 'ok') { return 'no answer' }
    $code = [string]$Probe.Http
    if (@('403', '421') -contains $code) { return "refused this host (HTTP $code)" }
    if ($code -match '^5\d\d$') { return "server error (HTTP $code)" }
    if ($code -match '^[234]\d\d$') { return '' }
    return 'no answer'
}

# Boolean view of the same request: ok / dead / nocurl, for the callers that only
# care whether the address answers at all. The timeout is generous on purpose:
# a throttled line needs more than 5 s.
function Test-MediaEndpoint {
    param(
        [string]$ResolveTo = '',
        [string]$HostName = 'media.discordapp.net',
        [int]$TimeoutSec = 8
    )

    $probe = Get-HttpsProbe -ResolveTo $ResolveTo -HostName $HostName -TimeoutSec $TimeoutSec
    if ($probe.State -eq 'ok') { return 'ok' }
    if ($probe.State -eq 'nocurl') { return 'nocurl' }
    return 'dead'
}

# True as soon as one of the addresses answers for the Discord media host.
# A single dead address means nothing - only "every seed dead" does.
function Test-MediaAlive {
    param(
        [string[]]$Addresses,
        [string]$HostName = 'media.discordapp.net',
        [int]$Attempts = 1,
        [int]$TimeoutSec = 5
    )

    if (-not $Addresses -or $Addresses.Count -eq 0) { return $false }
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        foreach ($ip in $Addresses) {
            Write-Step ("  checking {0} (up to {1} s)" -f $ip, $TimeoutSec) 'Gray'
            if ((Test-MediaEndpoint -ResolveTo $ip -HostName $HostName -TimeoutSec $TimeoutSec) -eq 'ok') {
                return $true
            }
        }
        if ($attempt -lt $Attempts) { Start-Sleep -Seconds 2 }
    }
    return $false
}

# Addresses the resolver hands out right now. Usually they are the dead set that
# made the person run this at all, but "usually" is not "always": on a network
# where the pins rotated, the fresh answer holds a working address that the
# hardcoded range does not.
function Get-DnsAddresses {
    param(
        [string[]]$Names = @('media.discordapp.net'),
        [int]$Max = 12,
        # Ask DNS itself, ignoring the hosts file. Without this switch the answer
        # includes pins written by an earlier run, which would make a second run
        # "prove" its own pins instead of the real A records.
        [switch]$DnsOnly
    )

    $found = New-Object System.Collections.Generic.List[string]
    $dnsCmd = $null
    if ($DnsOnly) { $dnsCmd = Get-Command Resolve-DnsName -ErrorAction SilentlyContinue }

    foreach ($name in $Names) {
        if ($dnsCmd) {
            try {
                $answers = @(Resolve-DnsName -Name $name -Type A -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop)
                foreach ($answer in $answers) {
                    if ([string]$answer.Type -ne 'A') { continue }
                    $ip = [string]$answer.IPAddress
                    if (-not $ip) { continue }
                    if (-not $found.Contains($ip) -and $found.Count -lt $Max) { $found.Add($ip) }
                }
                # A successful query answers the question even when it is empty.
                continue
            }
            catch {
                # Fall through to the .NET resolver: an answer that may include
                # hosts is still better than no evidence at all.
            }
        }

        try {
            foreach ($answer in [System.Net.Dns]::GetHostAddresses($name)) {
                if ($answer.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { continue }
                $ip = $answer.IPAddressToString
                if (-not $found.Contains($ip) -and $found.Count -lt $Max) { $found.Add($ip) }
            }
        }
        catch {
            # No resolver answer is not an error: the range below still stands.
        }
    }
    return @($found)
}

# Why did one address fail? The exit code is the only thing that separates
# "nobody listens" from "the connection is dropped" from "TLS is killed", and
# those are different problems for the person reading the log. The reason is
# always spelled out - a bare "does not answer" hides the diagnosis.
function Get-AddressProbe {
    param(
        [string]$Ip,
        [string]$HostName = 'media.discordapp.net',
        [int]$ConnectTimeoutSec = 3,
        [int]$MaxTimeSec = 4
    )

    if (-not (Test-Path -LiteralPath $curlPath)) {
        return [pscustomobject]@{
            Ip = $Ip; State = 'nocurl'; Ok = $false; Http = ''; Time = 0
            Exit = -1; Reason = 'curl.exe not found'
        }
    }

    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $curlArgs = @(
            '-s', '-o', 'NUL',
            '--connect-timeout', "$ConnectTimeoutSec",
            '-m', "$MaxTimeSec",
            '--resolve', "${HostName}:443:$Ip",
            '-w', '%{http_code} %{time_total} %{time_connect} %{time_appconnect}',
            "https://$HostName/"
        )
        $lines = @(Invoke-CurlRaw -CurlArgs $curlArgs)
        $exit = $LASTEXITCODE

        $code = ''
        $time = 0.0
        $connect = 0.0
        $appconnect = 0.0
        if ($lines.Count -gt 0) {
            $line = [string]$lines[-1]
            if ($line -match '^(\d{3})\s+(\d+(?:\.\d+)?)\s+(\d+(?:\.\d+)?)\s+(\d+(?:\.\d+)?)$') {
                $code = $Matches[1]
                $time = [double]$Matches[2]
                $connect = [double]$Matches[3]
                $appconnect = [double]$Matches[4]
            }
            elseif ($line -match '^(\d{3})$') {
                # A caller that only asked for the code still gives a verdict.
                $code = $Matches[1]
            }
        }

        $reason = 'curl exit ' + $exit
        if ($exit -eq 0) {
            if ($code -match '^[1-5]\d\d$') { $reason = "HTTP $code" }
            else { $reason = 'no HTTP code' }
        }
        elseif ($exit -eq 5 -or $exit -eq 6) { $reason = 'DNS' }
        elseif ($exit -eq 7) { $reason = 'refused' }
        elseif ($exit -eq 28) {
            if ($connect -le 0) { $reason = 'timeout (connect)' }
            else { $reason = 'timeout' }
        }
        elseif (@(35, 51, 53, 54, 58, 59, 60, 64, 66, 77, 80, 82, 83, 90, 91) -contains $exit) {
            $reason = 'TLS'
        }
        elseif ($exit -eq 56) { $reason = 'reset' }
        elseif ($exit -eq 52) { $reason = 'empty reply' }
        elseif ($exit -eq 55) { $reason = 'send failed' }

        $ok = [bool]($exit -eq 0 -and $code -match '^[1-5]\d\d$')
        return [pscustomobject]@{
            Ip = $Ip
            State = $(if ($ok) { 'ok' } else { 'fail' })
            Ok = $ok
            Http = $code
            Time = $time
            ConnectTime = $connect
            Exit = $exit
            Reason = $reason
        }
    }
    catch {
        return [pscustomobject]@{
            Ip = $Ip; State = 'error'; Ok = $false; Http = ''; Time = 0
            Exit = -1; Reason = 'probe error'
        }
    }
    finally { $ErrorActionPreference = $saved }
}

# The "does this host answer normally?" check, done as evidence instead of one
# sample: every A-address the system resolver returns is probed with its own
# --resolve, connect timeout and total timeout. The verdict depends on the whole
# set, not on the order DNS happened to return:
#   working - all addresses answered; nothing to pin;
#   partial - some answered; pin exactly those and name the rest;
#   dead    - none answered; the caller falls back to alternative addresses;
#   nodns   - the resolver returned no IPv4 address;
#   nocurl  - curl.exe is missing, so nothing was probed.
function Get-HostProbe {
    param(
        [string]$Name = 'media.discordapp.net',
        [int]$ConnectTimeoutSec = 3,
        [int]$MaxTimeSec = 4
    )

    $empty = @{
        Name = $Name
        Addresses = @()
        Rows = @()
        Answered = @()
        Failed = @()
        Total = 0
        State = 'unknown'
    }

    if (-not (Test-Path -LiteralPath $curlPath)) {
        $empty.State = 'nocurl'
        return [pscustomobject]$empty
    }

    $addresses = @(Get-DnsAddresses -Names @($Name) -Max 12 -DnsOnly | Select-Object -Unique)
    if ($addresses.Count -eq 0) {
        $empty.State = 'nodns'
        return [pscustomobject]$empty
    }

    $rows = @()
    $index = 0
    foreach ($ip in $addresses) {
        $index++
        Write-Step ("  checking {0}/{1} {2} (up to {3} s)" -f $index, $addresses.Count, $ip, $MaxTimeSec) 'Gray'
        $rows += Get-AddressProbe -Ip $ip -HostName $Name -ConnectTimeoutSec $ConnectTimeoutSec -MaxTimeSec $MaxTimeSec
    }

    $answered = @($rows | Where-Object { $_.Ok } | ForEach-Object { $_.Ip })
    $failed   = @($rows | Where-Object { -not $_.Ok })

    $state = 'dead'
    if ($answered.Count -eq $rows.Count) { $state = 'working' }
    elseif ($answered.Count -gt 0) { $state = 'partial' }

    return [pscustomobject]@{
        Name = $Name
        Addresses = @($addresses)
        Rows = @($rows)
        Answered = @($answered)
        Failed = @($failed)
        Total = $rows.Count
        State = $state
    }
}

# The same question to Cloudflare over HTTPS (DoH). No new dependency: the curl
# that the rest of the script already uses does the request, so an older Windows
# without a DoH client still works. An empty answer means the query did not
# happen (curl missing, DoH blocked, answer not JSON) - not "no such host".
function Get-DohAddresses {
    param([string]$Name = 'media.discordapp.net', [int]$TimeoutSec = 6)

    if (-not (Test-Path -LiteralPath $curlPath)) { return @() }

    $url = "https://1.1.1.1/dns-query?name=$Name&type=A"
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $lines = @(Invoke-CurlRaw -CurlArgs @(
            '-s', '-m', "$TimeoutSec",
            '-H', 'accept: application/dns-json',
            $url))
        $json = ($lines -join '')
        if (-not $json) { return @() }

        $data = $json | ConvertFrom-Json
        $found = New-Object System.Collections.Generic.List[string]
        foreach ($answer in @($data.Answer)) {
            if (-not $answer) { continue }
            if ([int]$answer.type -ne 1) { continue }
            $ip = [string]$answer.data
            if ($ip -and -not $found.Contains($ip)) { $found.Add($ip) }
        }
        return @($found)
    }
    catch { return @() }
    finally { $ErrorActionPreference = $saved }
}

# System resolver vs DoH. A provider that poisons DNS gives different answers to
# the same question; the world's answer (DoH) is the one the CDN itself sees.
# Verdicts:
#   match           - at least one address is the same, the resolver is honest;
#   mismatch        - both answered, no address in common: DNS answers not that;
#   system-empty    - the resolver returned no IPv4 address at all;
#   doh-unavailable - DoH could not be asked (blocked or curl too old), no verdict;
#   unknown         - neither side answered.
function Get-DnsDiagnosis {
    param([string]$Name = 'media.discordapp.net', [string[]]$Pinned = @())

    $systemAll = @(Get-DnsAddresses -Names @($Name) -Max 12)
    $system    = @($systemAll | Where-Object { $Pinned -notcontains $_ })
    $doh       = @(Get-DohAddresses -Name $Name)

    $verdict = 'unknown'
    if ($system.Count -eq 0 -and $Pinned.Count -gt 0) {
        # Everything the resolver returns is this fix's own pin. That is not a
        # poisoned resolver, so it must not be reported as one.
        $verdict = 'pinned'
    }
    elseif ($system.Count -eq 0 -and $doh.Count -eq 0) {
        $verdict = 'unknown'
    }
    elseif ($system.Count -eq 0) {
        $verdict = 'system-empty'
    }
    elseif ($doh.Count -eq 0) {
        $verdict = 'doh-unavailable'
    }
    elseif (@($system | Where-Object { $doh -contains $_ }).Count -gt 0) {
        $verdict = 'match'
    }
    else {
        $verdict = 'mismatch'
    }

    return [pscustomobject]@{
        Name    = $Name
        System  = @($system)
        SystemAll = @($systemAll)
        Pinned  = @($Pinned)
        Doh     = @($doh)
        Verdict = $verdict
    }
}

# AAAA records for the media hosts, and whether one of them accepts TCP 443.
# Nothing is disabled or bypassed: a v6 record that does not answer is exactly
# what makes a client try v6 first and wait for a timeout.
function Get-Ipv6Diagnosis {
    param([string[]]$Names = @('media.discordapp.net'), [int]$Max = 6)

    $found = New-Object System.Collections.Generic.List[string]
    foreach ($name in $Names) {
        try {
            foreach ($answer in [System.Net.Dns]::GetHostAddresses($name)) {
                if ($answer.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetworkV6) { continue }
                $ip = $answer.IPAddressToString
                if ($ip -match '^fe80:') { continue }
                if (-not $found.Contains($ip) -and $found.Count -lt $Max) { $found.Add($ip) }
            }
        }
        catch {
            # No AAAA is a normal answer on IPv4-only networks.
        }
    }

    $answers = $false
    foreach ($ip in $found) {
        $plain = $ip -replace '%.*$', ''
        if (Test-TcpPort -Address $plain -Port 443 -TimeoutMs 4000) {
            $answers = $true
            break
        }
    }

    return [pscustomobject]@{
        Present   = ($found.Count -gt 0)
        Answers   = $answers
        Addresses = @($found)
    }
}

# A WinINET proxy is invisible to the probes above (curl and .NET do not always
# honour it), but Discord and its updater do. Read it only to name it.
function Get-SystemProxy {
    try {
        $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
        $settings = Get-ItemProperty -Path $key -ErrorAction Stop
        if ($settings.ProxyEnable -eq 1 -and $settings.ProxyServer) {
            return [string]$settings.ProxyServer
        }
    }
    catch { }
    return ''
}

# One snapshot for the report at the end. It is taken after the bypass stage and
# before hosts is rewritten, so the system answer is not just the pins this very
# run is about to write.
function Get-Diagnostics {
    param([string[]]$Names = @('media.discordapp.net'), [string[]]$Pinned = @())

    $dnsName = 'media.discordapp.net'
    if ($Names -and $Names.Count -gt 0) { $dnsName = $Names[0] }

    return [pscustomobject]@{
        Dns         = Get-DnsDiagnosis -Name $dnsName -Pinned $Pinned
        Ipv6        = Get-Ipv6Diagnosis -Names $Names
        Proxy       = Get-SystemProxy
        Interceptor = Get-TlsInterceptor
    }
}

# The diagnostics block is the same in a successful run and in a failed one:
# "what was found" must not depend on whether the fix happened to work.
function Write-Diagnostics {
    param($Diag, [string]$VpnState = '')

    if (-not $Diag) { return }

    Write-Step ''
    Write-Step '--- diagnostics ---' 'Cyan'

    $dns = $Diag.Dns
    if ($dns.Verdict -eq 'match') {
        Write-Step ("  DNS:    system and DoH agree ({0})." -f (($dns.System | Select-Object -First 4) -join ', ')) 'Green'
    }
    elseif ($dns.Verdict -eq 'pinned') {
        Write-Step ("  DNS:    system answers this fix's own pin ({0}); DoH says {1}." -f
            (($dns.Pinned | Select-Object -First 4) -join ', '),
            (($dns.Doh | Select-Object -First 4) -join ', ')) 'Gray'
    }
    elseif ($dns.Verdict -eq 'mismatch') {
        Write-Step ("  DNS:    system answers {0}; DoH answers {1}." -f
            (($dns.System | Select-Object -First 4) -join ', '),
            (($dns.Doh | Select-Object -First 4) -join ', ')) 'Red'
        Write-Step '          DNS answers not what the world sees - a poisoned resolver can break Discord.' 'Yellow'
    }
    elseif ($dns.Verdict -eq 'system-empty') {
        Write-Step '  DNS:    the system resolver returned no address for media.discordapp.net.' 'Yellow'
    }
    elseif ($dns.Verdict -eq 'doh-unavailable') {
        Write-Step ("  DNS:    DoH check unavailable; system answer: {0}." -f (($dns.System | Select-Object -First 4) -join ', ')) 'Gray'
    }
    else {
        Write-Step '  DNS:    neither the system resolver nor DoH returned an answer.' 'Yellow'
    }

    $v6 = $Diag.Ipv6
    if (-not $v6.Present) {
        Write-Step '  IPv6:   no AAAA record - not a factor here.' 'Green'
    }
    elseif ($v6.Answers) {
        Write-Step ("  IPv6:   AAAA present ({0}) and port 443 answers." -f (($v6.Addresses | Select-Object -First 3) -join ', ')) 'Green'
    }
    else {
        Write-Step ("  IPv6:   AAAA present ({0}) but port 443 does not answer." -f (($v6.Addresses | Select-Object -First 3) -join ', ')) 'Yellow'
        Write-Step '          Discord may try IPv6 first and wait for a timeout.' 'Yellow'
    }

    $proxy = 'none'
    if ($Diag.Proxy) { $proxy = $Diag.Proxy }
    if (-not $VpnState) { $VpnState = 'none' }
    Write-Step ("  VPN/proxy: {0}; system proxy: {1}." -f $VpnState, $proxy) 'Gray'

    if ($Diag.Interceptor) {
        Write-Step ("  TLS:    re-signed by {0} ({1}) - a local HTTPS inspector." -f $Diag.Interceptor.Issuer, $Diag.Interceptor.Host) 'Yellow'
    }
    else {
        Write-Step '  TLS:    no local HTTPS interception seen.' 'Gray'
    }
}

# The closing block: what was found, what happened to hosts, what is still
# broken and the one next step. Deliberately short - a person reads this while
# Discord is open, not a log.
function Write-Summary {
    param(
        $Diag,
        [string]$VpnState = '',
        [string]$HostsState = 'unchanged',
        [string]$StillBroken = '',
        [string]$NextStep = ''
    )

    Write-Step ''
    Write-Step '--- summary ---' 'Cyan'

    $found = @()
    if ($Diag) {
        if ($Diag.Dns.Verdict -eq 'mismatch') { $found += 'DNS answers differ from DoH' }
        if ($Diag.Ipv6.Present -and -not $Diag.Ipv6.Answers) { $found += 'IPv6 is present but does not answer' }
        if ($Diag.Proxy) { $found += "a system proxy is set ($($Diag.Proxy))" }
        if ($Diag.Interceptor) { $found += "HTTPS is re-signed by $($Diag.Interceptor.Issuer)" }
    }
    if ($VpnState -and $VpnState -ne 'none') { $found += "VPN: $VpnState" }
    if ($found.Count -eq 0) { $found = @('no DNS, IPv6, proxy or TLS problem on this machine') }
    Write-Step ("  Found:        {0}." -f ($found -join '; ')) 'Gray'
    Write-Step ("  hosts:        {0}." -f $HostsState) 'Gray'
    if (-not $StillBroken) { $StillBroken = 'nothing known' }
    Write-Step ("  Still broken: {0}." -f $StillBroken) 'Gray'
    if (-not $NextStep) {
        $NextStep = 'open Discord; if images are still broken, close it completely and reopen it'
    }
    Write-Step ("  Next step:    {0}." -f $NextStep) 'Cyan'
}

# Control probe: does Discord work at all through the current bypass?
# Returns ok / fail, or dns when the name itself does not resolve (then the
# answer says nothing about the bypass, so no conclusion is drawn from it).
function Test-ControlHost {
    param([string]$HostName = 'discord.com', [int]$TimeoutSec = 8)

    Write-Step ("  checking {0} (up to {1} s)" -f $HostName, $TimeoutSec) 'Gray'

    if (-not (Test-Path -LiteralPath $curlPath)) { return 'dns' }

    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $lines = @(Invoke-CurlRaw -CurlArgs @('-s', '-o', 'NUL', '-m', "$TimeoutSec", '-w', '%{http_code}', "https://$HostName/"))
        $code = ''
        if ($lines.Count -gt 0) { $code = $lines[-1] }
        if ($LASTEXITCODE -eq 5 -or $LASTEXITCODE -eq 6) { return 'dns' }
        if ($LASTEXITCODE -ne 0) { return 'fail' }
        if ($code -match '^[1-5]\d\d$') { return 'ok' }
        return 'fail'
    }
    catch { return 'fail' }
    finally { $ErrorActionPreference = $saved }
}

# Which of the four blocks is it? Short, testable verdicts:
#   port    - 443 is cut, another Cloudflare port answers: a redirect could work
#   tls     - TCP 443 connects, the handshake dies: blocked by name
#   refused - this machine refuses: firewall or antivirus, not the provider
#   ip      - everything is dropped: only another path (tunnel/proxy) helps
function Get-PortVerdict {
    param(
        [string[]]$Addresses,
        [string]$HostName = 'media.discordapp.net',
        [int]$TimeoutSec = 5
    )

    $unknown = @{ Kind = 'unknown'; Port = 0; Ip = ''; Detail = '' }
    if (-not (Test-Path -LiteralPath $curlPath)) { return $unknown }

    $targets = @($Addresses | Where-Object { $_ } | Select-Object -First 2)
    if ($targets.Count -eq 0) { return $unknown }

    $sawTls     = $false
    $sawTimeout = $false
    $allRefused = $true
    $tcpOpen    = ''
    $first      = $targets[0]

    for ($i = 0; $i -lt $targets.Count; $i++) {
        $ip = $targets[$i]
        # The first address gets the whole port list; a second one only the most
        # likely port, so a dead network cannot stretch this check to a minute.
        $ports = $altPorts
        if ($i -gt 0) { $ports = @(2053) }

        foreach ($port in $ports) {
            $probe = Get-HttpsProbe -ResolveTo $ip -HostName $HostName -Port $port -TimeoutSec $TimeoutSec
            if ($probe.State -eq 'nocurl') { return $unknown }
            if ($probe.State -eq 'ok' -or $probe.State -eq 'odd') {
                return @{ Kind = 'port'; Port = $port; Ip = $ip; Detail = $probe.State }
            }
            if ($probe.State -eq 'tls') { $sawTls = $true }
            if ($probe.State -eq 'timeout') { $sawTimeout = $true }
            if ($probe.State -ne 'refused') { $allRefused = $false }
        }

        if (-not $tcpOpen -and -not $sawTimeout) {
            if (Test-TcpPort -Address $ip -Port 443 -TimeoutMs ($TimeoutSec * 1000)) { $tcpOpen = $ip }
        }
    }

    if ($sawTls -or $tcpOpen) { return @{ Kind = 'tls'; Port = 0; Ip = $tcpOpen; Detail = '' } }
    if ($allRefused) { return @{ Kind = 'refused'; Port = 0; Ip = $first; Detail = '' } }
    return @{ Kind = 'ip'; Port = 0; Ip = $first; Detail = '' }
}

# Issuer of the certificate a site actually presents, empty when nothing answers.
# The synchronous handshake is bounded by the socket timeouts: a filter that
# accepts TCP and then says nothing moves the handshake to the timeout, not a hang.
function Get-TlsIssuer {
    param([string]$HostName = 'discord.com', [int]$Port = 443, [int]$TimeoutMs = 6000)

    $client = New-Object Net.Sockets.TcpClient
    $ssl = $null
    try {
        $client.ReceiveTimeout = $TimeoutMs
        $client.SendTimeout = $TimeoutMs

        $task = $client.ConnectAsync($HostName, $Port)
        if (-not $task.Wait($TimeoutMs)) { return '' }
        if (-not $client.Connected) { return '' }

        $ssl = New-Object Net.Security.SslStream($client.GetStream(), $false, { $true })
        $ssl.AuthenticateAsClient($HostName)

        $cert = New-Object Security.Cryptography.X509Certificates.X509Certificate2($ssl.RemoteCertificate)
        return [string]$cert.Issuer
    }
    catch { return '' }
    finally {
        if ($ssl) { try { $ssl.Dispose() } catch { } }
        try { $client.Close() } catch { }
    }
}

# A security product that inspects HTTPS has to re-sign the certificate with its
# own root. Seeing such an issuer is proof that it sits in the middle, which
# explains TLS failures that no address change can cure.
function Get-TlsInterceptor {
    param([string[]]$HostNames = @('discord.com', 'example.com'))

    foreach ($name in $HostNames) {
        $issuer = Get-TlsIssuer -HostName $name
        if (-not $issuer) { continue }
        if ($issuer -match $tlsInterceptors) { return @{ Host = $name; Issuer = $issuer } }
    }
    return $null
}

# Is the pin block really in the file? A security product may accept the write and
# then put the old content back, so the write is verified instead of assumed.
function Test-PinBlock {
    param([string]$Text, [string[]]$Addresses, [string[]]$Names)

    if (-not $Text) { return $false }
    if (-not ($Text.Contains($pinStart) -and $Text.Contains($pinEnd))) { return $false }
    foreach ($name in $Names) {
        foreach ($ip in $Addresses) {
            if (-not $Text.Contains("$ip $name")) { return $false }
        }
    }
    return $true
}

# Addresses the old pin block already gives this host. A host that answers
# normally keeps its existing pin: rewriting the block for another host must not
# silently unpin a host that was working through it.
function Get-PinnedAddressesForHost {
    param([string]$Text, [string]$Name)

    $found = New-Object System.Collections.Generic.List[string]
    if (-not $Text) { return @() }
    $inBlock = $false
    foreach ($line in ($Text -split "`r?`n")) {
        if ($line.Trim() -eq $pinStart) { $inBlock = $true; continue }
        if ($line.Trim() -eq $pinEnd) { $inBlock = $false; continue }
        if (-not $inBlock) { continue }
        if ($line.TrimStart().StartsWith('#')) { continue }
        if ($line -match '^\s*(\S+)\s+(\S+)') {
            if ($Matches[2] -ieq $Name -and -not $found.Contains($Matches[1])) {
                $found.Add($Matches[1])
            }
        }
    }
    return @($found)
}

# Probes candidate addresses and keeps the ones that answer. The whole list goes
# through one curl process when the build supports --parallel; otherwise the
# fallback probes one at a time, bounded by $Limit. Either way it stops as soon
# as $Wanted addresses answer - a minority profile must not be read as "dead".
function Get-AliveAddresses {
    param(
        [string[]]$Candidates,
        [string]$HostName = 'media.discordapp.net',
        [int]$Limit = 64,
        [int]$TimeoutSec = 6,
        [int]$Wanted = 4
    )

    $alive = New-Object System.Collections.Generic.List[string]
    $queue = @($Candidates | Where-Object { $_ } | Select-Object -Unique)
    if ($queue.Count -eq 0) { return @() }
    # Without curl there is nothing to probe: one reason is printed by the caller,
    # not one "skipped" line per candidate.
    if (-not (Test-Path -LiteralPath $curlPath)) { return @() }

    $batch = Get-ProbeBatch -Addresses $queue -HostName $HostName -TimeoutSec $TimeoutSec
    $silent = 0
    $oneByOne = 0

    # A batch that answered for most of the list is trusted; a few silent addresses
    # are an anomaly, not a reason to spend minutes on them one at a time. A batch
    # that answered for nothing at all is announced, because the slow path that
    # follows is the only way to a verdict then.
    $lost = @($queue | Where-Object { -not $batch.ContainsKey($_) }).Count
    $fallbackLimit = $Limit
    if ($lost -gt 0 -and $batch.Count -gt 0) {
        $fallbackLimit = 6
        Write-Step ("  the parallel probe reported {0} of {1} addresses - at most six of the rest are retried one by one" -f $batch.Count, $queue.Count) 'Yellow'
    }
    elseif ($lost -gt 0 -and $batch.Count -eq 0) {
        if (Test-CurlParallel) {
            Write-Step '  the parallel probe reported nothing - checking one address at a time (slow)' 'Yellow'
        }
        else {
            Write-Step '  this curl has no --parallel - checking one address at a time (slower)' 'DarkGray'
        }
    }

    $sequentialOnly = ($batch.Count -eq 0)
    $skippedByBudget = 0
    foreach ($ip in $queue) {
        if ($alive.Count -ge $Wanted) { break }

        if ($batch.ContainsKey($ip)) {
            if ($batch[$ip] -eq 'ok') {
                $alive.Add($ip)
                Write-Step "  $ip  answers" 'Green'
            }
            else {
                $silent++
            }
            continue
        }

        if ($oneByOne -ge $fallbackLimit) {
            if ($sequentialOnly) {
                $missing = @($queue | Where-Object { -not $batch.ContainsKey($_) }).Count
                $skippedByBudget = $missing - $oneByOne
            }
            break
        }
        $oneByOne++

        Write-Step ("  probing {0} (up to {1} s)" -f $ip, $TimeoutSec) 'Gray'
        $result = Test-MediaEndpoint -ResolveTo $ip -HostName $HostName -TimeoutSec $TimeoutSec
        if ($result -eq 'ok') {
            $alive.Add($ip)
            Write-Step "  $ip  answers" 'Green'
        }
        elseif ($result -eq 'dead') {
            $silent++
        }
        else {
            Write-Step "  $ip  skipped (no curl.exe)" 'DarkGray'
        }
    }

    # The cap must be visible: a run that probed 20 of 28 candidates says so
    # instead of looking like the whole range was checked.
    if ($skippedByBudget -gt 0) {
        Write-Step ("  probe budget: checked {0} of {1} addresses one by one, {2} skipped" -f $oneByOne, ($oneByOne + $skippedByBudget), $skippedByBudget) 'Yellow'
    }

    # One line instead of one per dead address: a wide sweep would otherwise fill
    # the window with forty lines nobody reads.
    if ($silent -gt 0) {
        Write-Step ("  {0} addresses did not answer" -f $silent) 'DarkGray'
    }
    return @($alive)
}

# Distinguishes the two failure modes nobody should mix up:
#   blackhole   - TCP 443 itself does not connect, the addresses are dropped;
#   name|<ip>   - TCP connects, TLS to the Discord host dies, block is by name.
# The connected address is returned so the failure report can stay concrete.
function Get-BlockDiagnosis {
    param([string[]]$Addresses, [int]$TimeoutMs = 6000)

    foreach ($ip in $Addresses) {
        Write-Step ("  checking TCP 443 to {0} (up to {1} s)" -f $ip, [int]($TimeoutMs / 1000)) 'Gray'
        if (Test-TcpPort -Address $ip -TimeoutMs $TimeoutMs) { return "name|$ip" }
    }
    return 'blackhole'
}

# Config order for the automatic start: the wanted one, then general.bat, then
# every other general* config, then the rest.
function Get-ConfigOrder {
    param([object[]]$Configs, [string]$Preferred)

    $order = New-Object System.Collections.Generic.List[string]
    if ($Preferred) { $order.Add($Preferred) }
    foreach ($c in @($Configs)) {
        if ($c.Name -ieq 'general.bat' -and -not $order.Contains($c.FullName)) {
            $order.Add($c.FullName)
        }
    }
    foreach ($c in @($Configs)) {
        if ($c.Name -match '(?i)general' -and -not $order.Contains($c.FullName)) {
            $order.Add($c.FullName)
        }
    }
    foreach ($c in @($Configs)) {
        if (-not $order.Contains($c.FullName)) { $order.Add($c.FullName) }
    }
    return @($order)
}


function Start-Discord {
    param([string[]]$Names)

    $map = @{
        'Discord'            = @('Discord',            'Discord.exe')
        'DiscordPTB'         = @('DiscordPTB',         'DiscordPTB.exe')
        'DiscordCanary'      = @('DiscordCanary',      'DiscordCanary.exe')
        'DiscordDevelopment' = @('DiscordDevelopment', 'DiscordDevelopment.exe')
    }

    $started = 0
    foreach ($name in $Names) {
        if (-not $map.ContainsKey($name)) { continue }
        $folder, $exe = $map[$name]
        $updater = Join-Path $env:LOCALAPPDATA (Join-Path $folder 'Update.exe')
        if (Test-Path -LiteralPath $updater) {
            Start-Process -FilePath $updater -ArgumentList '--processStart', $exe | Out-Null
            $started++
        }
    }
    return $started
}

# Discord clients that are running right now. A client "closed" to the tray is
# still a process and still holds the addresses it resolved before, so it has to
# be restarted, not just clicked away. Order is stable for readable messages.
function Get-RunningDiscordClient {
    $names = @('Discord', 'DiscordPTB', 'DiscordCanary', 'DiscordDevelopment')
    return @($names | Where-Object { Get-Process -Name $_ -ErrorAction SilentlyContinue })
}

# Restarts the clients that are running right now. Never launches a closed one:
# this project fixes hosts and the bypass, it is not a Discord launcher.
function Restart-DiscordClient {
    param([string]$Reason = 'requested')

    $running = @(Get-RunningDiscordClient)
    if ($running.Count -eq 0) {
        Write-Step ''
        Write-Step 'Discord is not running - just open it when you need it.' 'Gray'
        return
    }

    Write-Step ''
    switch ($Reason) {
        'hosts' {
            Write-Step ("Restarting so the new addresses are picked up: {0}" -f ($running -join ', ')) 'Gray'
        }
        'bypass' {
            Write-Step ("The bypass was started or replaced - restarting Discord so it reconnects through it: {0}" -f ($running -join ', ')) 'Gray'
        }
        default {
            Write-Step ("Restarting Discord as requested: {0}" -f ($running -join ', ')) 'Gray'
        }
    }

    foreach ($name in $running) {
        Get-Process -Name $name -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Milliseconds 1200

    $started = Start-Discord -Names $running
    if ($started -gt 0) {
        Write-Step 'Discord started.' 'Green'
    }
    else {
        Write-Step 'Could not find the Discord updater - open the client manually.' 'Yellow'
    }
}

Write-Step ''
Write-Step ("=== Discord media hosts fix v{0} (zapret + hosts) ===" -f $AppVersion) 'Cyan'
Set-WindowTitle 'Discord media fix - working'
Write-Step 'Working - usually 1-3 minutes. Do not close this window until you see Done.' 'Cyan'
Write-Step 'Идёт работа, не закрывайте окно до надписи Done. Обычно 1-3 минуты,' 'Cyan'
Write-Step 'дольше — если придётся перебирать конфиги.' 'Cyan'

if ($NoRestart -and $RestartDiscord) {
    Write-Step 'Use either -NoRestart or -RestartDiscord, not both.' 'Red'
    Write-Step 'Nothing was changed.' 'Yellow'
    Write-Finish 'Stopped - nothing was changed.' 'Yellow' 'stopped'
    exit 1
}

# ---------- undo ----------
if ($Remove) {
    Write-Step 'Removing the pin block from hosts.' 'Yellow'

    $current = Get-HostsText -Path $HostsFile
    $clean = (Get-TextWithoutPin $current.Text).TrimEnd("`r", "`n")
    $newText = $clean + "`r`n"

    if ($DryRun) {
        Write-Step ''
        Write-Step '--- resulting hosts (dry run, nothing written) ---' 'DarkGray'
        Write-Step $newText
        if ($RestartDiscord) {
            Write-Step ''
            Write-Step 'Dry run: Discord would be restarted afterwards.' 'Yellow'
        }
        Write-Finish 'Done (dry run) - nothing was changed.' 'Cyan' 'done'
        return
    }

    if ($newText -eq $current.Text) {
        Write-Step 'No pin block found - hosts not changed.' 'Green'
        Write-Finish 'Done - the pins are removed.' 'Green' 'done'
        return
    }

    try {
        $backup = Save-HostsText -Path $HostsFile -Text $newText -Kind $current.Kind
        & ipconfig /flushdns | Out-Null

        $after = Get-HostsText -Path $HostsFile
        if ($after.Text -match [regex]::Escape($pinStart)) {
            Write-Step ''
            Write-Step 'The pin block came back right after it was removed.' 'Red'
            Write-Step 'Something protects the hosts file (an antivirus or "Controlled folder access").' 'Red'
            Write-Step ("Backup before the change: {0}" -f $backup) 'Gray'
            Write-Finish 'Stopped - see Next step above.' 'Red' 'stopped'
            exit 1
        }

        Write-Step "Done. Backup: $backup" 'Green'
        if ($RestartDiscord) {
            Restart-DiscordClient -Reason 'requested'
        }
        else {
            Write-Step 'Restart Discord for the change to take effect.' 'Gray'
        }
        Write-Finish 'Done - the pins are removed.' 'Green' 'done'
    }
    catch {
        Write-Step ''
        Write-Step "Could not write hosts: $($_.Exception.Message)" 'Red'
        Write-Step 'Usually Microsoft Defender "Controlled folder access" - allow the change for a minute.' 'Yellow'
        Write-Finish 'Stopped - see Next step above.' 'Red' 'stopped'
        exit 1
    }
    return
}

# ---------- preconditions ----------
if ($isSystemFile -and -not (Test-Admin)) {
    Write-Step 'Administrator rights are required to edit the hosts file.' 'Red'
    Write-Step 'Run fix-discord-media.bat (it asks for elevation) or start PowerShell as administrator.' 'Yellow'
    Write-Finish 'Stopped - see Next step above.' 'Red' 'stopped'
    exit 1
}

# ---------- VPN / TUN tunnel check ----------
# The pins point at addresses reached through the ISP directly. Inside a tunnel
# those addresses are not reachable, so the whole fix is pointless while a VPN
# carries the traffic: the script says so instead of writing useless entries.
$vpnDefault  = Get-VpnDefaultRoute
$vpnAdapters = @(Get-VpnAdapters)
if ($vpnDefault -and -not ($vpnAdapters | Where-Object { $_.ifIndex -eq $vpnDefault.ifIndex })) {
    $vpnAdapters += $vpnDefault
}
$vpnNames = (@($vpnAdapters) | Select-Object -ExpandProperty Name -Unique) -join ', '

if ($vpnDefault) {
    Write-Step ''
    if ($DryRun) {
        Write-Step ("VPN is on and carries all traffic: {0}" -f $vpnNames) 'Yellow'
        Write-Step 'The pins only work on a direct connection. The real run offers a choice here:' 'Yellow'
        Write-Step 'stop and keep the VPN off, or continue with the VPN on (see -IgnoreVpn).' 'Yellow'
    }
    else {
        # Classic stays the default. The VPN mode is a deliberate, explicit
        # choice: it is only harmless when the tunnel does not carry the traffic
        # these hosts are reached through.
        $vpnChoice = 'classic'
        if ($IgnoreVpn) {
            $vpnChoice = 'vpn'
        }
        elseif ($menuEnabled) {
            Write-Step ("VPN is on and carries your traffic: {0}" -f $vpnNames) 'Yellow'
            Write-Step 'The pins only work on a direct connection: inside a tunnel these addresses' 'Yellow'
            Write-Step 'are unreachable, and zapret cannot help there either.' 'Yellow'
            Write-Step ''
            Write-Step '  1  Classic - stop here, turn the VPN off and run again   (default)' 'Gray'
            Write-Step '  2  With the VPN on - only if Discord bypasses this tunnel' 'Gray'
            Write-Step ''
            while ($true) {
                $answer = Read-Host '  Choice'
                if ($null -eq $answer) { $answer = '' } else { $answer = $answer.Trim() }
                if ($answer -eq '' -or $answer -eq '1') { $vpnChoice = 'classic'; break }
                if ($answer -eq '2') { $vpnChoice = 'vpn'; break }
                Write-Step '  Type 1 or 2, or press Enter for the classic run.' 'Yellow'
            }
            Write-Step ''
        }

        if ($vpnChoice -eq 'vpn') {
            $continueWithVpn = $true
            Write-Step ("Continuing with the VPN on ({0})." -f $vpnNames) 'Yellow'
            Write-Step 'Everything measured from here goes through that tunnel, not through your provider.' 'DarkGray'
        }
        else {
            Write-Step ("VPN is on: {0}. Nothing was changed." -f $vpnNames) 'Red'
            Write-Step 'This fix needs a direct connection. While the VPN is on, Discord images already' 'Yellow'
            Write-Step 'travel through the tunnel - and zapret cannot help inside it.' 'Yellow'
            Write-Step ''
            Write-Step 'Turn the VPN off and run this file again.' 'Cyan'
            Write-Step 'If Discord already works on this VPN, you do not need this fix at all.' 'Cyan'
            Write-Step 'If only Discord should go around the tunnel, set up split tunneling and run again.' 'Cyan'
            Write-Finish 'Stopped - see Next step above.' 'Red' 'stopped'
            exit 3
        }
    }
}
elseif ($vpnAdapters.Count -gt 0) {
    Write-Step ''
    Write-Step ("A VPN adapter is up ({0}), but your traffic does not go through it." -f $vpnNames) 'DarkGray'
    Write-Step 'Fine for this fix. If Discord still fails later, check what the VPN does with *discordapp.net.' 'DarkGray'
}

$zapretHome   = ''
$zapretConfig = ''
$configs      = @()
$interactive  = $false

if (-not $NoZapret) {
    Write-Step 'One-time fix: this file starts zapret, not Discord. Later, open Discord as usual.' 'DarkGray'
    $zapretHome = Find-ZapretDir -Path $ZapretDir
    if (-not $zapretHome) {
        $candidateDir = $ZapretDir
        if (-not $candidateDir) { $candidateDir = $scriptDir }
        $hasCandidate = [bool]($candidateDir -and (Test-Path -LiteralPath $candidateDir))

        if ($ZapretDir -and -not $hasCandidate) {
            Write-Step ("No zapret folder at: {0}" -f $ZapretDir) 'Yellow'
            Write-Step 'It must contain bin\winws2.exe, bin\winws.exe, winws2.exe, winws.exe, service.bat or general*.bat.' 'Yellow'
            Write-Step 'Continuing without zapret: only the address list will be checked.' 'Yellow'
        }
        elseif ($ZapretDir) {
            Write-Step ("No zapret bundle in: {0}" -f $ZapretDir) 'Yellow'
            Write-Step 'It must contain bin\winws2.exe, bin\winws.exe, winws2.exe, winws.exe, service.bat or general*.bat.' 'Yellow'
            Write-Step 'Continuing without zapret: only the address list will be checked.' 'Yellow'
        }
        else {
            Write-Step ("No zapret folder next to this file: {0}" -f $scriptDir) 'Yellow'
            Write-Step 'Copy the three files into your zapret folder, or point the script at it:' 'Yellow'
            Write-Step '-ZapretDir "D:\zapret" (the folder with general.bat and bin\winws2.exe or bin\winws.exe).' 'Yellow'
            Write-Step 'Continuing without zapret: only the address list will be checked.' 'Yellow'
        }
    }
    else {
        Write-Step "zapret folder: $zapretHome" 'DarkGray'
        $knownExe = Get-ZapretExePath -Dir $zapretHome
        $hasServiceBat = Test-Path -LiteralPath (Join-Path $zapretHome 'service.bat')

        if (-not $knownExe -and -not $hasServiceBat) {
            # The folder is a bundle but its core is not one this script knows.
            # The launch itself goes through the bundle's own .bat, so this is not
            # a reason to stop: fix hosts and leave the bypass alone.
            $foundExe = Get-ZapretUnsupportedExe -Dir $zapretHome
            Write-Step ("This looks like a zapret folder, but no supported bypass binary was found: {0}" -f $zapretHome) 'Yellow'
            if ($foundExe) {
                Write-Step ("Executable found: {0}" -f $foundExe) 'Yellow'
            }
            else {
                Write-Step 'No .exe was found in bin\ or in the folder root.' 'Yellow'
            }
            Write-Step 'Known binaries: bin\winws2.exe (zapret 2.0.0), winws2.exe, bin\winws.exe, winws.exe.' 'Gray'
            Write-Step 'Continuing in hosts-only mode: the bypass is not started, stopped or restarted.' 'Yellow'
            Write-Step 'If it is already running, leave it as it is - this file will not touch it.' 'Yellow'
        }
        else {
            $configs = @(Get-ZapretConfigs -Dir $zapretHome)
            $defaultConfig = Resolve-ZapretConfig -Dir $zapretHome -Name ''

            # The last config the user picked becomes the default on the next run.
            $lastChoice = Get-LastChoice
            if ($lastChoice) {
                $lastPath = Join-Path $zapretHome $lastChoice
                if (Test-Path -LiteralPath $lastPath) { $defaultConfig = (Resolve-Path -LiteralPath $lastPath).Path }
            }

            if ($ShowConfigs) {
                Write-Step ''
                Write-Step 'Configs found:' 'Gray'
                if ($configs.Count -eq 0) { Write-Step '  (none)' 'Yellow' }
                Show-ConfigList -Configs $configs -Default $defaultConfig
                Write-Step ''
                Write-Step 'Run the script without arguments to pick one interactively,' 'Gray'
                Write-Step 'or pass -Config "name.bat".' 'Gray'
                Write-Finish 'Done - you can close this window.' 'Green' 'done'
                return
            }

            if ($configs.Count -eq 0) {
                Write-Step 'No config (.bat) found in the zapret folder.' 'Yellow'
                Write-Step 'Continuing without starting zapret.' 'Yellow'
            }
            elseif ($Config) {
                $zapretConfig = Resolve-ZapretConfig -Dir $zapretHome -Name $Config
                if (-not $zapretConfig) {
                    Write-Step "Config not found: $Config" 'Red'
                    Write-Step 'Run with -ShowConfigs to see what is available.' 'Yellow'
                    Write-Finish 'Stopped - see Next step above.' 'Red' 'stopped'
                    exit 1
                }
            }
            else {
                # Automatic by default: no menu, no questions, the script starts the
                # remembered config and switches on its own if that one fails.
                # -Prompt brings the interactive picker back.
                $interactive = [bool]$Prompt

                if ($interactive) {
                    $picked = Select-ZapretConfig -Configs $configs -Default $defaultConfig
                    if ($null -eq $picked) {
                        Write-Step ''
                        Write-Step 'Cancelled - nothing was changed.' 'Yellow'
                        Write-Finish 'Done - nothing was changed.' 'Yellow' 'done'
                        exit 0
                    }
                    $zapretConfig = $picked
                }
                else {
                    $zapretConfig = $defaultConfig
                }
            }

            if ($zapretConfig) {
                Write-Step ("Config: {0}" -f (Split-Path -Leaf $zapretConfig)) 'Gray'
                # In automatic mode the choice is remembered only after it is proven
                # to work, below; a manual pick from the menu is remembered here.
                if ($interactive -and -not $DryRun) { Save-Choice (Split-Path -Leaf $zapretConfig) }
            }
        }
    }
}

# ---------- bring the bypass up and make sure it actually works ----------
# Everything here is automatic: start, wait, probe, and if media still does not
# get through, restart with the next config. Skipped when TCP 443 already fails
# on every seed address - no desync strategy can open a dead route.
$bypassUp     = $false
$bypassConfig = ''
$lastStarted  = ''
$controlState = ''
$allConfigsTried = $false
$sweepReported = $false

if ($zapretConfig) {
    $seed = @($preferred | Select-Object -First 4)

    if ($NoLaunch) {
        # Hosts-only mode with respect to zapret: never start, stop or replace
        # it. A bypass that is already up is left exactly as it is.
        if (Test-Winws) {
            $runningNames = @(Get-ZapretRunningProcess | Select-Object -ExpandProperty ProcessName -Unique) -join ', '
            Write-Step ("zapret is already running ({0}) - -NoLaunch leaves it untouched." -f $runningNames) 'DarkGray'
            $bypassUp = $true
        }
        else {
            Write-Step 'zapret launch is disabled by -NoLaunch - continuing with hosts only.' 'Yellow'
        }
    }
    elseif ($DryRun) {
        if ((Test-Winws) -and -not $RestartZapret) {
            $runningNames = @(Get-ZapretRunningProcess | Select-Object -ExpandProperty ProcessName -Unique) -join ', '
            Write-Step ("Dry run: zapret is already running ({0}) - no config would be started." -f $runningNames) 'DarkGray'
        }
        else {
            Write-Step ("Dry run: would start {0} and probe through it." -f (Split-Path -Leaf $zapretConfig)) 'DarkGray'
        }
        $bypassUp = $true
    }
    else {
        $healthy = $false

        if ((Test-Winws) -and -not $RestartZapret) {
            Write-Step 'zapret is already running - checking whether images get through it.' 'DarkGray'
            $healthy = Test-MediaAlive -Addresses $seed -Attempts 2
            if ($healthy) {
                $bypassUp = $true
                Write-Step 'Images get through the running zapret.' 'Green'
            }
            else {
                Write-Step 'Images do not get through it - restarting zapret with another config.' 'Yellow'
                $controlState = Test-ControlHost
                if ($controlState -eq 'ok') {
                    Write-Step 'Discord itself loads through it - only the media hosts are cut off.' 'Yellow'
                }
                elseif ($controlState -eq 'fail') {
                    Write-Step 'Discord does not load through it either - this DPI is not beaten by it.' 'Yellow'
                }
            }
        }

        if (-not $healthy) {
            $serviceMode = Test-ZapretService
            if ($serviceMode) {
                $serviceNames = @(Get-ZapretRunningProcess | Select-Object -ExpandProperty ProcessName -Unique) -join ', '
                if (-not $serviceNames) { $serviceNames = 'zapret' }
                Write-Step ("zapret ({0}) is installed as a Windows service - the script will not restart it." -f $serviceNames) 'Yellow'
                Write-Step 'Restart that service yourself if you want another config.' 'Yellow'
            }
            else {
                $order = @(Get-ConfigOrder -Configs $configs -Preferred $zapretConfig)
                # -Config means "use exactly this one": no automatic switching.
                # Otherwise every config is fair game: the one that gets images
                # through is remembered, so the full sweep is paid only once.
                $limit = $order.Count
                if ($Config) { $limit = 1 }
                elseif ($MaxConfigs -gt 0) { $limit = [Math]::Min($order.Count, $MaxConfigs) }

                if ($limit -gt 1) {
                    Write-Step ("Configs to try: {0}. Each check takes up to a minute," -f $limit) 'DarkGray'
                    Write-Step 'so let it run - the one that works is remembered for next time.' 'DarkGray'
                }

                $stoppedOnBlackhole = $false
                for ($i = 0; $i -lt $limit; $i++) {
                    $candidate = $order[$i]
                    Write-Step ''
                    Write-Step ("Trying config {0}/{1}: {2} - up to a minute" -f ($i + 1), $limit, (Split-Path -Leaf $candidate)) 'Cyan'

                    if (-not (Start-ZapretConfig -Path $candidate)) { continue }
                    $lastStarted = $candidate

                    if (Test-MediaAlive -Addresses $seed -Attempts 2) {
                        $bypassUp = $true
                        $bypassConfig = $candidate
                        Save-Choice (Split-Path -Leaf $candidate)
                        Write-Step 'This one works - keeping it.' 'Green'
                        break
                    }

                    Write-Step ("{0} did not get images through." -f (Split-Path -Leaf $candidate)) 'Yellow'

                    # If even TCP 443 never connects, another config cannot fix it.
                    if ((Get-BlockDiagnosis -Addresses $seed) -eq 'blackhole') {
                        Write-Step 'The Discord CDN does not answer at all here - another config cannot open it.' 'Yellow'
                        Write-Step 'Keeping zapret up for chat and voice.' 'Yellow'
                        $stoppedOnBlackhole = $true
                        break
                    }

                    # Second opinion: does Discord work at all through this config?
                    $controlState = Test-ControlHost
                    if ($controlState -eq 'ok') {
                        Write-Step 'Discord itself works through it - only the media hosts are cut off.' 'Yellow'
                    }
                    elseif ($controlState -eq 'fail') {
                        Write-Step 'Discord does not load through it either - this config is not beating the DPI.' 'Yellow'
                    }
                }

                if (-not $bypassUp -and -not $stoppedOnBlackhole -and $limit -gt 1) {
                    if ($limit -eq $order.Count) {
                        Write-Step ("All {0} configs were tried - none got the images through." -f $limit) 'Yellow'
                        $allConfigsTried = $true
                    }
                    else {
                        Write-Step ("First {0} configs were tried - none got the images through." -f $limit) 'Yellow'
                    }
                    $sweepReported = $true
                }
            }
        }

        if ($bypassUp) {
            Write-Step ''
            Write-Step 'Do not close the minimized zapret window - it keeps the bypass up.' 'Red'
        }
        elseif ($serviceMode) {
            Write-Step ''
            Write-Step 'The service keeps zapret up; the address list is still checked below.' 'Yellow'
        }
        elseif ($configs.Count -gt 0) {
            Write-Step ''
            if (-not $sweepReported) {
                Write-Step 'No config got the images through.' 'Yellow'
            }
            Write-Step 'The address list is still checked below.' 'Yellow'
        }
    }
}

# A bypass that was started or replaced during this run, while a client may
# already be open: that client's connections and resolved names predate it, so it
# only routes through the new bypass after a restart. A failed sweep is not a
# reason to touch the client - there is nothing to reconnect to.
$bypassChanged = [bool]($lastStarted -and $bypassUp)

# Diagnostics for the final report. Taken here, before hosts is touched, so the
# resolver answer is not just this run's own pins.
$vpnState = 'none'
if ($vpnDefault) { $vpnState = "$vpnNames (carries the default route)" }
elseif ($vpnAdapters.Count -gt 0) { $vpnState = "$vpnNames (adapter up, not the default route)" }
$pinsNow = @()
try {
    $pinsNow = @(Get-PinnedAddressesForHost -Text (Get-HostsText -Path $HostsFile).Text -Name 'media.discordapp.net')
}
catch { $pinsNow = @() }
$diag = Get-Diagnostics -Names $Hosts -Pinned $pinsNow

# ---------- do the pinned addresses still work? ----------
# The bypass is already up, so this is what Discord will actually see. It only
# decides whether hosts has to be rewritten; the file is used to start the
# bypass every day, so a healthy check must never stop it from doing that.
# Every host gets its own decision: a working host is not pinned, a broken one is
# pinned only when an alternative address actually answers for that host.
$needFix = $true
$hostsState = 'unchanged'
$hostsChanged = $false
$stillBroken = ''
$hostPlan = New-Object System.Collections.Generic.List[object]
$deadHosts = @()
$partialHosts = @()
$stalePins = $false
if ($isSystemFile -and -not $Force) {
    $currentHosts = Get-HostsText -Path $HostsFile
    foreach ($name in $Hosts) {
        # Evidence, not one sample: every A-address gets its own --resolve, its
        # own connect timeout and its own total timeout. The verdict is "all /
        # some / none", so a DNS order change cannot flip it.
        $probe = Get-HostProbe -Name $name -ConnectTimeoutSec 3 -MaxTimeSec 4

        if ($probe.Total -gt 0) {
            Write-Step ("  {0}: {1} A-address(es) from DNS (hosts ignored)" -f $name, $probe.Total) 'Gray'
            foreach ($row in $probe.Rows) {
                $codeText = '---'
                if ($row.Http) { $codeText = [string]$row.Http }
                $rowColor = 'Yellow'
                if ($row.Ok) { $rowColor = 'Green' }
                Write-Step ("    {0}  code={1}  {2:N3}s  {3}" -f $row.Ip, $codeText, $row.Time, $row.Reason) $rowColor
            }
            $sumColor = 'Yellow'
            if ($probe.State -eq 'working') { $sumColor = 'Green' }
            Write-Step ("  {0}: {1} of {2} answered" -f $name, @($probe.Answered).Count, $probe.Total) $sumColor
        }
        elseif ($probe.State -eq 'nodns') {
            Write-Step ("  {0}: DNS returned no IPv4 address" -f $name) 'Yellow'
        }
        elseif ($probe.State -eq 'nocurl') {
            Write-Step ("  {0}: curl.exe is missing, so its addresses could not be checked" -f $name) 'Yellow'
        }

        if ($probe.State -eq 'working') {
            $old = @(Get-PinnedAddressesForHost -Text $currentHosts.Text -Name $name)
            # A pin is only kept when the address it names is one of the addresses
            # that just answered. A stale pin (a dead test address, an address that
            # rotated away) is the very thing that breaks the name, so it is
            # dropped even though the host itself is healthy.
            $keep = @(Sort-IPv4Addresses -Addresses $old)
            $dropped = @($old | Where-Object { -not (Test-IPv4Address $_) })
            if ($probe.Answered.Count -gt 0) {
                $keep = @(Sort-IPv4Addresses -Addresses @($old | Where-Object { $probe.Answered -contains $_ }))
                $dropped = @($old | Where-Object { $probe.Answered -notcontains $_ })
            }
            if ($dropped.Count -gt 0) {
                $stalePins = $true
                Write-Step ("  {0}: all answered - dropping {1} stale pin(s): {2}" -f
                    $name, $dropped.Count, ($dropped -join ', ')) 'Yellow'
            }
            $hostPlan.Add([pscustomobject]@{ Name = $name; State = 'working'; Addresses = $keep; Failed = @() })
            if ($keep.Count -gt 0 -and $dropped.Count -eq 0) {
                Write-Step ("  {0}: all answered - keeping its existing {1} pin(s)" -f $name, $keep.Count) 'Green'
            }
            elseif ($keep.Count -eq 0) {
                if ($probe.Total -gt 0) {
                    Write-Step ("  {0}: all {1} answered - not pinned" -f $name, $probe.Total) 'Green'
                }
                else {
                    Write-Step ("  {0}: answers normally - not pinned" -f $name) 'Green'
                }
            }
        }
        elseif ($probe.State -eq 'partial') {
            $failedIps = @($probe.Failed | ForEach-Object { $_.Ip })
            $hostPlan.Add([pscustomobject]@{
                Name = $name
                State = 'partial'
                Addresses = @(Sort-IPv4Addresses -Addresses @($probe.Answered))
                Failed = @($probe.Failed)
            })
            $partialHosts += $name
            Write-Step ("  {0}: pinning {1} answered address(es); not answering: {2}" -f
                $name, @($probe.Answered).Count, ($failedIps -join ', ')) 'Green'
        }
        else {
            $deadHosts += $name
            $hostPlan.Add([pscustomobject]@{ Name = $name; State = 'dead'; Addresses = @(); Failed = @($probe.Failed) })
            Write-Step ("  {0}: 0 of {1} answered - checking other addresses" -f $name, $probe.Total) 'Yellow'
        }
    }

    if ($deadHosts.Count -eq 0 -and $partialHosts.Count -eq 0 -and -not $stalePins) {
        $needFix = $false
    }
    elseif ($deadHosts.Count -gt 0) {
        Write-Step ("Not answering at all: {0} - checking other addresses." -f ($deadHosts -join ', ')) 'Yellow'
    }
}
else {
    # No system hosts check (a test file or -Force): decide from the probe only.
    foreach ($name in $Hosts) {
        $hostPlan.Add([pscustomobject]@{ Name = $name; State = 'unchecked'; Addresses = @() })
    }
}

# ---------- fix the hosts (only when needed) ----------
if ($needFix) {

    # ----- find addresses that answer -----
    # Only a host that answered on none of its own addresses needs the range
    # searched. A "some answered" host is pinned to the addresses that answered;
    # a healthy host needs nothing. Skipping the sweep here also keeps the
    # verdict stable: two runs do the same work.
    $alive = @()
    $searchDone = $false
    $firstPassLimit = $sequentialFirstPassLimit
    if ($deadHosts.Count -gt 0 -or -not $isSystemFile -or $Force) {
        $searchDone = $true
        Write-Step ''
        Write-Step 'Probing Cloudflare addresses for the Discord CDN...' 'Gray'

        $probeHost = 'media.discordapp.net'
        if ($deadHosts.Count -gt 0 -and $deadHosts -notcontains $probeHost) {
            $probeHost = $deadHosts[0]
        }

        # ExtraIPs, preferred and resolver addresses come first, so the bounded
        # one-by-one queue never drops them in favour of the hardcoded range.
        $priorityCandidates = @($ExtraIPs) + @($preferred) + @(Get-DnsAddresses -Names @($probeHost))
        $priorityCandidates = @($priorityCandidates | Where-Object { $_ } | Select-Object -Unique)
        $rangeCandidates = @(foreach ($last in 232, 233) {
            foreach ($n in 128..141) { "162.159.$n.$last" }
        })
        $candidates = @($priorityCandidates + @($rangeCandidates | Where-Object { $priorityCandidates -notcontains $_ }) | Select-Object -Unique)
        $firstPassLimit = [Math]::Max($sequentialFirstPassLimit, $priorityCandidates.Count)

        Write-Step ("Probing {0} candidate addresses in parallel - up to 30 s." -f $candidates.Count) 'Gray'
        $alive = @(Get-AliveAddresses -Candidates $candidates -HostName $probeHost -TimeoutSec 6 -Limit $firstPassLimit)

        if ($alive.Count -eq 0 -and (Test-Path -LiteralPath $curlPath)) {
            # A short timeout and a thin line look identical from here, so the first
            # candidates get a second chance with twice the wait before the range
            # is declared dead. The one-by-one path retries only four of them.
            Write-Step ''
            Write-Step 'Nothing yet - trying again with a longer wait (slow connections need it).' 'Gray'
            $retryCount = 12
            if (-not (Test-CurlParallel)) { $retryCount = $sequentialRetryLimit }
            $retry = @($candidates | Select-Object -First $retryCount)
            Write-Step ("Trying the first {0} again with up to 12 s each." -f $retry.Count) 'Gray'
            $alive = @(Get-AliveAddresses -Candidates $retry -HostName $probeHost -TimeoutSec 12 -Wanted 4 -Limit $sequentialRetryLimit)
        }

        if ($alive.Count -eq 0 -and (Test-Path -LiteralPath $curlPath)) {
            # The hardcoded range and the system resolver can both miss a range
            # the world sees. Ask DoH over HTTPS for the same name, keep valid
            # IPv4 addresses that were not probed yet, and test only those.
            $dohAnswers = @(Get-DohAddresses -Name $probeHost | Where-Object { Test-IPv4Address ([string]$_) })
            $dohCandidates = @($dohAnswers | Where-Object { $candidates -notcontains $_ } | Select-Object -Unique)
            if ($dohCandidates.Count -gt 0) {
                Write-Step ("DoH returned {0} new address(es) for {1} - probing them." -f $dohCandidates.Count, $probeHost) 'Gray'
                $alive = @(Get-AliveAddresses -Candidates $dohCandidates -HostName $probeHost -TimeoutSec 6 -Wanted 4 -Limit $sequentialFirstPassLimit)
            }
            else {
                Write-Step ("DoH returned no new address for {0}." -f $probeHost) 'Gray'
            }
        }
    }

    if ($searchDone -and $alive.Count -eq 0 -and (Test-Path -LiteralPath $curlPath)) {
        # Tell the two failures apart instead of blaming the whole Cloudflare range.
        $reason = Get-BlockDiagnosis -Addresses @($candidates | Select-Object -First 3)
        $tcpTarget = ''
        if ($reason -like 'name|*') { $tcpTarget = $reason.Substring(5); $reason = 'name' }

        # One more control probe when the value is not known yet (hosts-only run,
        # or the config loop never ran), so the verdict names the real culprit.
        if (-not $controlState) { $controlState = Test-ControlHost }
        $winwsRunning = Test-Winws
        $bypassActive = $winwsRunning -or ($bypassUp -and -not $DryRun)
        $dryRunNoBypass = $DryRun -and -not $winwsRunning -and [bool]$zapretConfig

        Write-Step ''
        Write-Step 'No address answered.' 'Red'
        foreach ($entry in $hostPlan) {
            if ($entry.State -eq 'dead') {
                Write-Step ("  {0}: no answer normally and no alternative address answered - not pinned" -f $entry.Name) 'Yellow'
            }
        }

        $summaryNext = 'start the current zapret build with its own general.bat; if images still fail, use split tunneling or a proxy for Discord - do not sweep configs at random'
        if ($continueWithVpn) {
            # Every probe went through a tunnel, so the verdicts below would be a
            # lie: the tunnel itself produces exactly these results.
            $summaryNext = 'compare on a direct connection with the VPN off; if media still fail, try another VPN server or another VPN - do not sweep configs at random'
            Write-Step 'The probes ran through the tunnel, so they cannot tell you what your provider blocks.' 'Yellow'
            Write-Step ''
            Write-Step 'What this means:' 'Cyan'
            Write-Step '  - if Discord media work on this VPN, you do not need this fix;' 'Cyan'
            Write-Step '  - if they do not, the tunnel is not helping either: try another server or another VPN;' 'Cyan'
            Write-Step '  - and either way, pinned addresses cannot work inside a tunnel.' 'Cyan'
            Write-Step ''
            Write-Step ('Details: no answer from inside the tunnel ({0}).' -f $vpnNames) 'DarkGray'
        }
        elseif ($reason -eq 'blackhole') {
            # Which of the four blocks is it? Only the port case leaves a way out
            # without a tunnel, so this is worth the half minute it can take.
            Write-Step ''
            Write-Step 'Checking what exactly is blocked - up to half a minute.' 'Gray'
            $ports = Get-PortVerdict -Addresses @($candidates | Select-Object -First 3)

            if ($ports.Kind -eq 'port') {
                $summaryNext = 'set up the local redirect to that port (or a proxy) - another zapret config cannot open a blocked port'
                Write-Step ("Port {0} answers for {1}, but port 443 does not." -f $ports.Port, $ports.Ip) 'Green'
                Write-Step 'So the block is on the port, not on the address or on the name.' 'Yellow'
                Write-Step ''
                Write-Step ("A local redirect 127.0.0.1:443 -> {0}:{1} can carry the images." -f $ports.Ip, $ports.Port) 'Cyan'
                Write-Step 'It needs a small redirect tool running in the background, and this one-shot' 'Cyan'
                Write-Step 'fix deliberately installs nothing like that. Meanwhile: a proxy or a tunnel.' 'Cyan'
            }
            elseif ($ports.Kind -eq 'tls') {
                $summaryNext = 'try another zapret config or a tunnel/proxy for Discord; changing the address or the port cannot fix a block by name'
                Write-Step 'Port 443 accepts TCP, but the TLS handshake is killed.' 'Yellow'
                Write-Step 'That is a block by name: another port or another address cannot help.' 'Yellow'
                Write-Step ''
                Write-Step 'What actually works: another zapret config, or a tunnel/proxy for Discord.' 'Cyan'
            }
            elseif ($ports.Kind -eq 'refused') {
                $summaryNext = 'allow curl.exe and PowerShell in the firewall and check the antivirus log, then run this file again'
                Write-Step 'The machine refused the connection itself - this is not your provider.' 'Yellow'
                Write-Step 'A local firewall or an antivirus is blocking curl.exe or the port.' 'Yellow'
                Write-Step ''
                Write-Step 'What actually works: allow curl.exe and PowerShell in the firewall, check' 'Cyan'
                Write-Step 'the antivirus log, then run this file again.' 'Cyan'
            }
            else {
                $summaryNext = 'use split tunneling or a proxy for Discord; a VPN for the whole PC is the blunt version - do not sweep configs at random'
                Write-Step 'None of them accepted a connection at all. Something on the network drops' 'Yellow'
                Write-Step 'these addresses (or slows them to a standstill), so another address cannot help.' 'Yellow'
                Write-Step ''
                Write-Step 'What actually works: send only Discord through a VPN (split tunneling)' 'Cyan'
                Write-Step 'or set a proxy for Discord. A VPN for the whole PC is the blunt version.' 'Cyan'
            }

            # An antivirus that inspects HTTPS re-signs every certificate with its
            # own root, and that alone can break the handshake to the media hosts.
            $interceptor = Get-TlsInterceptor
            if ($interceptor) {
                Write-Step ''
                Write-Step ("HTTPS here is signed by {0}" -f $interceptor.Issuer) 'Red'
                Write-Step ("(not by a public CA - that is what inspecting {0} looks like)." -f $interceptor.Host) 'Yellow'
                Write-Step 'So a local security product may be the reason, not your provider.' 'Yellow'
                Write-Step 'Turn its HTTPS scanning off for a test and run this file again.' 'Cyan'
            }

            Write-Step ('Details: TCP 443 does not connect to {0}.' -f (($candidates | Select-Object -First 3) -join ', ')) 'DarkGray'
        }
        else {
            $summaryNext = 'try another zapret config (-ShowConfigs), then a split tunnel or a proxy for Discord'
            if ($dryRunNoBypass) {
                $cfgLeaf = Split-Path -Leaf $zapretConfig
                $summaryNext = ("run this file without -DryRun so it can start and test {0}; then use split tunneling or a proxy for Discord" -f $cfgLeaf)
                Write-Step ("The bypass was not started in this dry run - a real run would try {0}." -f $cfgLeaf) 'Yellow'
                Write-Step 'So this result says nothing about whether the config works.' 'Yellow'
            }
            elseif ($controlState -eq 'ok') {
                Write-Step 'Discord itself loads through the bypass, but every connection to' 'Yellow'
                Write-Step 'media.discordapp.net is cut off. The block is on the media hosts by name,' 'Yellow'
                Write-Step 'not on the address, so changing addresses cannot fix it.' 'Yellow'
            }
            elseif ($controlState -eq 'fail' -and $bypassActive) {
                Write-Step 'The addresses answer, but Discord does not load through the running bypass' 'Yellow'
                Write-Step 'at all (discord.com fails too), so the media hosts fail for the same reason.' 'Yellow'
                Write-Step 'This DPI is simply not being beaten by the config that is running.' 'Yellow'
            }
            else {
                Write-Step 'The addresses answer, but Discord does not load at all here: even discord.com' 'Yellow'
                Write-Step 'fails. So it is not about the addresses - nothing is getting past this DPI,' 'Yellow'
                Write-Step 'and the media hosts fail for the same reason.' 'Yellow'
            }

            if ($bypassUp -and -not $DryRun) {
                $cfgName = 'the current config'
                if ($bypassConfig) { $cfgName = Split-Path -Leaf $bypassConfig }
                Write-Step ("Running config: {0}." -f $cfgName) 'Gray'
            }

            Write-Step ''
            Write-Step 'Next steps, easiest first:' 'Cyan'
            if ($dryRunNoBypass) {
                Write-Step ("  1. run this file without -DryRun so it can start and test {0}" -f (Split-Path -Leaf $zapretConfig)) 'Cyan'
                Write-Step '  2. a VPN with split tunneling for Discord, or a proxy for Discord' 'Cyan'
            }
            else {
                if ($allConfigsTried) {
                    Write-Step '  1. every config was already tried - update zapret to a newer build, then run this file again' 'Cyan'
                }
                else {
                    Write-Step '  1. another zapret config: -ShowConfigs, then -Config "general (ALT...).bat"' 'Cyan'
                }
                Write-Step '  2. a VPN with split tunneling for Discord, or a proxy for Discord' 'Cyan'
            }

            if ($tcpTarget) {
                if ($controlState -eq 'ok') {
                    Write-Step ('Details: TCP 443 to {0} is open; discord.com loads; media.discordapp.net fails.' -f $tcpTarget) 'DarkGray'
                }
                elseif ($controlState -eq 'fail') {
                    Write-Step ('Details: TCP 443 to {0} is open; both discord.com and media.discordapp.net fail.' -f $tcpTarget) 'DarkGray'
                }
                else {
                    Write-Step ('Details: TCP 443 to {0} is open; media.discordapp.net fails (control check unavailable).' -f $tcpTarget) 'DarkGray'
                }
            }
        }

        Write-Step ''
        Write-Step 'hosts was left unchanged - no dead address was pinned.' 'Yellow'
        if ($lastStarted -and -not $bypassUp) {
            Write-Step ("Last started config: {0}. If other sites got slower, start your usual one." -f (Split-Path -Leaf $lastStarted)) 'Gray'
        }
        Write-Diagnostics -Diag $diag -VpnState $vpnState
        $stillBrokenText = 'the Discord media hosts are still blocked'
        if ($dryRunNoBypass) { $stillBrokenText = 'no Discord media address answered during this dry run' }
        Write-Summary -Diag $diag -VpnState $vpnState `
            -HostsState 'unchanged - no dead address was pinned' `
            -StillBroken $stillBrokenText `
            -NextStep $summaryNext
        if ($dryRunNoBypass) {
            Write-Finish 'Done (dry run) - nothing was changed.' 'Cyan' 'done'
            exit 0
        }
        Write-Finish 'Stopped - see Next step above.' 'Red' 'stopped'
        exit 2
    }

    if ($searchDone -and $alive.Count -eq 0) {
        # Only reachable when curl.exe is missing: with curl present the branch
        # above already explained the failure and stopped.
        Write-Step ''
        Write-Step 'curl.exe was not found, so no address could be checked.' 'Red'
        Write-Step 'It ships with Windows 10 1803+ and Windows 11; a security product may hide it.' 'Yellow'

        if (-not $Force) {
            Write-Step ''
            Write-Step 'hosts was left unchanged - nothing is pinned without a check.' 'Yellow'
            Write-Step 'Update Windows, or run this file again with -Force to pin a known-good list.' 'Cyan'
            Write-Diagnostics -Diag $diag -VpnState $vpnState
            Write-Summary -Diag $diag -VpnState $vpnState `
                -HostsState 'unchanged - nothing is pinned without a check' `
                -StillBroken 'nothing could be checked because curl.exe is missing' `
                -NextStep 'restore curl.exe (it ships with Windows 10 1803+), then run this file again'
            Write-Finish 'Stopped - see Next step above.' 'Red' 'stopped'
            exit 2
        }

        $alive = @('162.159.141.232', '162.159.131.233', '162.159.132.233', '162.159.133.233')
        Write-Step '-Force was passed - pinning a known-good list that could not be checked:' 'Yellow'
        Write-Step ("  {0}" -f ($alive -join ', ')) 'Gray'
    }

    # ----- per-host decision: pin only a host that needs it -----
    $pinPlan = @{}
    $pinnedNames = @()
    foreach ($entry in $hostPlan) {
        if ($entry.State -eq 'working') {
            if (@($entry.Addresses).Count -gt 0) {
                $pinPlan[$entry.Name] = @($entry.Addresses)
                $pinnedNames += $entry.Name
            }
            continue
        }

        $matched = @()
        if ($entry.State -eq 'partial') {
            # The per-address probe already answered this: pin exactly the
            # addresses that answered and leave the silent ones alone.
            $matched = @($entry.Addresses)
        }
        elseif ($entry.State -eq 'dead') {
            foreach ($ip in $alive) {
                if ((Test-MediaEndpoint -ResolveTo $ip -HostName $entry.Name -TimeoutSec 8) -eq 'ok') {
                    $matched += $ip
                }
            }
            if ($matched.Count -eq 0) {
                Write-Step ("  {0}: no answer from the first addresses - trying the range for this host" -f $entry.Name) 'Gray'
                Write-Step ("Probing {0} candidate addresses for {1} - up to 30 s." -f @($candidates).Count, $entry.Name) 'Gray'
                $matched = @(Get-AliveAddresses -Candidates $candidates -HostName $entry.Name -TimeoutSec 6 -Wanted 4 -Limit $firstPassLimit)
            }
        }
        else {
            # The system hosts check was skipped (custom file or -Force): the
            # probe above is the only evidence, so use every address it found.
            $matched = @($alive)
        }

        if ($matched.Count -gt 0) {
            # One set of addresses must always produce the same block text: sort
            # by IP, not by the order DNS happened to answer.
            $matched = @(Sort-IPv4Addresses -Addresses $matched)
            $entry.Addresses = @($matched)
            $pinPlan[$entry.Name] = @($matched)
            $pinnedNames += $entry.Name
            if ($entry.State -ne 'partial') {
                Write-Step ("  {0}: no answer without a pin - pinning {1} address(es)" -f $entry.Name, $matched.Count) 'Green'
            }
        }
        else {
            Write-Step ("  {0}: no answer without a pin and no alternative address answered - not pinned" -f $entry.Name) 'Yellow'
        }
    }

    # ----- write hosts -----
    $current = Get-HostsText -Path $HostsFile
    $clean = (Get-TextWithoutPin $current.Text).TrimEnd("`r", "`n")

    $pinUsed = @()
    foreach ($name in $Hosts) {
        if (-not $pinPlan.ContainsKey($name)) { continue }
        $pinUsed += @($pinPlan[$name])
    }
    $pinUsed = @($pinUsed | Select-Object -Unique)

    if ($pinUsed.Count -gt 0) {
        Write-Step ''
        Write-Step ("Using these addresses: {0}" -f ($pinUsed -join ', ')) 'Green'
    }
    else {
        Write-Step ''
        Write-Step 'No pin is needed - the old block is removed.' 'Green'
    }

    $newText = $clean + "`r`n"
    if ($pinUsed.Count -gt 0) {
        $block = @($pinStart)
        foreach ($name in $Hosts) {
            if (-not $pinPlan.ContainsKey($name)) { continue }
            foreach ($ip in @(Sort-IPv4Addresses -Addresses $pinPlan[$name])) { $block += "$ip $name" }
        }
        $block += $pinEnd
        $newText = $clean + "`r`n`r`n" + ($block -join "`r`n") + "`r`n"
    }

    if ($DryRun) {
        $hostsState = 'dry run - nothing was written'
        Write-Step ''
        Write-Step '--- resulting hosts (dry run, nothing written) ---' 'DarkGray'
        Write-Step $newText
    }
    elseif ($newText -eq $current.Text) {
        $hostsState = 'unchanged - the block was already correct'
        Write-Step 'The address list is already correct - nothing to change.' 'Green'
    }
    else {
        try {
            $backup = Save-HostsText -Path $HostsFile -Text $newText -Kind $current.Kind
            & ipconfig /flushdns | Out-Null

            # The write is verified, not assumed: a security product can accept it
            # and then restore the old file a moment later.
            $written = Get-HostsText -Path $HostsFile
            $pinsLanded = $true
            if ($pinUsed.Count -gt 0) {
                $pinsLanded = [bool]($written.Text.Contains($pinStart) -and $written.Text.Contains($pinEnd))
            }
            else {
                # Nothing had to be pinned: the old block must be gone, or a
                # security product put the stale pins back behind the write.
                $pinsLanded = -not ($written.Text -match ('(?i)' + [regex]::Escape($pinStart)) -or
                    $written.Text -match ('(?i)' + [regex]::Escape($pinEnd)))
            }
            foreach ($name in $pinnedNames) {
                if (-not (Test-PinBlock -Text $written.Text -Names @($name) -Addresses @($pinPlan[$name]))) {
                    $pinsLanded = $false
                    break
                }
            }
            if (-not $pinsLanded) {
                Write-Step ''
                Write-Step 'The address list disappeared right after it was written.' 'Red'
                Write-Step 'Something protects the hosts file (an antivirus or "Controlled folder access"),' 'Red'
                Write-Step 'so the fix cannot stay. Allow the change and run this file again.' 'Yellow'
                Write-Step ("Backup of the file before the write: {0}" -f $backup) 'Gray'
                Write-Finish 'Stopped - see Next step above.' 'Red' 'stopped'
                exit 1
            }

            # The check above proves the text landed. This proves the name, through
            # hosts, reaches a node that serves it, and that every pinned address
            # serves it too. On the missing-attachment path a node counts as
            # serving the name only for HTTP 2xx/3xx/4xx except 403/421; a refusal,
            # a 5xx and no answer all fail the run without removing the block.
            # The root path is not used for this: the CDN answers 403 on / even
            # when it serves the host. Discord itself answers 404 there, a node
            # that refuses the name answers 403/421.
            if ($isSystemFile -and -not $DryRun -and (Test-Path -LiteralPath $curlPath)) {
                $unserved = @()
                foreach ($name in $pinnedNames) {
                    Write-Step ("  checking {0} through hosts (up to 8 s)" -f $name) 'Gray'
                    $probe = Get-HttpsProbe -HostName $name -TimeoutSec 8 -Path '/attachments/0/0/probe.png'
                    $why = Get-PostWriteFailure -Probe $probe
                    if ($why) {
                        $unserved += ("{0} ({1})" -f $name, $why)
                        continue
                    }
                    foreach ($ip in @($pinPlan[$name])) {
                        Write-Step ("  checking {0} via {1} (up to 8 s)" -f $name, $ip) 'Gray'
                        $addressProbe = Get-HttpsProbe -ResolveTo $ip -HostName $name -TimeoutSec 8 -Path '/attachments/0/0/probe.png'
                        $addressWhy = Get-PostWriteFailure -Probe $addressProbe
                        if ($addressWhy) {
                            $unserved += ("{0} via {1} ({2})" -f $name, $ip, $addressWhy)
                        }
                    }
                }

                if ($unserved.Count -gt 0) {
                    Write-Step ''
                    Write-Step 'The addresses are in hosts, but the names do not answer through them:' 'Red'
                    foreach ($item in $unserved) { Write-Step ("  {0}" -f $item) 'Red' }
                    Write-Step 'Pinning an address that does not serve the name would leave images' 'Yellow'
                    Write-Step 'broken, so this run is not a success. Run this file again - the' 'Yellow'
                    Write-Step 'addresses rotate - and if it repeats, the pins are not on the path:' 'Yellow'
                    Write-Step 'check that the VPN is off and the bypass is running.' 'Yellow'
                    Write-Step ("Backup of the file before the write: {0}" -f $backup) 'Gray'
                    Write-Step 'Undo: remove-pins.bat' 'Gray'
                    Write-Finish 'Stopped - see Next step above.' 'Red' 'stopped'
                    exit 1
                }
            }

            Write-Step "Address list updated. Backup: $backup" 'Green'
            Write-Step 'DNS cache cleared.' 'Green'
            $hostsChanged = $true

            $pinParts = @()
            $pinTotal = 0
            foreach ($name in $pinnedNames) {
                $count = @($pinPlan[$name]).Count
                $pinTotal += $count
                $pinParts += ("{0} ({1})" -f $name, $count)
            }
            if ($pinTotal -gt 0) {
                $hostsState = ("pinned {0} address(es) for {1}" -f $pinTotal, ($pinParts -join ', '))
            }
            else {
                $hostsState = 'no pins needed - the old block was removed'
            }
        }
        catch {
            Write-Step ''
            Write-Step "Could not write hosts: $($_.Exception.Message)" 'Red'
            Write-Step 'Usually Microsoft Defender "Controlled folder access" - allow the change for a minute.' 'Yellow'
            Write-Finish 'Stopped - see Next step above.' 'Red' 'stopped'
            exit 1
        }
    }
}
else {
    $current = Get-HostsText -Path $HostsFile
    $pinState = 'no'
    if ($current.Text -match [regex]::Escape($pinStart)) { $pinState = 'yes' }
    $hostsState = 'left as is - every host already answers'

    Write-Step ''
    Write-Step 'All Discord media hosts answer - the pins are fine, hosts left as is.' 'Green'
    Write-Step ("  hosts pins:      {0}" -f $pinState) 'DarkGray'
    Write-Step ''
    if (Test-Winws) {
        Write-Step 'The bypass is up and the pins are fine - Discord is ready.' 'Cyan'
    }
    else {
        Write-Step 'The pins are fine, but zapret is not running - start it the way you usually do if you need the bypass.' 'Cyan'
    }
    Write-Step 'This file is not a Discord launcher: open Discord from its usual shortcut.' 'Cyan'

    # The exact trap this branch can hide: everything is healthy, the client is
    # open, and it still shows broken images because it keeps its old addresses
    # and connections. Say that out loud instead of hoping for the README.
    $running = @(Get-RunningDiscordClient)
    $restartPlanned = $RestartDiscord -or $bypassChanged
    if ($running.Count -gt 0) {
        Write-Step ''
        if ($NoRestart) {
            Write-Step ("Discord is running ({0}) and keeps its old addresses until it is" -f ($running -join ', ')) 'Yellow'
            Write-Step 'restarted. -NoRestart was passed, so it was left alone; close it' 'Yellow'
            Write-Step 'completely (tray icon too) if images stay broken.' 'Yellow'
        }
        elseif ($restartPlanned -and $DryRun) {
            Write-Step ("Dry run: Discord is running ({0}) and would be restarted." -f ($running -join ', ')) 'Yellow'
        }
        elseif ($restartPlanned) {
            Write-Step ("Discord is running ({0}) - it will be restarted so it picks this up." -f ($running -join ', ')) 'Yellow'
        }
        else {
            Write-Step ("Discord is running ({0}) - it keeps its old addresses until it is" -f ($running -join ', ')) 'Yellow'
            Write-Step 'restarted. Close it completely (tray icon too) and open it again,' 'Yellow'
            Write-Step 'or run this file with -RestartDiscord.' 'Yellow'
        }
    }
    Write-Step 'To re-probe and re-pin anyway, run this file with -Force.' 'DarkGray'
}

# ---------- restart Discord (only when it has something new to pick up) ----------
# A running client keeps its resolved addresses and open connections: neither a
# rewritten hosts file nor a replaced bypass is picked up until the process
# restarts. Closing to the tray is not a restart. So restart only for a reason,
# and never launch a client that was not running.
$restartReason = ''
if ($RestartDiscord) { $restartReason = 'requested' }
elseif ($hostsChanged) { $restartReason = 'hosts' }
elseif ($bypassChanged) { $restartReason = 'bypass' }

if ($restartReason -and -not ($NoRestart -or $DryRun)) {
    Restart-DiscordClient -Reason $restartReason
}

# The report block is computed from the per-host decisions, not from the pins
# alone: a host that got no address is the one that is still broken.
$brokenParts = @()
$partialFailedParts = @()
foreach ($entry in $hostPlan) {
    if ($entry.State -eq 'partial') {
        $failedIps = @($entry.Failed | ForEach-Object { $_.Ip } | Where-Object { $_ })
        if ($failedIps.Count -gt 0) {
            $partialFailedParts += ("{0} ({1})" -f $entry.Name, ($failedIps -join ', '))
        }
    }
    if ($entry.State -ne 'working' -and @($entry.Addresses).Count -eq 0) {
        $brokenParts += $entry.Name
    }
}
if ($brokenParts.Count -gt 0) {
    $stillBroken = ('not pinned (no address answered): ' + ($brokenParts -join ', '))
}
elseif ($partialFailedParts.Count -gt 0) {
    $stillBroken = ('pinned, but some addresses did not answer: ' + ($partialFailedParts -join '; '))
}
elseif ($hostsState -like 'pinned*' -and -not (Test-Winws)) {
    $stillBroken = 'the bypass is not running, so the pins alone may not be enough'
}
else {
    $stillBroken = 'nothing known - the pinned names answer through a live address'
}

if ($DryRun) {
    Write-Diagnostics -Diag $diag -VpnState $vpnState
    Write-Summary -Diag $diag -VpnState $vpnState -HostsState $hostsState `
        -StillBroken $stillBroken `
        -NextStep 'run this file without -DryRun to apply the result'
    Write-Finish 'Done (dry run) - nothing was changed.' 'Cyan' 'done'
    return
}

if (Test-Winws) {
    Write-Step ''
    Write-Step 'IMPORTANT: do not close the minimized zapret window.' 'Red'
    Write-Step 'It keeps the bypass running - closing it breaks Discord media again.' 'Red'
}
else {
    Write-Step ''
    if ($hostsState -like 'no pins*') {
        Write-Step 'zapret is not running - start the bypass if images need it.' 'Yellow'
    }
    else {
        Write-Step 'zapret is not running - the pins stay in hosts, but start the bypass if images need it.' 'Yellow'
    }
}
Write-Step ''
if ($bypassConfig) {
    Write-Step ("Bypass config in use: {0} (remembered for the next run)." -f (Split-Path -Leaf $bypassConfig)) 'Green'
}

if ($hostsState -like 'no pins*') {
    Write-Step 'The hosts file has no pins: the names answered without one, so nothing was forced.' 'Green'
}
else {
    Write-Step 'The pinned addresses stay in the hosts file, so they keep working after a reboot.' 'Green'
}
Write-Step 'Everyday use: start zapret the way you always did (general.bat or your shortcut),' 'Cyan'
Write-Step 'then open Discord from its normal shortcut. You do not need this file every day.' 'Cyan'
Write-Step 'Run this file again only when Discord images break: it re-probes and re-pins.' 'Gray'
Write-Step 'Want the bypass checked on every start? Start zapret with this file instead:' 'Cyan'
Write-Step 'it picks a working config by itself and re-pins if the addresses rotate.' 'Cyan'
Write-Step 'That start is a little slower (1-3 minutes) - the check runs every time.' 'DarkGray'
Write-Step 'A VPN must be off for Discord: this fix needs a direct connection with zapret.' 'Yellow'
Write-Step 'Undo any time: remove-pins.bat' 'DarkGray'
Write-Step 'Nothing stays running in the background: no service, no scheduled task, no autostart.' 'DarkGray'

# The one block a person actually reads: findings, what hosts now holds, what is
# still broken, and the single next step. A failed sweep is not an invitation to
# try configs at random.
Write-Diagnostics -Diag $diag -VpnState $vpnState
$nextStep = 'open Discord; if images are still broken, close it completely and reopen it'
if ($brokenParts.Count -gt 0) {
    $nextStep = 'start the current zapret build with its own general.bat; if images still fail, send only Discord through a VPN or a proxy - do not sweep configs at random'
}
elseif (-not (Test-Winws)) {
    $nextStep = 'start zapret the way you usually do, then open Discord'
}
Write-Summary -Diag $diag -VpnState $vpnState -HostsState $hostsState `
    -StillBroken $stillBroken -NextStep $nextStep
Write-Finish 'Done - you can close this window.' 'Green' 'done'

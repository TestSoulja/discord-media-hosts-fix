$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$srcPath = Join-Path $root 'fix-discord-media.ps1'
$src = [IO.File]::ReadAllText($srcPath)
$testRoot = Join-Path ([IO.Path]::GetTempPath()) 'discord-media-hosts-fix-tests'
Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Path $testRoot -Force | Out-Null

# The script remembers its last working config in
# %LOCALAPPDATA%\discord-media-hosts-fix\last-config.txt. Every test child
# (powershell, cmd and .bat) must write only inside $testRoot; the real user
# file is read here once, before the override, and only compared afterwards.
$script:realLocalAppData = $env:LOCALAPPDATA
$script:realLastConfigPath = ''
if ($script:realLocalAppData) {
    $script:realLastConfigPath = Join-Path (Join-Path $script:realLocalAppData 'discord-media-hosts-fix') 'last-config.txt'
}
$script:realLastConfigExists = $false
$script:realLastConfigHash = ''
$script:realLastConfigTime = ''
if ($script:realLastConfigPath -and (Test-Path -LiteralPath $script:realLastConfigPath)) {
    $script:realLastConfigExists = $true
    $script:realLastConfigHash = (Get-FileHash -LiteralPath $script:realLastConfigPath -Algorithm SHA256).Hash
    $script:realLastConfigTime = (Get-Item -LiteralPath $script:realLastConfigPath).LastWriteTimeUtc.ToString('o')
}
$script:testLocalAppData = Join-Path $testRoot 'localappdata'
$script:testAppData = Join-Path $testRoot 'appdata'
New-Item -ItemType Directory -Path $script:testLocalAppData -Force | Out-Null
New-Item -ItemType Directory -Path $script:testAppData -Force | Out-Null
$env:LOCALAPPDATA = $script:testLocalAppData
$env:APPDATA = $script:testAppData

function Test-RealLastConfigUnchanged {
    if (-not $script:realLastConfigPath) { return $true }
    if ($script:realLastConfigExists) {
        if (-not (Test-Path -LiteralPath $script:realLastConfigPath)) { return $false }
        $hash = (Get-FileHash -LiteralPath $script:realLastConfigPath -Algorithm SHA256).Hash
        $time = (Get-Item -LiteralPath $script:realLastConfigPath).LastWriteTimeUtc.ToString('o')
        return ($hash -eq $script:realLastConfigHash -and $time -eq $script:realLastConfigTime)
    }
    return -not (Test-Path -LiteralPath $script:realLastConfigPath)
}

$script:pass = 0
$script:fail = 0
$script:failures = New-Object System.Collections.Generic.List[string]

function Check {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    if ($Ok) {
        $script:pass++
        Write-Host ("PASS  {0}" -f $Name) -ForegroundColor Green
    }
    else {
        $script:fail++
        $script:failures.Add($Name)
        Write-Host ("FAIL  {0}  {1}" -f $Name, $Detail) -ForegroundColor Red
    }
}

Check 'isolation: test children use LOCALAPPDATA and APPDATA inside testRoot' `
    ($env:LOCALAPPDATA -eq $script:testLocalAppData -and
     $env:APPDATA -eq $script:testAppData -and
     $env:LOCALAPPDATA.StartsWith($testRoot, [StringComparison]::OrdinalIgnoreCase) -and
     $env:APPDATA.StartsWith($testRoot, [StringComparison]::OrdinalIgnoreCase)) `
    ("LOCALAPPDATA=$($env:LOCALAPPDATA) APPDATA=$($env:APPDATA)")

# A scripted network: every address in __ALIVE__ answers, everything else times
# out, and a request that does not name an address (the post-write check through
# hosts) answers __THROUGH__. Both call shapes are supported - the single-URL one
# and the --parallel batch - so the real probing code runs unmodified.
$fakeCurl = @'
function Invoke-CurlRaw {
    param([string[]]$CurlArgs)
    $all = ($CurlArgs -join ' ')
    $alive = @(__ALIVE__)
    $drop = @(__DROP__)
    $bad = @(__BAD__)
    $badCode = '__BADCODE__'
    $global:LASTEXITCODE = 0
    if ('__ARGVLOG__' -ne '') {
        foreach ($a in $CurlArgs) { Add-Content -LiteralPath '__ARGVLOG__' -Value (ConvertTo-Json -Compress $a) -Encoding UTF8 }
    }
    if ($all -match '--version') { return @('curl 8.22.0 (Windows) libcurl/8.22.0') }

    $ips = @([regex]::Matches($all, 'probe=([0-9.]+)') | ForEach-Object { $_.Groups[1].Value })
    if ($ips.Count -eq 0) {
        $m = [regex]::Match($all, ':443:([0-9.]+)')
        if ($m.Success) { $ips = @($m.Groups[1].Value) }
    }

    if ($all -match '--parallel') {
        $lines = @()
        $ok = 0
        foreach ($ip in $ips) {
            if ($drop -contains $ip) { continue }
            if ($alive -contains $ip) {
                $ok++
                $lines += "200 0.010 0.040 https://media.discordapp.net/?probe=$ip"
            }
            else {
                $lines += "000 0.000000 0.000000 https://media.discordapp.net/?probe=$ip"
            }
        }
        if ($ok -eq 0) { $global:LASTEXITCODE = 28 }
        if ('__GLUE__' -eq 'yes') { return @(($lines -join '')) }
        return $lines
    }

    if ($ips.Count -eq 0) {
        $code = '__THROUGH__'
        # The post-write check asks for a missing attachment, because the CDN
        # answers 403 on the bare root even when it serves the name. A node that
        # refuses the name answers 403/421 on that path too, so __PATHCODE__
        # defaults to the same value as __THROUGH__.
        if ($all -match '/attachments/0/0/probe\.png' -and '__PATHCODE__' -ne '') { $code = '__PATHCODE__' }
        if ($code -eq '000') { $global:LASTEXITCODE = 28 }
        return @($code)
    }

    # The per-address probe asks curl for four fields. Answer in that shape so
    # the real parser is exercised, not a test-only branch.
    if ($all -match 'time_appconnect') {
        if ($alive -contains $ips[0]) { $global:LASTEXITCODE = 0; return @('200 0.010 0.040 0.120') }
        $global:LASTEXITCODE = 28
        return @('000 4.000 0.000 0.000')
    }

    if ($bad -contains $ips[0]) {
        if ($badCode -eq '000') { $global:LASTEXITCODE = 28; return @('000') }
        $global:LASTEXITCODE = 0
        return @($badCode)
    }
    if ($alive -contains $ips[0]) { $global:LASTEXITCODE = 0; return @('200') }
    $global:LASTEXITCODE = 28
    return @('000')
}
'@

function New-Variant {
    param(
        [string]$Name,
        [switch]$SystemFile,
        [string]$Media = 'ok',
        [string]$Runner = "@('Discord')",
        [switch]$ForceBypass,
        [switch]$AliveStub,
        [switch]$AliveEmpty,
        [switch]$VpnStub,
        [switch]$NoCurl,
        [switch]$RevertHosts,
        [switch]$FastWinwsWait,
        [switch]$NoWinws,
        [string]$ExtraStubs = '',
        [switch]$FakeProbes,
        [switch]$NoParallel,
        [switch]$RealProbes,
        [string[]]$AliveIps = @(),
        [string]$ThroughCode = '200',
        [string]$PathCode = '',
        [string[]]$DnsIps = @(),
        [string[]]$DohIps = @(),
        [string]$ArgvLog = '',
        [string[]]$DropIps = @(),
        [string[]]$BadAddressIps = @(),
        [string]$BadAddressCode = '503',
        [switch]$GlueLines,
        [string[]]$ZapretProcesses = @(),
        [switch]$WinwsAfterStart,
        [switch]$RealHostProbe,
        [string]$StartMarker = '',
        [switch]$NotAdmin,
        [switch]$RealDnsDiagnosis,
        [switch]$FailHostsWrite,
        [string]$DefaultHosts = ''
    )

    $code = $src
    if ($SystemFile) {
        $code = $code.Replace(
            '$isSystemFile = ([IO.Path]::GetFullPath($HostsFile) -eq [IO.Path]::GetFullPath($systemHosts))',
            '$isSystemFile = $true')
    }
    if ($DefaultHosts) {
        $hostsLiteral = $DefaultHosts.Replace("'", "''")
        $defaultHostsLine = '[string]$HostsFile = (Join-Path $env:SystemRoot ''System32\drivers\etc\hosts''),'
        if (-not $code.Contains($defaultHostsLine)) {
            throw ("Test harness failed to find the HostsFile default in '{0}'." -f $Name)
        }
        $code = $code.Replace($defaultHostsLine, ("[string]`$HostsFile = '{0}'," -f $hostsLiteral))
    }
    $adminExpression = '$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)'
    if ($NotAdmin) { $code = $code.Replace($adminExpression, '$false') }
    else { $code = $code.Replace($adminExpression, '$true') }
    # Stub the stop of a running client whatever the indentation is, then make
    # sure nothing that could kill a real process survived into the variant.
    $stopPattern = '(?m)^[ \t]*Get-Process -Name \$name -ErrorAction SilentlyContinue \| Stop-Process -Force -ErrorAction SilentlyContinue'
    $code = [regex]::Replace($code, $stopPattern, {
        param($m)
        $indent = $m.Value.Substring(0, $m.Value.Length - $m.Value.TrimStart().Length)
        $indent + 'Write-Host ("[test] stop {0}" -f $name) -ForegroundColor DarkGray'
    }.GetNewClosure())
    if ($code -match '\| Stop-Process') {
        throw ("Test harness failed to stub the client restart in '{0}' - refusing to run it." -f $Name)
    }
    $code = $code.Replace(
        '& ipconfig /flushdns | Out-Null',
        'Write-Host ''[test] dns flush skipped'' -ForegroundColor DarkGray')
    if ($ForceBypass) {
        $code = $code.Replace(
            '$bypassChanged = [bool]($lastStarted -and $bypassUp)',
            '$bypassChanged = $true')
    }
    if ($NoCurl) {
        $code = $code.Replace(
            '$curlPath     = Join-Path $env:SystemRoot ''System32\curl.exe''',
            '$curlPath     = Join-Path $env:TEMP ''no-such-curl.exe''')
        if ($code.Contains("'System32\curl.exe'")) {
            throw ("Test harness failed to hide curl.exe in '{0}' - refusing to run it." -f $Name)
        }
    }
    if ($FastWinwsWait) {
        $code = $code.Replace('$bypassStartWaitSec = 40', '$bypassStartWaitSec = 1')
    }

    $stubs = @"
function Test-MediaEndpoint { param([string]`$ResolveTo = '', [string]`$HostName = 'media.discordapp.net', [int]`$TimeoutSec = 8) return '$Media' }
function Get-RunningDiscordClient { return $Runner }
function Start-Discord { param([string[]]`$Names) Write-Host ("[test] start {0}" -f (`$Names -join ',')) -ForegroundColor DarkGray; return `$Names.Count }
function Test-ControlHost { param([string]`$HostName = 'discord.com', [int]`$TimeoutSec = 8) return 'ok' }
function Stop-Winws { Write-Host '[test] winws stop skipped' -ForegroundColor DarkGray }
function Get-VpnDefaultRoute { return `$null }
function Get-VpnAdapters { return @() }
function Get-PortVerdict { param([string[]]`$Addresses, [string]`$HostName = 'media.discordapp.net', [int]`$TimeoutSec = 5) return @{ Kind = 'ip'; Port = 0; Ip = ''; Detail = '' } }
function Get-BlockDiagnosis { param([string[]]`$Addresses, [int]`$TimeoutMs = 6000) return 'blackhole' }
function Get-TlsIssuer { param([string]`$HostName = 'discord.com', [int]`$Port = 443, [int]`$TimeoutMs = 6000) return '' }
function Get-TlsInterceptor { param([string[]]`$HostNames = @('discord.com','example.com')) return `$null }
function Invoke-CurlRaw { param([string[]]`$CurlArgs) `$global:LASTEXITCODE = 0; return @('200') }
function Test-CurlParallel { return `$true }
function Get-DnsAddresses { param([string[]]`$Names = @('media.discordapp.net'), [int]`$Max = 12, [switch]`$DnsOnly) return @() }
function Get-DohAddresses { param([string]`$Name = 'media.discordapp.net', [int]`$TimeoutSec = 6) return @() }
function Get-DnsDiagnosis { param([string]`$Name = 'media.discordapp.net', [string[]]`$Pinned = @()) return [pscustomobject]@{ Name = `$Name; System = @('162.159.141.232'); Doh = @('162.159.141.232'); Verdict = 'match' } }
function Get-Ipv6Diagnosis { param([string[]]`$Names = @('media.discordapp.net'), [int]`$Max = 6) return [pscustomobject]@{ Present = `$false; Answers = `$false; Addresses = @() } }
function Get-SystemProxy { return '' }
function Get-ZapretRunningProcess { return @() }
"@
    if (-not $RealHostProbe) {
        # Existing tests describe a host as ok/dead through Test-MediaEndpoint.
        # The real per-address probe is exercised by the probe tests below, which
        # pass -RealHostProbe and a fake DNS answer.
        $stubs += @"

function Get-HostProbe {
    param([string]`$Name = 'media.discordapp.net', [int]`$ConnectTimeoutSec = 3, [int]`$MaxTimeSec = 4)
    `$verdict = Test-MediaEndpoint -HostName `$Name -TimeoutSec `$MaxTimeSec
    if (`$verdict -eq 'ok') {
        return [pscustomobject]@{ Name = `$Name; Addresses = @(); Rows = @(); Answered = @(); Failed = @(); Total = 0; State = 'working' }
    }
    `$row = [pscustomobject]@{ Ip = '162.159.141.232'; Ok = `$false; Http = ''; Time = 4.0; Exit = 28; Reason = 'timeout' }
    return [pscustomobject]@{ Name = `$Name; Addresses = @('162.159.141.232'); Rows = @(`$row); Answered = @(); Failed = @(`$row); Total = 1; State = 'dead' }
}
"@
    }
    if ($AliveStub) {
        $stubs += @"
function Get-AliveAddresses { param([string[]]`$Candidates, [string]`$HostName = 'media.discordapp.net', [int]`$Limit = 10, [int]`$TimeoutSec = 6, [int]`$Wanted = 4) return @('162.159.141.232','162.159.141.233','162.159.141.234','162.159.141.235') }
"@
    }
    if ($AliveEmpty) {
        $stubs += @"
function Get-AliveAddresses { param([string[]]`$Candidates, [string]`$HostName = 'media.discordapp.net', [int]`$Limit = 10, [int]`$TimeoutSec = 6, [int]`$Wanted = 4) return @() }
"@
    }
    if ($VpnStub) {
        $stubs += @"
function Get-VpnDefaultRoute { return [pscustomobject]@{ Name = 'TestVPN'; InterfaceIndex = 77 } }
function Get-VpnAdapters { return @() }
"@
    }
    if ($RevertHosts) {
        # A hosts file that loses the block again right after the write: the shape
        # of "a security product restored the old file".
        $stubs += "`r`n" + @'
$script:hostsReads = 0
function Get-HostsText { param([string]$Path)
    $script:hostsReads++
    $lines = @()
    if (Test-Path -LiteralPath $Path) { $lines = [IO.File]::ReadAllLines($Path) }
    if ($script:hostsReads -gt 1) {
        $lines = @($lines | Where-Object {
            $_ -notmatch 'discord-media-pin' -and
            $_ -notmatch '^(162\.159\.|media\.discordapp|images-ext)'
        })
    }
    return @{ Text = (($lines -join [Environment]::NewLine) + [Environment]::NewLine); Kind = 'Default' }
}
'@
    }
    if ($ExtraStubs) { $stubs += "`r`n" + $ExtraStubs }
    if ($FakeProbes) {
        $aliveList = (@($AliveIps | ForEach-Object { "'$_'" }) -join ',')
        $dropList = (@($DropIps | ForEach-Object { "'$_'" }) -join ',')
        $glue = if ($GlueLines) { 'yes' } else { 'no' }
        $badList = (@($BadAddressIps | ForEach-Object { "'$_'" }) -join ',')
        $stubs += "`r`n" + $fakeCurl.Replace('__ALIVE__', $aliveList).Replace('__THROUGH__', $ThroughCode).Replace('__PATHCODE__', $PathCode).Replace('__ARGVLOG__', $ArgvLog).Replace('__DROP__', $dropList).Replace('__BAD__', $badList).Replace('__BADCODE__', $BadAddressCode).Replace('__GLUE__', $glue)
    }
    if ($NoParallel) {
        $stubs += "`r`n" + 'function Test-CurlParallel { return $false }'
    }
    if ($DnsIps.Count -gt 0) {
        $dnsList = (@($DnsIps | ForEach-Object { "'$_'" }) -join ',')
        $stubs += "`r`n" + ('function Get-DnsAddresses {{ param([string[]]$Names = @(), [int]$Max = 12, [switch]$DnsOnly) return @({0}) }}' -f $dnsList)
    }
    if ($DohIps.Count -gt 0) {
        $dohList = (@($DohIps | ForEach-Object { "'$_'" }) -join ',')
        $stubs += "`r`n" + ('function Get-DohAddresses {{ param([string]$Name = ''media.discordapp.net'', [int]$TimeoutSec = 6) return @({0}) }}' -f $dohList)
    }
    if ($ZapretProcesses.Count -gt 0) {
        $procList = @($ZapretProcesses | ForEach-Object {
            "[pscustomobject]@{ Id = 4242; ProcessName = '$_' }"
        }) -join ','
        $stubs += "`r`n" + ('function Get-ZapretRunningProcess {{ return @({0}) }}' -f $procList)
    }
    if ($NoWinws) {
        # A zapret folder that passes the folder check but whose binary never
        # starts: what an antivirus leaving the folder intact looks like.
        $stubs += @"
function Test-Winws { return `$false }
function Start-Process { param([string]`$FilePath, [string]`$WorkingDirectory, `$ArgumentList, [switch]`$Verb) }
"@
    }
    if ($WinwsAfterStart) {
        # The bypass is "running" exactly when the bundle's own general.bat has
        # written its marker: proves the .bat is what starts, without the script
        # knowing which exe is inside.
        $stubs += @"

function Test-Winws {
    if (Test-Path -LiteralPath '__MARKER__') { return `$true }
    return `$false
}
"@.Replace('__MARKER__', $StartMarker)
    }
    if ($FailHostsWrite) {
        $stubs += @"

function Save-HostsText { param([string]`$Path, [string]`$Text, [string]`$Kind) throw 'simulated hosts write failure' }
"@
    }

    # A stub defined next to the preconditions is too late for the undo branch:
    # that branch runs before it. Rename the real implementations so a stub is
    # the only definition the script can reach from any call site, and put the
    # stubs right after the parameters.
    $stubTargets = @(
        'Test-MediaEndpoint', 'Get-RunningDiscordClient', 'Start-Discord',
        'Test-ControlHost', 'Stop-Winws', 'Get-VpnDefaultRoute', 'Get-VpnAdapters',
        'Get-AliveAddresses', 'Get-BlockDiagnosis',
        'Get-PortVerdict', 'Get-TlsIssuer', 'Get-TlsInterceptor',
        'Invoke-CurlRaw', 'Test-CurlParallel', 'Get-DnsAddresses',
        'Get-DohAddresses', 'Get-DnsDiagnosis', 'Get-Ipv6Diagnosis', 'Get-SystemProxy',
        'Get-ZapretRunningProcess', 'Get-HostProbe'
    )
    if ($RevertHosts) { $stubTargets += 'Get-HostsText' }
    if ($NoWinws) { $stubTargets += 'Test-Winws' }
    if ($WinwsAfterStart) { $stubTargets += 'Test-Winws' }
    if ($ExtraStubs -match '(?m)^\s*function\s+Test-Winws\b') { $stubTargets += 'Test-Winws' }
    if ($FailHostsWrite) { $stubTargets += 'Save-HostsText' }
    if ($RealHostProbe) { $stubTargets = @($stubTargets | Where-Object { $_ -ne 'Get-HostProbe' }) }
    if ($RealProbes) { $stubTargets = @($stubTargets | Where-Object { $_ -ne 'Test-MediaEndpoint' }) }
    if ($FakeProbes) { $stubTargets = @($stubTargets | Where-Object { $_ -ne 'Get-AliveAddresses' }) }
    if ($RealDnsDiagnosis) { $stubTargets = @($stubTargets | Where-Object { $_ -ne 'Get-DnsDiagnosis' }) }
    foreach ($fn in $stubTargets) {
        $code = $code.Replace(('function {0} {{' -f $fn), ('function {0}-Real {{' -f $fn))
    }
    $anchor = "`$pinEnd   = '# <<< discord-media-pin (auto) <<<'"
    if (-not $code.Contains($anchor)) {
        throw 'Test harness anchor not found - refusing to run.'
    }
    $code = $code.Replace($anchor, $anchor + "`r`n`r`n" + $stubs)
    if (([regex]::Matches($code, '(?m)^function Start-Discord \{')).Count -ne 1) {
        throw ("Test harness cannot isolate Start-Discord in '{0}' - refusing to run it." -f $Name)
    }

    $path = Join-Path $testRoot ("{0}.ps1" -f $Name)
    Set-Content -LiteralPath $path -Value $code -Encoding UTF8
    return $path
}

function Invoke-Script {
    param([string]$Path, [string[]]$Arguments, [switch]$Feed, [string]$InputText = '')
    if ($Feed) {
        # Answering a prompt: the child must get the text on stdin.
        $lines = @($InputText | & powershell -NoProfile -ExecutionPolicy Bypass -File $Path @Arguments 2>&1 |
            ForEach-Object { $_.ToString() })
    }
    else {
        $lines = @(& powershell -NoProfile -ExecutionPolicy Bypass -File $Path @Arguments 2>&1 |
            ForEach-Object { $_.ToString() })
    }
    $exit = $LASTEXITCODE
    return @{ Exit = $exit; Lines = $lines }
}

function Has {
    param([hashtable]$Result, [string]$Needle)
    return [bool](@($Result.Lines | Where-Object { $_.Contains($Needle) }).Count -gt 0)
}

# The last line a person can see, ignoring the blank line the finished run prints
# above its marker.
function Last-NonEmptyLine {
    param([object[]]$Lines)
    $clean = @($Lines | Where-Object { $null -ne $_ -and ([string]$_).Trim() -ne '' })
    if ($clean.Count -eq 0) { return '' }
    return [string]$clean[-1]
}

function New-HostsFile {
    param([string]$Path, [string]$Text, [switch]$Bom)
    $enc = [System.Text.UTF8Encoding]::new([bool]$Bom)
    [IO.File]::WriteAllText($Path, $Text, $enc)
}

function New-FakeZapret {
    param([string]$Name, [string[]]$ExePaths = @('bin\winws2.exe'))
    $dir = Join-Path $testRoot $Name
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $dir 'general.bat') -Value '@echo off' -Encoding ASCII
    foreach ($rel in $ExePaths) {
        $file = Join-Path $dir $rel
        $parent = Split-Path -Parent $file
        if ($parent -and -not (Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        Set-Content -LiteralPath $file -Value '' -Encoding ASCII
    }
    return $dir
}

# A config fixture for the selection and sweep tests: every .bat records its
# launch in trace.log and its name in active.txt, so the tests can prove which
# bundle script was started, in what order, and whether it was stopped. No real
# winws process is involved.
function New-ConfigZapret {
    param([string]$Name, [string[]]$Configs, [string[]]$ExtraFiles = @())
    $dir = Join-Path $testRoot $Name
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Path (Join-Path $dir 'bin') -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $dir 'bin\winws2.exe') -Value '' -Encoding ASCII
    foreach ($cfg in $Configs) {
        $lines = @(
            '@echo off',
            ('echo start {0}>> "%~dp0trace.log"' -f $cfg),
            ('echo {0}> "%~dp0active.txt"' -f $cfg)
        )
        Set-Content -LiteralPath (Join-Path $dir $cfg) -Value $lines -Encoding ASCII
    }
    foreach ($extra in $ExtraFiles) {
        $path = Join-Path $dir $extra
        if (-not (Test-Path -LiteralPath $path)) {
            Set-Content -LiteralPath $path -Value '@echo off' -Encoding ASCII
        }
    }
    return [pscustomobject]@{
        Dir = $dir
        Trace = (Join-Path $dir 'trace.log')
        State = (Join-Path $dir 'active.txt')
    }
}

function Reset-ConfigZapret {
    param($Fixture, [string]$InitialState = '')
    Remove-Item -LiteralPath $Fixture.Trace -ErrorAction SilentlyContinue
    if ($InitialState) {
        Set-Content -LiteralPath $Fixture.State -Value $InitialState -Encoding ASCII
    }
    else {
        Remove-Item -LiteralPath $Fixture.State -ErrorAction SilentlyContinue
    }
}

function Get-ConfigTrace {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return @() }
    return @(Get-Content -LiteralPath $Path |
        Where-Object { $_ -match '^(start|stop)\b' } |
        ForEach-Object { $_.Trim() })
}

function New-ConfigStubs {
    param(
        $Fixture,
        [string]$Winner = '*',
        [string]$Media = 'ok',
        [string]$Control = 'fail',
        [string]$Diagnosis = 'name|162.159.141.232'
    )
    $template = @'
function Start-Sleep {
    param([int]$Seconds = 0, [int]$Milliseconds = 0)
    [System.Threading.Thread]::Sleep(1)
}
function Test-Winws {
    if (-not (Test-Path -LiteralPath '__STATE__')) { return $false }
    $text = ''
    try { $text = ([IO.File]::ReadAllText('__STATE__')).Trim() } catch { return $false }
    return ($text -ne '')
}
function Stop-Winws {
    if (Test-Path -LiteralPath '__STATE__') {
        Remove-Item -LiteralPath '__STATE__' -Force
        Add-Content -LiteralPath '__TRACE__' -Value 'stop' -Encoding ASCII
    }
}
function Test-MediaEndpoint {
    param([string]$ResolveTo = '', [string]$HostName = 'media.discordapp.net', [int]$TimeoutSec = 8)
    $active = ''
    if (Test-Path -LiteralPath '__STATE__') {
        try { $active = ([IO.File]::ReadAllText('__STATE__')).Trim() } catch { $active = '' }
    }
    if ('__WINNER__' -eq '*' -or $active -eq '__WINNER__') { return '__MEDIA__' }
    return 'dead'
}
function Test-ControlHost { param([string]$HostName = 'discord.com', [int]$TimeoutSec = 8) return '__CONTROL__' }
function Get-BlockDiagnosis { param([string[]]$Addresses, [int]$TimeoutMs = 6000) return '__DIAG__' }
function Get-CimInstance { [CmdletBinding()] param([string]$ClassName) return @() }
'@
    $out = $template.Replace('__STATE__', $Fixture.State.Replace("'", "''"))
    $out = $out.Replace('__TRACE__', $Fixture.Trace.Replace("'", "''"))
    $out = $out.Replace('__WINNER__', $Winner.Replace("'", "''"))
    $out = $out.Replace('__MEDIA__', $Media.Replace("'", "''"))
    $out = $out.Replace('__CONTROL__', $Control.Replace("'", "''"))
    $out = $out.Replace('__DIAG__', $Diagnosis.Replace("'", "''"))
    return $out
}

function File-Hash {
    param([string]$Path)
    return (Get-FileHash -Path $Path -Algorithm SHA256).Hash
}

function Count-Lines {
    param([string]$Path, [string]$Pattern)
    $text = [IO.File]::ReadAllText($Path)
    return @($text -split "`r?`n" | Where-Object { $_ -match $Pattern }).Count
}

# GitHub-style heading slug: lowercase, drop punctuation, spaces become hyphens.
function Get-MarkdownHeadingSlug {
    param([string]$Text)
    $slug = $Text.Trim().ToLowerInvariant()
    $slug = $slug -replace '[^\p{L}\p{Nd}_ -]', ''
    $slug = $slug -replace ' ', '-'
    return $slug
}

# Headings outside fenced code blocks, with 1-based line numbers, so the tests
# can assert language order and that every in-page anchor has a target.
function Get-MarkdownHeadings {
    param([string]$Text)
    $headings = New-Object System.Collections.Generic.List[object]
    $inFence = $false
    $lineNo = 0
    foreach ($line in ($Text -split "`r?`n")) {
        $lineNo++
        if ($line -match '^\s*```') { $inFence = -not $inFence; continue }
        if ($inFence) { continue }
        if ($line -match '^(#{1,6})\s+(.*?)\s*$') {
            $level = $matches[1].Length
            $title = $matches[2]
            $headings.Add([pscustomobject]@{
                Line = $lineNo
                Level = $level
                Text = $title
                Slug = (Get-MarkdownHeadingSlug $title)
            })
        }
    }
    return $headings
}

$hosts = Join-Path $testRoot 'hosts.txt'
$plainHosts = "127.0.0.1 localhost`r`n::1 localhost`r`n"

# ---------- static ----------
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($srcPath, [ref]$tokens, [ref]$parseErrors)
Check 'static: parser errors = 0' ($null -eq $parseErrors -or $parseErrors.Count -eq 0) (($parseErrors | ForEach-Object { $_.Message }) -join '; ')

$readme = [IO.File]::ReadAllText((Join-Path $root 'README.md'), [Text.Encoding]::UTF8)
$paramNames = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
$undocumented = @($paramNames | Where-Object { -not $readme.Contains('-' + $_) })
Check 'static: every parameter is in README' ($undocumented.Count -eq 0) ($undocumented -join ', ')

# Comment-based help is what `Get-Help` and a reader see above the code: every
# public parameter from param(...) must be named in that block, not just
# somewhere in the file.
$helpMatch = [regex]::Match($src, '(?s)<#(.*?)#>')
$helpText = if ($helpMatch.Success) { $helpMatch.Groups[1].Value } else { '' }
$undocumentedInHelp = @($paramNames | Where-Object { $helpText -notmatch ('-' + [regex]::Escape($_) + '\b') })
Check 'static: comment-based help documents every parameter' `
    ($helpMatch.Success -and $undocumentedInHelp.Count -eq 0) `
    ("missing=" + ($undocumentedInHelp -join ', '))

# The fix must stay a one-shot run: no service, task, autostart or watcher.
$shipped = @('fix-discord-media.bat', 'fix-discord-media.ps1', 'remove-pins.bat')
$persistence = @(
    'schtasks', 'Register-ScheduledTask', 'CurrentVersion\Run', 'Startup',
    'New-Service', 'Start-Job', 'Register-ObjectEvent', 'Start-ThreadJob',
    'WScript.Shell'
)
foreach ($word in $persistence) {
    $found = @($shipped | Where-Object {
        [IO.File]::ReadAllText((Join-Path $root $_)).Contains($word)
    })
    Check ("static: no '{0}' in the shipped files" -f $word) ($found.Count -eq 0) ($found -join ', ')
}

# The fix names the security software when it interferes; it never weakens it.
foreach ($word in @('Add-MpPreference', 'Set-MpPreference', 'ExclusionPath')) {
    Check ("static: never changes antivirus settings ('{0}')" -f $word) (-not $src.Contains($word))
}

# The failure message must never offer its own bypass again: that is exactly how
# people ended up forcing a run that could not work.
Check 'static: the VPN stop is a choice, not a hidden flag hint' (-not $src.Contains('add -IgnoreVpn'))

# One seam for the network: every curl call goes through Invoke-CurlRaw, so the
# suite can script the network without touching the probing code.
Check 'static: curl is invoked in exactly one place' `
    (([regex]::Matches($src, '& \$curlPath')).Count -eq 1)

# One name table for both zapret generations: exe lookup, process detection and
# the service check must not grow their own literals again.
Check 'static: the binary name table knows zapret 2.0.0 and the old build' `
    ($src.Contains("ExeNames     = @('bin\winws2.exe', 'winws2.exe', 'bin\winws.exe', 'winws.exe')") -and
     $src.Contains("ProcessNames = @('winws2', 'winws')")) `
    'the Get-ZapretBinaryInfo table is missing'
Check 'static: process lookups use the name table, not a literal winws' `
    (-not ($src -match "Get-Process -Name\s+'winws")) `
    'a direct Get-Process -Name ''winws'' literal is back'
Check 'static: -NoRestart aliases the client switch, not the zapret launch' `
    ($src.Contains('if ($NoRestartDiscord) { $NoRestart = $true }') -and
     -not $src.Contains('if ($NoLaunch -or $NoRestartDiscord)')) `
    'the switch normalization is mixed up'

# ---------- version / conflict ----------
$appVersion = [regex]::Match($src, '(?m)^\$AppVersion = ''([0-9]+\.[0-9]+\.[0-9]+)''').Groups[1].Value
Check 'static: AppVersion is a semver' ($appVersion -match '^\d+\.\d+\.\d+$') $appVersion
Check 'static: README names the version' ($readme.Contains("**Version $appVersion**")) $appVersion

# User-facing documentation is Russian first, English below (owner decision
# 2026-12-20). The checks below keep that order, verify both language blocks
# name the version, and make sure every in-page anchor resolves.
$readmeHeadings = @(Get-MarkdownHeadings $readme)
$readmeLines = @($readme -split "`r?`n")
$h1Headings = @($readmeHeadings | Where-Object { $_.Level -eq 1 })
$ruSections = @($readmeHeadings | Where-Object { $_.Level -eq 2 -and $_.Text -match '^[\u0400-\u04FF]+$' })
$enSections = @($readmeHeadings | Where-Object { $_.Level -eq 2 -and $_.Text -eq 'English' })
$ruFirstOk = ($h1Headings.Count -eq 1 -and $h1Headings[0].Line -eq 1 -and
    $h1Headings[0].Text -match '[\u0400-\u04FF]' -and
    $ruSections.Count -eq 1 -and $enSections.Count -eq 1 -and
    $ruSections[0].Line -lt $enSections[0].Line)
Check 'readme: Russian header and section come before English' $ruFirstOk `
    ("h1={0} ru={1} en={2}" -f $h1Headings.Count, $ruSections.Count, $enSections.Count)

$enLine = if ($enSections.Count -eq 1) { $enSections[0].Line } else { 0 }
$ruVersion = [regex]::IsMatch($readme, '(?m)^\*\*[^\r\n*]*[\u0400-\u04FF][^\r\n*]*\s+' + [regex]::Escape($appVersion) + '\*\*')
$enVersion = $readme.Contains("**Version $appVersion**")
$markerLines = @()
for ($i = 0; $i -lt $readmeLines.Count; $i++) {
    if ($readmeLines[$i].Contains("**v$appVersion**")) { $markerLines += ($i + 1) }
}
$ruMarkerOk = @($markerLines | Where-Object { $_ -lt $enLine }).Count -eq 1
$enMarkerOk = @($markerLines | Where-Object { $_ -gt $enLine }).Count -eq 1
Check 'readme: version is named in both language sections' `
    ($ruVersion -and $enVersion -and $ruMarkerOk -and $enMarkerOk -and $enLine -gt 0) `
    ("ruVersion=$ruVersion enVersion=$enVersion markers=$($markerLines -join ',') enLine=$enLine")

$anchorTargets = @()
foreach ($m in [regex]::Matches($readme, '\]\(#([^)]+)\)')) { $anchorTargets += $m.Groups[1].Value }
$readmeSlugs = @($readmeHeadings | ForEach-Object { $_.Slug })
$brokenAnchors = @($anchorTargets | Where-Object { $readmeSlugs -notcontains $_ })
Check 'readme: every in-page anchor resolves to a heading' `
    ($anchorTargets.Count -gt 0 -and $brokenAnchors.Count -eq 0) `
    ("links={0} broken={1}" -f $anchorTargets.Count, ($brokenAnchors -join ', '))

$changelog = [IO.File]::ReadAllText((Join-Path $root 'CHANGELOG.md'), [Text.Encoding]::UTF8)
Check 'static: CHANGELOG has this version' ($changelog.Contains("## [$appVersion]")) $appVersion

# Release notes are built from two sources: the Russian block in
# RELEASE_NOTES.ru.md goes first, the English CHANGELOG section goes below.
$releaseOut = Join-Path $testRoot 'release-out'
$build = Invoke-Script (Join-Path $root 'build-release.ps1') @('-Tag', "v$appVersion", '-OutDir', $releaseOut)
$releaseNotesPath = Join-Path $releaseOut 'release-notes.md'
$releaseZipPath = Join-Path $releaseOut 'discord-media-hosts-fix.zip'
$releaseSumsPath = Join-Path $releaseOut 'SHA256SUMS'
$releaseNotes = if (Test-Path -LiteralPath $releaseNotesPath) { [IO.File]::ReadAllText($releaseNotesPath, [Text.Encoding]::UTF8) } else { '' }
$noteLines = @($releaseNotes -split "`r?`n")
$firstNoteLine = @($noteLines | Where-Object { $_.Trim() -ne '' } | Select-Object -First 1)
$noteFirstOk = ($firstNoteLine.Count -eq 1 -and $firstNoteLine[0] -match '^##\s+[\u0400-\u04FF]+$')
Check 'release notes: matching tag builds archive, checksum and Russian-first notes' `
    ($build.Exit -eq 0 -and (Test-Path -LiteralPath $releaseNotesPath) -and
     (Test-Path -LiteralPath $releaseZipPath) -and (Test-Path -LiteralPath $releaseSumsPath) -and
     $noteFirstOk) `
    ("exit=$($build.Exit) first={0}" -f ($firstNoteLine -join ' '))

$ruNoteLine = 0
$enNoteLine = 0
for ($i = 0; $i -lt $noteLines.Count; $i++) {
    if ($ruNoteLine -eq 0 -and $noteLines[$i] -match '^##\s+[\u0400-\u04FF]+$') { $ruNoteLine = $i + 1 }
    if ($enNoteLine -eq 0 -and $noteLines[$i] -match ('^## \[' + [regex]::Escape($appVersion) + '\]')) { $enNoteLine = $i + 1 }
}
Check 'release notes: English CHANGELOG section follows the Russian block' `
    ($ruNoteLine -gt 0 -and $enNoteLine -gt $ruNoteLine) `
    ("ruLine=$ruNoteLine enLine=$enNoteLine")

$ruBullets = 0
if ($ruNoteLine -gt 0) {
    for ($i = $ruNoteLine; $i -lt $noteLines.Count; $i++) {
        if ($noteLines[$i].Trim() -eq '---') { break }
        if ($noteLines[$i] -match '^\s*-\s+') { $ruBullets++ }
    }
}
Check 'release notes: Russian block has at least one bullet' ($ruBullets -ge 1) ("bullets=$ruBullets")

$badOut = Join-Path $testRoot 'release-out-bad-tag'
# The build writes its refusal to stderr; keep that error from stopping the
# suite while still capturing the exit code.
$oldErrorActionPreference = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$badBuild = Invoke-Script (Join-Path $root 'build-release.ps1') @('-Tag', 'v0.0.0', '-OutDir', $badOut)
$ErrorActionPreference = $oldErrorActionPreference
Check 'release notes: a mismatched tag still fails the build' `
    ($badBuild.Exit -ne 0 -and -not (Test-Path -LiteralPath (Join-Path $badOut 'release-notes.md'))) `
    ("exit=$($badBuild.Exit)")

$r = Invoke-Script $srcPath @('-Version')
Check 'version: exit 0 and prints the AppVersion' ($r.Exit -eq 0 -and (Has $r $appVersion)) ($r.Lines -join ' | ')
Check 'progress: -Version also closes with the Done marker' `
    ((Last-NonEmptyLine $r.Lines) -eq 'Done - you can close this window.') `
    ((Last-NonEmptyLine $r.Lines))

# ---------- the .bat entry point must actually run ----------
# cmd parses a whole parenthesised block before running any of it: one unescaped
# ')' in a message closes the block early and the whole file dies with "then was
# unexpected at this time" (exit 255). Static checks cannot see that, so these
# start the real files through cmd the way a double-click does. stdin is <nul so
# `pause` returns instead of waiting for a key.
function Invoke-Bat {
    param([string]$Directory, [string]$FileName, [string]$Arguments)
    $outFile = Join-Path $Directory 'bat-out.txt'
    Remove-Item -LiteralPath $outFile -ErrorAction SilentlyContinue
    Push-Location $Directory
    try {
        & cmd /c "`"$FileName`" $Arguments <nul > `"$outFile`" 2>&1"
        $code = $LASTEXITCODE
        $text = ''
        if (Test-Path -LiteralPath $outFile) { $text = [IO.File]::ReadAllText($outFile) }
        return @{ Exit = $code; Text = $text }
    }
    finally { Pop-Location }
}

$batVersionDir = Join-Path $testRoot 'bat-version'
New-Item -ItemType Directory -Path $batVersionDir -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $root 'fix-discord-media.bat') -Destination $batVersionDir -Force
Copy-Item -LiteralPath $srcPath -Destination $batVersionDir -Force
$b = Invoke-Bat -Directory $batVersionDir -FileName 'fix-discord-media.bat' -Arguments '-Version'
$bTail = (($b.Text -split "`r?`n" | Where-Object { $_.Trim() }) -join ' | ')
Check 'bat: the entry point starts and prints the version' `
    ($b.Exit -eq 0 -and $b.Text.Contains($appVersion) -and $b.Text -notmatch 'was unexpected') `
    ("exit=$($b.Exit) $bTail")

$batAloneDir = Join-Path $testRoot 'bat-alone'
New-Item -ItemType Directory -Path $batAloneDir -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $root 'fix-discord-media.bat') -Destination $batAloneDir -Force
$b = Invoke-Bat -Directory $batAloneDir -FileName 'fix-discord-media.bat' -Arguments ''
$bTail = (($b.Text -split "`r?`n" | Where-Object { $_.Trim() }) -join ' | ')
Check 'bat: a missing .ps1 is reported, not a cmd parse error' `
    ($b.Exit -eq 1 -and
     $b.Text.Contains('fix-discord-media.ps1 is missing next to this file.') -and
     $b.Text.Contains('restore it from quarantine (or unpack the') -and
     $b.Text.Contains('archive again), then run this file again.') -and
     $b.Text -notmatch 'was unexpected') `
    ("exit=$($b.Exit) $bTail")

$removeAloneDir = Join-Path $testRoot 'bat-remove-alone'
New-Item -ItemType Directory -Path $removeAloneDir -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $root 'remove-pins.bat') -Destination $removeAloneDir -Force
$b = Invoke-Bat -Directory $removeAloneDir -FileName 'remove-pins.bat' -Arguments ''
$bTail = (($b.Text -split "`r?`n" | Where-Object { $_.Trim() }) -join ' | ')
Check 'bat: remove-pins reports a missing .ps1 the same way' `
    ($b.Exit -eq 1 -and
     $b.Text.Contains('fix-discord-media.ps1 is missing next to this file.') -and
     $b.Text -notmatch 'was unexpected') `
    ("exit=$($b.Exit) $bTail")

New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $srcPath @('-NoRestart', '-RestartDiscord', '-HostsFile', $hosts)
Check 'flags: -NoRestart + -RestartDiscord rejected' ($r.Exit -eq 1 -and (Has $r 'not both')) ("exit=$($r.Exit)")
Check 'flags: rejected run changes nothing' ((File-Hash $hosts) -eq $before)

# ---------- zapret and Discord switches are separate ----------
$noLaunch = New-Variant -Name 'no-launch' -AliveStub -Runner "@('Discord')"
$noLaunchDir = New-FakeZapret -Name 'no-launch-zapret' -ExePaths @('bin\winws2.exe')
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $noLaunch @('-ZapretDir', $noLaunchDir, '-HostsFile', $hosts, '-IgnoreVpn', '-NoLaunch')
Check 'switch: -NoLaunch never starts zapret' `
    ($r.Exit -eq 0 -and (Has $r 'launch is disabled by -NoLaunch') -and
     -not (Has $r 'Starting the bypass:') -and -not (Has $r 'Trying config')) `
    ("exit=$($r.Exit)")
Check 'switch: -NoLaunch does not disable the Discord restart' `
    ((Has $r 'Restarting so the new addresses are picked up: Discord') -and (Has $r '[test] stop Discord')) `
    ("exit=$($r.Exit)")

$noRestartDiscord = New-Variant -Name 'no-restart-discord' -SystemFile -Media 'ok' -Runner "@('Discord')"
$r = Invoke-Script $noRestartDiscord @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestartDiscord')
Check 'switch: -NoRestartDiscord leaves the client alone' `
    ($r.Exit -eq 0 -and (Has $r '-NoRestart was passed') -and -not (Has $r '[test] stop Discord')) `
    ("exit=$($r.Exit)")

# ---------- pins fine branch ----------
$pinsOk = New-Variant -Name 'pins-ok' -SystemFile -Media 'ok' -Runner "@('Discord')"
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $pinsOk @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'pins ok: exit 0, warns about the open client' ($r.Exit -eq 0 -and (Has $r 'keeps its old addresses') -and (Has $r '-RestartDiscord')) ("exit=$($r.Exit)")
Check 'pins ok: does not restart anything' (-not (Has $r '[test] stop') -and -not (Has $r '[test] start'))
Check 'pins ok: hosts untouched' ((File-Hash $hosts) -eq $before)

$r = Invoke-Script $pinsOk @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-RestartDiscord')
Check 'pins ok + -RestartDiscord: restarts the client' ($r.Exit -eq 0 -and (Has $r 'will be restarted') -and (Has $r '[test] stop Discord') -and (Has $r '[test] start Discord')) ("exit=$($r.Exit)")
Check 'pins ok + -RestartDiscord: hosts untouched' ((File-Hash $hosts) -eq $before)

$bypass = New-Variant -Name 'pins-bypass' -SystemFile -Media 'ok' -ForceBypass
$r = Invoke-Script $bypass @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'pins ok + bypass changed: restarts with the bypass reason' ($r.Exit -eq 0 -and (Has $r 'reconnects through it') -and (Has $r '[test] stop Discord')) ("exit=$($r.Exit)")

$noClient = New-Variant -Name 'pins-noclient' -SystemFile -Media 'ok' -Runner '@()'
$r = Invoke-Script $noClient @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-RestartDiscord')
Check 'no client: never launches one' ($r.Exit -eq 0 -and (Has $r 'Discord is not running') -and -not (Has $r '[test] start')) ("exit=$($r.Exit)")

$r = Invoke-Script $pinsOk @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'pins ok + -NoRestart: leaves the client alone' ($r.Exit -eq 0 -and (Has $r '-NoRestart was passed') -and -not (Has $r '[test] stop')) ("exit=$($r.Exit)")

$r = Invoke-Script $pinsOk @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-RestartDiscord', '-DryRun')
Check 'pins ok + dry run: says would restart, does not' ($r.Exit -eq 0 -and (Has $r 'would be restarted') -and -not (Has $r '[test] stop')) ("exit=$($r.Exit)")

# ---------- hosts write path ----------
$write = New-Variant -Name 'write' -Media 'dead' -AliveStub -Runner '@()'
New-HostsFile $hosts $plainHosts
$beforeBackups = @(Get-ChildItem -Path ("{0}.bak-*" -f $hosts) -ErrorAction SilentlyContinue).Count
$r = Invoke-Script $write @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'write: reports the update and no dead pins' ($r.Exit -eq 0 -and (Has $r 'Address list updated') -and (Has $r 'no dead address was pinned') -eq $false) ("exit=$($r.Exit)")
Check 'write: says nothing stays running afterwards' (Has $r 'Nothing stays running in the background')
Check 'write: one marked block' ((Count-Lines $hosts '\# >>> discord-media-pin') -eq 1 -and (Count-Lines $hosts '\# <<< discord-media-pin') -eq 1)
$writeHostNames = @('media.discordapp.net', 'images-ext-1.discordapp.net', 'images-ext-2.discordapp.net', 'cdn.discordapp.com')
$writeHostCounts = @($writeHostNames | ForEach-Object { Count-Lines $hosts ([regex]::Escape($_)) })
$writeAddrLines = Count-Lines $hosts '^\d{1,3}(\.\d{1,3}){3} (media|images-ext|cdn)'
Check 'write: 4 hosts are pinned 4 times each (16 address lines)' `
    ($writeAddrLines -eq 16 -and @($writeHostCounts | Where-Object { $_ -ne 4 }).Count -eq 0) `
    ("addressLines=$writeAddrLines perHost=$($writeHostCounts -join ',')")
Check 'write: keeps the existing hosts lines' ((Count-Lines $hosts '127\.0\.0\.1 localhost') -eq 1 -and (Count-Lines $hosts '::1 localhost') -eq 1)
Check 'write: backup created' ((@(Get-ChildItem -Path ("{0}.bak-*" -f $hosts))).Count -eq $beforeBackups + 1)

$afterWrite = File-Hash $hosts
$backupsNow = @(Get-ChildItem -Path ("{0}.bak-*" -f $hosts)).Count
$r = Invoke-Script $write @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'write: second run is idempotent' ($r.Exit -eq 0 -and (Has $r 'already correct') -and (File-Hash $hosts) -eq $afterWrite)
Check 'write: second run creates no backup' ((@(Get-ChildItem -Path ("{0}.bak-*" -f $hosts))).Count -eq $backupsNow)

# A changed pin is a reason to restart: the line names the client, and the
# client really goes through stop/start rather than being left with the old
# addresses. (The happy-path restart is covered separately above.)
$writeClient = New-Variant -Name 'write-client' -Media 'dead' -AliveStub -Runner "@('Discord')"
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $writeClient @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'write: changed pins restart the open client by name' `
    ($r.Exit -eq 0 -and (Has $r 'Restarting so the new addresses are picked up: Discord') -and (Has $r '[test] stop Discord') -and (Has $r '[test] start Discord')) `
    ("exit=$($r.Exit)")

New-HostsFile $hosts $plainHosts
$r = Invoke-Script $write @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Hosts', 'a.test,b.test')
Check 'write: custom -Hosts list is split' ((Count-Lines $hosts 'a\.test') -eq 4 -and (Count-Lines $hosts 'b\.test') -eq 4 -and (Count-Lines $hosts 'media\.discordapp\.net') -eq 0) ("exit=$($r.Exit)")

$cyr = [string]::Join('', @(0x0442, 0x0435, 0x0441, 0x0442 | ForEach-Object { [char]$_ }))
$bomText = "# keep $cyr`r`n127.0.0.1 localhost`r`n"
New-HostsFile $hosts $bomText -Bom
$r = Invoke-Script $write @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
$bytes = [IO.File]::ReadAllBytes($hosts)
$text = [IO.File]::ReadAllText($hosts, [Text.Encoding]::UTF8)
Check 'write: UTF8 BOM hosts keeps its BOM' ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
Check 'write: UTF8 BOM hosts keeps non-ASCII text' ($text.Contains("# keep $cyr"))
Check 'write: UTF8 BOM hosts still gets the block' ((Count-Lines $hosts 'media\.discordapp\.net') -eq 4)

New-HostsFile $hosts $plainHosts
$item = Get-Item -LiteralPath $hosts
$item.IsReadOnly = $true
$r = Invoke-Script $write @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'write: read-only hosts is updated and stays read-only' ($r.Exit -eq 0 -and (Get-Item $hosts).IsReadOnly -and (Count-Lines $hosts 'media\.discordapp\.net') -eq 4) ("exit=$($r.Exit)")
(Get-Item $hosts).IsReadOnly = $false

$stale = "# >>> discord-media-pin (auto) >>>`r`n10.0.0.1 media.discordapp.net`r`n# <<< discord-media-pin (auto) <<<`r`n127.0.0.1 localhost`r`n"
New-HostsFile $hosts $stale
$r = Invoke-Script $write @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'write: replaces an old block instead of duplicating it' ((Count-Lines $hosts '\# >>> discord-media-pin') -eq 1 -and (Count-Lines $hosts '10\.0\.0\.1') -eq 0)
Check 'write: keeps the line after the old block' ((Count-Lines $hosts '127\.0\.0\.1 localhost') -eq 1)

New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $write @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-DryRun')
Check 'write: dry run shows the block, changes nothing' ($r.Exit -eq 0 -and (Has $r 'resulting hosts (dry run') -and (File-Hash $hosts) -eq $before)
Check 'progress: a dry run ends with the dry-run Done marker' `
    ($r.Exit -eq 0 -and (Last-NonEmptyLine $r.Lines) -eq 'Done (dry run) - nothing was changed.') `
    ((Last-NonEmptyLine $r.Lines))

$noAlive = New-Variant -Name 'no-alive' -Media 'dead' -AliveEmpty -Runner '@()'
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $noAlive @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'no alive address: exit 2 and nothing pinned' ($r.Exit -eq 2 -and (Has $r 'hosts was left unchanged') -and (File-Hash $hosts) -eq $before) ("exit=$($r.Exit)")

# ---------- remove ----------
$remove = New-Variant -Name 'remove' -Media 'ok' -Runner '@()'
$withBlock = "# >>> discord-media-pin (auto) >>>`r`n162.159.141.232 media.discordapp.net`r`n# <<< discord-media-pin (auto) <<<`r`n127.0.0.1 localhost`r`n"
New-HostsFile $hosts $withBlock
$r = Invoke-Script $remove @('-Remove', '-HostsFile', $hosts)
Check 'remove: block gone, other lines kept' ($r.Exit -eq 0 -and (Count-Lines $hosts 'discord-media-pin') -eq 0 -and (Count-Lines $hosts '127\.0\.0\.1 localhost') -eq 1) ("exit=$($r.Exit)")
Check 'remove: ends with the pins-removed Done marker' `
    ((Last-NonEmptyLine $r.Lines) -eq 'Done - the pins are removed.') `
    ((Last-NonEmptyLine $r.Lines))
Check 'remove: backup created' ((@(Get-ChildItem -Path ("{0}.bak-*" -f $hosts))).Count -ge 1)

New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $remove @('-Remove', '-DryRun', '-HostsFile', $hosts)
Check 'remove: dry run changes nothing' ($r.Exit -eq 0 -and (File-Hash $hosts) -eq $before)

New-HostsFile $hosts $plainHosts
$r = Invoke-Script $remove @('-Remove', '-HostsFile', $hosts)
Check 'remove: no block reports and exits 0' ($r.Exit -eq 0 -and (Has $r 'No pin block found')) ("exit=$($r.Exit)")

$removeClient = New-Variant -Name 'remove-client' -Media 'ok' -Runner "@('Discord')"
New-HostsFile $hosts $withBlock
$r = Invoke-Script $removeClient @('-Remove', '-HostsFile', $hosts)
Check 'remove: plain run only tells the user to restart' ($r.Exit -eq 0 -and (Has $r 'Restart Discord for the change to take effect') -and -not (Has $r '[test] stop')) ("exit=$($r.Exit)")

New-HostsFile $hosts $withBlock
$r = Invoke-Script $removeClient @('-Remove', '-RestartDiscord', '-HostsFile', $hosts)
Check 'remove + -RestartDiscord: restarts the client' ($r.Exit -eq 0 -and (Has $r 'Restarting Discord as requested') -and (Has $r '[test] stop Discord') -and (Has $r '[test] start Discord')) ("exit=$($r.Exit)")
Check 'remove + -RestartDiscord: block is still gone' ((Count-Lines $hosts 'discord-media-pin') -eq 0)

New-HostsFile $hosts $withBlock
$before = File-Hash $hosts
$r = Invoke-Script $removeClient @('-Remove', '-RestartDiscord', '-DryRun', '-HostsFile', $hosts)
Check 'remove + -RestartDiscord + dry run: says it would, changes nothing' ($r.Exit -eq 0 -and (Has $r 'would be restarted') -and -not (Has $r '[test] stop') -and (File-Hash $hosts) -eq $before) ("exit=$($r.Exit)")

# ---------- VPN ----------
$vpn = New-Variant -Name 'vpn' -SystemFile -Media 'ok' -VpnStub
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $vpn -Arguments @('-NoZapret', '-HostsFile', $hosts)
Check 'vpn: exit 3, nothing changed' ($r.Exit -eq 3 -and (Has $r 'VPN is on') -and (File-Hash $hosts) -eq $before) ("exit=$($r.Exit)")
Check 'vpn: the stop does not advertise the bypass flag' (-not (Has $r '-IgnoreVpn'))

$r = Invoke-Script $vpn -Arguments @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'vpn: -IgnoreVpn continues and says what it measured' ($r.Exit -eq 0 -and (Has $r 'Continuing with the VPN on') -and (Has $r 'goes through that tunnel')) ("exit=$($r.Exit)")

# The choice is only offered by the real entry point (.bat sets the variable),
# and only when a tunnel actually carries the default route.
$env:DISCORD_MEDIA_FIX_MENU = '1'
try {
    New-HostsFile $hosts $plainHosts
    $before = File-Hash $hosts
    $r = Invoke-Script $vpn -Arguments @('-NoZapret', '-HostsFile', $hosts) -Feed -InputText ''
    Check 'vpn menu: Enter picks the classic run' ($r.Exit -eq 3 -and (Has $r 'Classic - stop here') -and (Has $r 'With the VPN on') -and (File-Hash $hosts) -eq $before) ("exit=$($r.Exit)")

    $vpnWrite = New-Variant -Name 'vpn-write' -Media 'dead' -AliveStub -Runner '@()' -VpnStub
    $r = Invoke-Script $vpnWrite -Arguments @('-NoZapret', '-HostsFile', $hosts) -Feed -InputText '2'
    Check 'vpn menu: 2 continues with the VPN on' ($r.Exit -eq 0 -and (Has $r 'Continuing with the VPN on') -and (Count-Lines $hosts '^162\.159\.') -eq 16) ("exit=$($r.Exit)")

    $r = Invoke-Script $vpnWrite -Arguments @('-NoZapret', '-HostsFile', $hosts) -Feed -InputText "x`r`n2"
    Check 'vpn menu: a wrong answer asks again' ($r.Exit -eq 0 -and (Has $r 'Type 1 or 2') -and (Has $r 'Continuing with the VPN on')) ("exit=$($r.Exit)")

    $r = Invoke-Script $vpn -Arguments @('-NoZapret', '-HostsFile', $hosts, '-NoPrompt') -Feed -InputText '2'
    Check 'vpn menu: -NoPrompt never asks' ($r.Exit -eq 3 -and -not (Has $r 'Classic - stop here')) ("exit=$($r.Exit)")

    New-HostsFile $hosts ("# >>> discord-media-pin (auto) >>>`r`n162.159.141.232 media.discordapp.net`r`n# <<< discord-media-pin (auto) <<<`r`n127.0.0.1 localhost`r`n")
    $r = Invoke-Script $vpn -Arguments @('-Remove', '-HostsFile', $hosts) -Feed -InputText ''
    Check 'vpn menu: -Remove never asks and still works' ($r.Exit -eq 0 -and -not (Has $r 'Classic - stop here') -and (Count-Lines $hosts 'discord-media-pin') -eq 0) ("exit=$($r.Exit)")

    # No tunnel: the variable alone must not turn the run into a questionnaire.
    $noVpnMenu = New-Variant -Name 'menu-no-vpn' -SystemFile -Media 'ok' -Runner '@()'
    New-HostsFile $hosts $plainHosts
    $r = Invoke-Script $noVpnMenu -Arguments @('-NoZapret', '-HostsFile', $hosts) -Feed -InputText '2'
    Check 'vpn menu: no VPN means no question' ($r.Exit -eq 0 -and -not (Has $r 'Classic - stop here')) ("exit=$($r.Exit)")
}
finally {
    Remove-Item Env:\DISCORD_MEDIA_FIX_MENU -ErrorAction SilentlyContinue
}

# A failed run through the tunnel must blame the tunnel, not the provider.
$vpnDead = New-Variant -Name 'vpn-dead' -Media 'dead' -AliveEmpty -Runner '@()' -VpnStub
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $vpnDead -Arguments @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'vpn: a failed run through the tunnel names the tunnel, not the provider' ($r.Exit -eq 2 -and (Has $r 'ran through the tunnel') -and -not (Has $r 'None of them accepted a connection')) ("exit=$($r.Exit)")
Check 'vpn: that run still leaves hosts alone' ((File-Hash $hosts) -eq $before)

# ---------- no zapret folder ----------
$noZapret = New-Variant -Name 'no-zapret' -SystemFile -Media 'ok' -Runner '@()'
$r = Invoke-Script $noZapret @('-HostsFile', $hosts, '-IgnoreVpn')
Check 'zapret missing: explains and continues' ($r.Exit -eq 0 -and (Has $r 'No zapret folder next to this file') -and (Has $r 'pins are fine')) ("exit=$($r.Exit)")

# ---------- sweep: a minority of the range answers ----------
# The profile from the issue: most of the range times out, one address deep in
# it answers. Before the widening the sweep stopped at probe eight, ran the
# four-verdict diagnosis and told the person the addresses themselves were cut.
$minority = New-Variant -Name 'sweep-minority' -SystemFile -FakeProbes -RealProbes `
    -AliveIps @('162.159.140.232')
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $minority @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'sweep: one answering address deep in the range is pinned' `
    ($r.Exit -eq 0 -and (Count-Lines $hosts '^162\.159\.140\.232 media\.discordapp\.net') -eq 1) `
    ("exit=$($r.Exit)")
Check 'sweep: a minority profile is not reported as a dead network' `
    (-not (Has $r 'No address answered') -and -not (Has $r 'None of them accepted a connection'))
# The silent majority becomes one line with a count, not one line per address.
# 28 candidates, one alive, so both the count and the single-line shape are
# asserted: a count that drifts means the summary is lying about the sweep.
Check 'sweep: silent addresses are summed up with a count' `
    (Has $r '27 addresses did not answer')

$fallback = New-Variant -Name 'sweep-fallback' -SystemFile -FakeProbes -RealProbes -NoParallel `
    -AliveIps @('162.159.140.232')
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $fallback @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'sweep: an old curl without --parallel still finds it' `
    ($r.Exit -eq 0 -and (Count-Lines $hosts '^162\.159\.140\.232 media\.discordapp\.net') -eq 1) `
    ("exit=$($r.Exit)")
# The empty batch on that path is not silent: the slow route is named, because a
# person watching a five-minute run deserves to know why it is slow.
Check 'sweep: an old curl names the slow path' `
    (Has $r 'this curl has no --parallel - checking one address at a time (slower)')

# A batch that parsed fewer records than it was given must say so, and must not
# turn the missing ones into a minute of one-process-per-address probing.
$partial = New-Variant -Name 'sweep-partial' -SystemFile -FakeProbes -RealProbes -DropIps @('162.159.130.232')
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $partial @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'sweep: a batch that lost a record is counted out loud' `
    ((Has $r 'the parallel probe reported') -and (Has $r 'at most six of the rest are retried one by one')) `
    (($r.Lines | Where-Object { $_ -match 'parallel probe' }) -join '; ')

# A glued response - several records in one line, exactly what the broken 1.10.0
# produced - must yield no keys at all. The greedy parser credited such a line to
# the last address in it, and a wrong attribution is worse than a missing one.
$glued = New-Variant -Name 'sweep-glued' -SystemFile -FakeProbes -RealProbes -GlueLines
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $glued @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'sweep: a glued batch is refused, not guessed' `
    ((Has $r 'the parallel probe reported nothing') -and (Count-Lines $hosts '^162\.159\.') -eq 0) `
    (($r.Lines | Where-Object { $_ -match 'parallel probe' }) -join '; ')

# ---------- old curl: bounded one-by-one queue ----------
# Without --parallel the first pass stops after 20 addresses and the retry after
# 4 (20 x 6 s + 4 x 12 s = 168 s instead of 312 s). The cut is named with real
# counts, and an address after the cap is not probed on that run.
$budget = New-Variant -Name 'sweep-budget' -SystemFile -FakeProbes -RealProbes -NoParallel `
    -AliveIps @('162.159.141.233')
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $budget @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'sweep: old curl stops at the 20-address budget and names the cut' `
    ($r.Exit -eq 2 -and
     (Has $r 'probe budget: checked 20 of 28 addresses one by one, 8 skipped') -and
     (Has $r 'Trying the first 4 again with up to 12 s each.') -and
     (File-Hash $hosts) -eq $before) `
    ("exit=$($r.Exit) " + (($r.Lines | Where-Object { $_ -match 'probe budget|Trying the first' }) -join '; '))

# The parallel path is unchanged: all 28 candidates go through one batch, so an
# answer at the very end is found and no one-by-one budget line appears.
$parallelWide = New-Variant -Name 'sweep-parallel-wide' -SystemFile -FakeProbes -RealProbes `
    -AliveIps @('162.159.141.233')
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $parallelWide @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'sweep: the parallel path is not capped and finds the last address' `
    ($r.Exit -eq 0 -and (Count-Lines $hosts '^162\.159\.141\.233 media\.discordapp\.net') -eq 1 -and
     -not (Has $r 'probe budget:')) `
    ("exit=$($r.Exit)")

# The limited queue must keep -ExtraIPs and resolver answers even when they push
# the queue longer than 20: those come from the user / the resolver, not from
# the hardcoded range guess.
$manyExtras = @(1..21 | ForEach-Object { "203.0.113.$_" }) -join ','
$budgetExtra = New-Variant -Name 'sweep-budget-extra' -SystemFile -FakeProbes -RealProbes -NoParallel `
    -AliveIps @('203.0.113.21')
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $budgetExtra @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force', '-ExtraIPs', $manyExtras)
Check 'sweep: old curl keeps -ExtraIPs inside the limited queue' `
    ($r.Exit -eq 0 -and (Count-Lines $hosts '^203\.0\.113\.21 media\.discordapp\.net') -eq 1) `
    ("exit=$($r.Exit)")

$manyDns = @(1..12 | ForEach-Object { "203.0.113.$_" })
$budgetDns = New-Variant -Name 'sweep-budget-dns' -SystemFile -FakeProbes -RealProbes -NoParallel `
    -AliveIps @('203.0.113.12') -DnsIps $manyDns
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $budgetDns @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'sweep: old curl keeps resolver answers inside the limited queue' `
    ($r.Exit -eq 0 -and (Count-Lines $hosts '^203\.0\.113\.12 media\.discordapp\.net') -eq 1) `
    ("exit=$($r.Exit)")

# ---------- candidates: the resolver is a source too ----------
$dns = New-Variant -Name 'dns-candidates' -SystemFile -FakeProbes -RealProbes `
    -AliveIps @('188.114.97.3') -DnsIps @('188.114.97.3')
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $dns @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'candidates: an address from the resolver is probed and pinned' `
    ($r.Exit -eq 0 -and (Count-Lines $hosts '^188\.114\.97\.3 media\.discordapp\.net') -eq 1) `
    ("exit=$($r.Exit)")

# ---------- DoH fallback: only after the range and resolver found nothing -----
$dohLive = New-Variant -Name 'doh-live' -SystemFile -FakeProbes -RealProbes `
    -AliveIps @('203.0.113.9') -DohIps @('203.0.113.9') -Runner '@()'
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $dohLive @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'doh: an address outside the range from DoH is probed and pinned' `
    ($r.Exit -eq 0 -and
     (Has $r 'DoH returned 1 new address(es) for media.discordapp.net - probing them.') -and
     (Count-Lines $hosts '^203\.0\.113\.9 media\.discordapp\.net') -eq 1) `
    ("exit=$($r.Exit)")

$dohDead = New-Variant -Name 'doh-dead' -SystemFile -FakeProbes -RealProbes `
    -DohIps @('203.0.113.9', '2606:4700::1', 'not-an-ip') -Runner '@()'
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $dohDead @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'doh: a dead answer and non-IPv4 values do not get pinned' `
    ($r.Exit -eq 2 -and
     (Has $r 'DoH returned 1 new address(es) for media.discordapp.net - probing them.') -and
     (Count-Lines $hosts '^203\.0\.113\.9 ') -eq 0 -and
     (File-Hash $hosts) -eq $before) `
    ("exit=$($r.Exit)")

$dohKnown = New-Variant -Name 'doh-known' -SystemFile -FakeProbes -RealProbes `
    -DohIps @('162.159.141.232', '2606:4700::1', 'not-an-ip') -Runner '@()'
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $dohKnown @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'doh: an address already probed is not probed again' `
    ($r.Exit -eq 2 -and
     (Has $r 'DoH returned no new address for media.discordapp.net.') -and
     (File-Hash $hosts) -eq $before) `
    ("exit=$($r.Exit)")

$dohMarker = Join-Path $testRoot 'doh-called.txt'
Remove-Item -LiteralPath $dohMarker -ErrorAction SilentlyContinue
$dohMarkerStub = @"
function Get-DohAddresses {
    param([string]`$Name = 'media.discordapp.net', [int]`$TimeoutSec = 6)
    Set-Content -LiteralPath '$dohMarker' -Value `$Name -Encoding ASCII
    return @('203.0.113.9')
}
"@
$dohHealthy = New-Variant -Name 'doh-healthy' -SystemFile -FakeProbes -RealProbes `
    -AliveIps @('162.159.137.232') -ExtraStubs $dohMarkerStub -Runner '@()'
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $dohHealthy @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'doh: a successful sweep never calls DoH' `
    ($r.Exit -eq 0 -and -not (Test-Path -LiteralPath $dohMarker) -and
     (Count-Lines $hosts '^162\.159\.137\.232 media\.discordapp\.net') -eq 1 -and
     (Count-Lines $hosts '203\.0\.113\.9') -eq 0) `
    ("exit=$($r.Exit) marker=$(Test-Path -LiteralPath $dohMarker)")

$dohPinsOk = New-Variant -Name 'doh-pins-ok' -SystemFile -Media 'ok' -Runner '@()' -ExtraStubs $dohMarkerStub
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $dohPinsOk @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'doh: a healthy hosts check never calls DoH' `
    ($r.Exit -eq 0 -and -not (Test-Path -LiteralPath $dohMarker)) `
    ("exit=$($r.Exit) marker=$(Test-Path -LiteralPath $dohMarker)")

# ---------- -ExtraIPs: IPv4 only ----------
$extraIpv4 = New-Variant -Name 'extra-ipv4' -SystemFile -FakeProbes -RealProbes `
    -AliveIps @('203.0.113.7')
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $extraIpv4 @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force', '-ExtraIPs', '203.0.113.7')
Check 'extraips: a valid IPv4 is probed and pinned as before' `
    ($r.Exit -eq 0 -and (Count-Lines $hosts '^203\.0\.113\.7 media\.discordapp\.net') -eq 1) `
    ("exit=$($r.Exit)")

$invalidExtra = New-Variant -Name 'extra-invalid' -SystemFile -Media 'dead' -AliveEmpty -Runner '@()'
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $invalidExtra @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-ExtraIPs', '2606:4700::1,not-an-ip')
Check 'extraips: IPv6 and garbage are rejected before any probe' `
    ($r.Exit -eq 1 -and (Has $r '-ExtraIPs accepts IPv4 addresses only') -and
     (Has $r '2606:4700::1') -and (Has $r 'not-an-ip') -and
     -not (Has $r 'Probing Cloudflare addresses')) `
    ("exit=$($r.Exit)")
Check 'extraips: a rejected run ends with Stopped - nothing was changed.' `
    ((Last-NonEmptyLine $r.Lines) -eq 'Stopped - nothing was changed.') `
    ((Last-NonEmptyLine $r.Lines))
Check 'extraips: a rejected run leaves hosts untouched' ((File-Hash $hosts) -eq $before)

# An IPv6 literal already inside the pin block must not crash the run and must
# not survive into the rewritten block.
$ipv6Block = "# >>> discord-media-pin (auto) >>>`r`n2001:db8::1 media.discordapp.net`r`n# <<< discord-media-pin (auto) <<<`r`n127.0.0.1 localhost`r`n"
New-HostsFile $hosts $ipv6Block
$ipv6Pin = New-Variant -Name 'hosts-ipv6-pin' -SystemFile -Media 'ok' -Runner '@()'
$r = Invoke-Script $ipv6Pin @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'hosts: an IPv6 pin in the block does not break the run and is dropped' `
    ($r.Exit -eq 0 -and
     (Count-Lines $hosts '2001:db8::1') -eq 0 -and
     (Count-Lines $hosts '127\.0\.0\.1 localhost') -eq 1) `
    ("exit=$($r.Exit)")

# ---------- the pin must serve the name, not just answer ----------
$refused = New-Variant -Name 'verify-421' -SystemFile -FakeProbes -RealProbes `
    -AliveIps @('162.159.137.232') -ThroughCode '421'
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $refused @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'verify: a node that refuses the host is not called a success' `
    ($r.Exit -eq 1 -and (Has $r 'do not answer through them') -and
     -not (Has $r 'Address list updated')) ("exit=$($r.Exit)")

# 403 and 421 are the same verdict in the code; the second one exists so a future
# edit that special-cases only 421 cannot pass unnoticed.
$forbidden = New-Variant -Name 'verify-403' -SystemFile -FakeProbes -RealProbes `
    -AliveIps @('162.159.137.232') -ThroughCode '403'
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $forbidden @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'verify: an HTTP 403 node is refused like 421' `
    ($r.Exit -eq 1 -and (Has $r 'refused this host (HTTP 403)')) ("exit=$($r.Exit)")

$dead = New-Variant -Name 'verify-dead' -SystemFile -FakeProbes -RealProbes `
    -AliveIps @('162.159.137.232') -ThroughCode '000'
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $dead @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'verify: a pin nothing answers through is reported, not claimed' `
    ($r.Exit -eq 1 -and (Has $r 'do not answer through them') -and (Has $r 'no answer')) ("exit=$($r.Exit)")

$served = New-Variant -Name 'verify-ok' -SystemFile -FakeProbes -RealProbes `
    -AliveIps @('162.159.137.232')
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $served @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'verify: a served name still ends in the success line' `
    ($r.Exit -eq 0 -and (Has $r 'Address list updated')) ("exit=$($r.Exit)")

# The live CDN answers 403 on the bare root even when the node serves the name;
# a missing attachment gets Discord's own 404. A 403 on / alone must not be read
# as "this node refuses the host".
$rootForbidden = New-Variant -Name 'verify-root-403' -SystemFile -FakeProbes -RealProbes `
    -AliveIps @('162.159.137.232') -ThroughCode '403' -PathCode '404'
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $rootForbidden @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'verify: root 403 with a served attachment path is still a success' `
    ($r.Exit -eq 0 -and (Has $r 'Address list updated') -and -not (Has $r 'refused this host')) `
    ("exit=$($r.Exit)")

# A 5xx is a server failure, not a served name: the run exits 1 and leaves the
# block in hosts (undo is remove-pins.bat) without silently rolling it back.
$serverError = New-Variant -Name 'verify-503' -SystemFile -FakeProbes -RealProbes `
    -AliveIps @('162.159.137.232') -ThroughCode '503'
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $serverError @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'verify: an HTTP 5xx answer is a failure, not a served name' `
    ($r.Exit -eq 1 -and (Has $r 'do not answer through them') -and
     (Has $r 'server error (HTTP 503)') -and -not (Has $r 'Address list updated')) `
    ("exit=$($r.Exit)")
Check 'verify: a failed 5xx check does not silently roll back hosts' `
    ((Count-Lines $hosts '^162\.159\.137\.232 media\.discordapp\.net') -eq 1)

# Through hosts the first address serves the name, but one of the pinned
# addresses does not: per-address verification catches it and names the culprit.
$addrFail = New-Variant -Name 'verify-per-address' -SystemFile -FakeProbes -RealProbes `
    -AliveIps @('162.159.137.232', '162.159.138.232') `
    -BadAddressIps @('162.159.138.232') -BadAddressCode '503'
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $addrFail @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'verify: a pinned address that fails per-address is named and fails the run' `
    ($r.Exit -eq 1 -and
     (Has $r 'media.discordapp.net via 162.159.138.232 (server error (HTTP 503))') -and
     -not (Has $r 'Address list updated')) `
    ("exit=$($r.Exit)")
Check 'verify: a per-address failure leaves the pins in hosts for undo' `
    ((Count-Lines $hosts '^162\.159\.138\.232 media\.discordapp\.net') -eq 1)

# The same per-address answer with 404 is served: only 403/421 (and 5xx) fail.
$addr404 = New-Variant -Name 'verify-per-address-404' -SystemFile -FakeProbes -RealProbes `
    -AliveIps @('162.159.137.232', '162.159.138.232') `
    -BadAddressIps @('162.159.138.232') -BadAddressCode '404'
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $addr404 @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'verify: a 404 per-address answer counts as served' `
    ($r.Exit -eq 0 -and (Has $r 'Address list updated')) `
    ("exit=$($r.Exit)")

# Without curl nothing can be checked through the names: the run says the list is
# unverified (-Force) instead of calling every name dead.
$noCurlWrite = New-Variant -Name 'verify-no-curl' -SystemFile -Media 'dead' -AliveEmpty -Runner '@()' -NoCurl
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $noCurlWrite @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'verify: without curl it does not pretend the names were checked' `
    ($r.Exit -eq 0 -and (Has $r '-Force was passed') -and -not (Has $r 'do not answer through them')) `
    ("exit=$($r.Exit)")

# ---------- batch: what curl actually receives, and what it answers ----------
# The fake network above sits on Invoke-CurlRaw, so it never saw the argument
# list. A real newline in argv broke every wide sweep in 1.10.0 while the fake
# kept answering: the suite was green and the shipped script fell back to one
# process per address. These two checks close that gap from both ends.
$argvLog = Join-Path $testRoot 'argv-batch.log'
Remove-Item -LiteralPath $argvLog -ErrorAction SilentlyContinue
$hygiene = New-Variant -Name 'argv-hygiene' -SystemFile -FakeProbes -RealProbes -ArgvLog $argvLog
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $hygiene @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
$argvSeen = @()
if (Test-Path -LiteralPath $argvLog) {
    $argvSeen = @(Get-Content -LiteralPath $argvLog | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
}
Check 'argv: curl received a --parallel invocation' `
    (@($argvSeen | Where-Object { $_ -eq '--parallel' }).Count -ge 1) `
    ("args={0}" -f $argvSeen.Count)
$newlineArgs = @($argvSeen | Where-Object { $_ -match "[`r`n]" })
Check 'argv: no argument handed to curl contains a raw CR or LF' `
    ($newlineArgs.Count -eq 0) `
    (($newlineArgs | ForEach-Object { '[' + ($_ -replace "`r", '\r' -replace "`n", '\n') + ']' }) -join ' ')

# Lifted from the shipped file rather than copied: if the functions move or change
# shape, this check says so instead of testing a stale copy. Two loopback
# addresses on a dead port need no network: both transfers must still produce
# their own line, attributed to their own tag.
$fnStart = $src.IndexOf('function Invoke-CurlRaw {')
$fnEnd = $src.IndexOf('# One HTTPS request that keeps the reason it failed.')
$fnText = ''
if ($fnStart -ge 0 -and $fnEnd -gt $fnStart) { $fnText = $src.Substring($fnStart, $fnEnd - $fnStart) }
Check 'batch: the probe functions can be lifted for a live check' `
    ($fnText -match 'function Invoke-CurlRaw' -and $fnText -match 'function Test-CurlParallel' -and $fnText -match 'function Get-ProbeBatch')

# Explicit precondition, not a skip: without curl there is nothing to check, and
# a suite that quietly loses the live check is how the 1.10.0 defect survived.
$curlExe = Join-Path $env:SystemRoot 'System32\curl.exe'
Check 'batch: curl.exe is present for the live check' (Test-Path -LiteralPath $curlExe) `
    ("curl.exe not found at {0} - the live batch check cannot run, so this run is red" -f $curlExe)

$livePath = Join-Path $testRoot 'batch-live.ps1'
$liveBody = @'
$ErrorActionPreference = 'Stop'
$curlPath = '__CURL__'
__FUNCS__
$b = Get-ProbeBatch -Addresses @('127.0.0.1', '127.0.0.2') -Port 1 -TimeoutSec 3
"keys=$($b.Keys.Count)"
"one=[$($b['127.0.0.1'])]"
"two=[$($b['127.0.0.2'])]"
'@
$liveBody = $liveBody.Replace('__CURL__', $curlExe).Replace('__FUNCS__', $fnText)
Set-Content -LiteralPath $livePath -Value $liveBody -Encoding UTF8
$live = Invoke-Script $livePath @()
$liveText = ($live.Lines -join "`n")
$liveDetail = (($live.Lines | Where-Object { $_ -match '^(keys|one|two)=' }) -join '; ')

# The invariant is attribution, not the network: a refusal, a filtered port and a
# proxy all answer differently, but every address must still get its own record.
Check 'batch: real curl returns one line per address (2 of 2 keys)' `
    ($liveText -match 'keys=2') $liveDetail
Check 'batch: a silent address is attributed, not dropped' `
    ($liveText -match 'one=\[(ok|dead|tls|odd)\]' -and $liveText -match 'two=\[(ok|dead|tls|odd)\]') $liveDetail

# ---------- offline: real DoH parsing and real --parallel detection ----------
# The live check above exercises the real probe functions; these two functions
# were still shadowed by stubs in every scenario. Lift their real text from the
# shipped script and run them against an Invoke-CurlRaw stub: no network.
$dohFnStart = $src.IndexOf('function Get-DohAddresses {')
$dohFnEnd = $src.IndexOf('# System resolver vs DoH.', $dohFnStart)
$dohFnText = ''
if ($dohFnStart -ge 0 -and $dohFnEnd -gt $dohFnStart) {
    $dohFnText = $src.Substring($dohFnStart, $dohFnEnd - $dohFnStart).TrimEnd()
}
$parallelFnStart = $src.IndexOf('function Test-CurlParallel {')
$parallelFnEnd = $src.IndexOf('function Get-ProbeBatch {', $parallelFnStart)
$parallelFnText = ''
if ($parallelFnStart -ge 0 -and $parallelFnEnd -gt $parallelFnStart) {
    $parallelFnText = $src.Substring($parallelFnStart, $parallelFnEnd - $parallelFnStart).TrimEnd()
}
Check 'offline: the real DoH and curl-version functions can be lifted' `
    ($dohFnText -match 'function Get-DohAddresses' -and
     $parallelFnText -match 'function Test-CurlParallel') `
    ("doh=$($dohFnText.Length) parallel=$($parallelFnText.Length)")

$offlineHarnessPath = Join-Path $testRoot 'offline-doh-curl.ps1'
$offlineHarnessBody = @'
$ErrorActionPreference = 'Stop'
$curlPath = $PSCommandPath
$script:scenario = ''
$script:versionLine = ''
$script:lastArgs = @()
$script:calls = 0

function Invoke-CurlRaw {
    param([string[]]$CurlArgs)
    $script:lastArgs = @($CurlArgs)
    $script:calls++
    switch ($script:scenario) {
        'answer' { return @('{"Status":0,"Answer":[{"name":"media.discordapp.net","type":1,"TTL":60,"data":"162.159.141.232"},{"name":"media.discordapp.net","type":28,"TTL":60,"data":"2606:4700::1"},{"name":"media.discordapp.net","type":5,"TTL":60,"data":"alias.example"}]}') }
        'duplicate' { return @('{"Status":0,"Answer":[{"type":1,"data":"162.159.141.232"},{"type":1,"data":"162.159.141.232"},{"type":1,"data":"162.159.141.233"}]}') }
        'empty' { return @() }
        'broken' { return @('{"Answer":[{"type":1') }
        'throw' { throw 'curl failed' }
        'version' {
            if ($CurlArgs -contains '--version') { return @($script:versionLine) }
            return @()
        }
        default { return @() }
    }
}

__DOFFUNC__
__PARALLELFUNC__

$script:scenario = 'answer'
$dohAnswer = @(Get-DohAddresses)
"doh_answer=" + ($dohAnswer -join ',')
"doh_args=" + ($script:lastArgs -join '|')

$script:scenario = 'duplicate'
$dohDup = @(Get-DohAddresses)
"doh_dup=" + ($dohDup -join ',')

$script:scenario = 'empty'
$dohEmpty = @(Get-DohAddresses)
"doh_empty=$($dohEmpty.Count)"

$script:scenario = 'broken'
$dohBroken = @(Get-DohAddresses)
"doh_broken=$($dohBroken.Count)"

$script:scenario = 'throw'
$dohThrow = @(Get-DohAddresses)
"doh_throw=$($dohThrow.Count)"

$script:scenario = 'version'
$script:versionLine = 'curl 7.65.3 (x86_64-pc-win32) libcurl/7.65.3'
$v765 = Test-CurlParallel
"curl_765=$v765"

$script:versionLine = 'curl 7.66.0 (x86_64-pc-win32) libcurl/7.66.0'
$v766 = Test-CurlParallel
"curl_766=$v766"

$script:versionLine = 'curl 8.22.0 (x86_64-pc-win32) libcurl/8.22.0'
$v822 = Test-CurlParallel
"curl_822=$v822"

$curlPath = $PSCommandPath + '.missing'
$script:calls = 0
$vMissing = Test-CurlParallel
"curl_missing=$vMissing"
"curl_missing_calls=$($script:calls)"
'@
$offlineHarnessBody = $offlineHarnessBody.Replace('__DOFFUNC__', $dohFnText).Replace('__PARALLELFUNC__', $parallelFnText)
Set-Content -LiteralPath $offlineHarnessPath -Value $offlineHarnessBody -Encoding UTF8
$offline = Invoke-Script $offlineHarnessPath @()
$offlineMap = @{}
foreach ($line in $offline.Lines) {
    if ($line -match '^([a-z0-9_]+)=(.*)$') { $offlineMap[$matches[1]] = $matches[2] }
}
$offlineDohArgs = @(([string]$offlineMap['doh_args']) -split '\|')

Check 'doh real: A answers are kept and IPv6/other types are dropped' `
    ($offline.Exit -eq 0 -and $offlineMap['doh_answer'] -eq '162.159.141.232') `
    ("exit=$($offline.Exit) answer=$($offlineMap['doh_answer'])")
Check 'doh real: a duplicate A answer is returned once' `
    ($offline.Exit -eq 0 -and $offlineMap['doh_dup'] -eq '162.159.141.232,162.159.141.233') `
    ("exit=$($offline.Exit) dup=$($offlineMap['doh_dup'])")
Check 'doh real: an empty answer returns an empty list' `
    ($offline.Exit -eq 0 -and $offlineMap['doh_empty'] -eq '0') `
    ("exit=$($offline.Exit) empty=$($offlineMap['doh_empty'])")
Check 'doh real: broken JSON returns an empty list' `
    ($offline.Exit -eq 0 -and $offlineMap['doh_broken'] -eq '0') `
    ("exit=$($offline.Exit) broken=$($offlineMap['doh_broken'])")
Check 'doh real: a curl failure returns an empty list' `
    ($offline.Exit -eq 0 -and $offlineMap['doh_throw'] -eq '0') `
    ("exit=$($offline.Exit) throw=$($offlineMap['doh_throw'])")
Check 'doh real: the request goes to 1.1.1.1 with type=A' `
    ($offline.Exit -eq 0 -and
     $offlineDohArgs -contains 'https://1.1.1.1/dns-query?name=media.discordapp.net&type=A' -and
     $offlineDohArgs -contains 'accept: application/dns-json') `
    ("args=" + ($offlineDohArgs -join '|'))

Check 'curl version: 7.65.3 does not support --parallel' `
    ($offline.Exit -eq 0 -and $offlineMap['curl_765'] -eq 'False') `
    ("exit=$($offline.Exit) value=$($offlineMap['curl_765'])")
Check 'curl version: 7.66.0 supports --parallel' `
    ($offline.Exit -eq 0 -and $offlineMap['curl_766'] -eq 'True') `
    ("exit=$($offline.Exit) value=$($offlineMap['curl_766'])")
Check 'curl version: 8.22.0 supports --parallel' `
    ($offline.Exit -eq 0 -and $offlineMap['curl_822'] -eq 'True') `
    ("exit=$($offline.Exit) value=$($offlineMap['curl_822'])")
Check 'curl version: missing curl.exe means no --parallel' `
    ($offline.Exit -eq 0 -and $offlineMap['curl_missing'] -eq 'False' -and
     $offlineMap['curl_missing_calls'] -eq '0') `
    ("exit=$($offline.Exit) value=$($offlineMap['curl_missing']) calls=$($offlineMap['curl_missing_calls'])")

# ---------- diagnostics: what exactly is blocked ----------
$diagIp = New-Variant -Name 'diag-ip' -Media 'dead' -AliveEmpty -Runner '@()'
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $diagIp @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'diagnostics: a dropped network says the addresses themselves are cut' ($r.Exit -eq 2 -and (Has $r 'None of them accepted a connection') -and (Has $r 'TCP 443 does not connect to')) ("exit=$($r.Exit)")
Check 'diagnostics: a dropped network still leaves hosts alone' ((File-Hash $hosts) -eq $before)
Check 'summary: a failed run ends with one concrete next step, not a config lottery' `
    ((Has $r '--- summary ---') -and (Has $r 'Next step:') -and
     (Has $r 'split tunneling') -and (Has $r 'do not sweep configs at random')) `
    (($r.Lines | Where-Object { $_ -match 'Next step:' }) -join '; ')

$portStub = @'
function Get-PortVerdict { param([string[]]$Addresses, [string]$HostName = 'media.discordapp.net', [int]$TimeoutSec = 5) return @{ Kind = 'port'; Port = 2053; Ip = '162.159.141.232'; Detail = 'ok' } }
'@
$diagPort = New-Variant -Name 'diag-port' -Media 'dead' -AliveEmpty -Runner '@()' -ExtraStubs $portStub
$r = Invoke-Script $diagPort @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'diagnostics: a port-only block points at the working port' ($r.Exit -eq 2 -and (Has $r 'Port 2053 answers for 162.159.141.232') -and (Has $r '127.0.0.1:443 -> 162.159.141.232:2053')) ("exit=$($r.Exit)")
Check 'diagnostics: a port-only block does not send the user straight to a VPN' (-not (Has $r 'send only Discord through a VPN'))

$tlsStub = @'
function Get-PortVerdict { param([string[]]$Addresses, [string]$HostName = 'media.discordapp.net', [int]$TimeoutSec = 5) return @{ Kind = 'tls'; Port = 0; Ip = '162.159.141.232'; Detail = '' } }
'@
$diagTls = New-Variant -Name 'diag-tls' -Media 'dead' -AliveEmpty -Runner '@()' -ExtraStubs $tlsStub
$beforeTls = File-Hash $hosts
$r = Invoke-Script $diagTls @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'diagnostics: a killed handshake is named as a block by name' ($r.Exit -eq 2 -and (Has $r 'TLS handshake is killed') -and (Has $r 'block by name')) ("exit=$($r.Exit)")
# The release notes promise "named as such and nothing is written": the name and
# the exit code are above, this is the second half.
Check 'diagnostics: a TLS-by-name block writes nothing' ((File-Hash $hosts) -eq $beforeTls)

$refusedStub = @'
function Get-PortVerdict { param([string[]]$Addresses, [string]$HostName = 'media.discordapp.net', [int]$TimeoutSec = 5) return @{ Kind = 'refused'; Port = 0; Ip = '162.159.141.232'; Detail = '' } }
'@
$diagRefused = New-Variant -Name 'diag-refused' -Media 'dead' -AliveEmpty -Runner '@()' -ExtraStubs $refusedStub
$r = Invoke-Script $diagRefused @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'diagnostics: a local refusal blames the machine, not the provider' ($r.Exit -eq 2 -and (Has $r 'refused the connection itself') -and (Has $r 'firewall')) ("exit=$($r.Exit)")

$mitmStub = @'
function Get-TlsInterceptor { param([string[]]$HostNames = @('discord.com','example.com')) return @{ Host = 'discord.com'; Issuer = 'CN=Kaspersky Anti-Virus Personal Root Certificate, O=AO Kaspersky Lab' } }
'@
$diagMitm = New-Variant -Name 'diag-mitm' -Media 'dead' -AliveEmpty -Runner '@()' -ExtraStubs $mitmStub
$r = Invoke-Script $diagMitm @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'diagnostics: an HTTPS-interceptor certificate is named' ($r.Exit -eq 2 -and (Has $r 'HTTPS here is signed by') -and (Has $r 'Kaspersky') -and (Has $r 'HTTPS scanning off')) ("exit=$($r.Exit)")

# ---------- no curl: never pin blind ----------
$noCurl = New-Variant -Name 'no-curl' -Media 'dead' -AliveEmpty -Runner '@()' -NoCurl
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $noCurl @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'no curl: exit 2, nothing pinned, says why' ($r.Exit -eq 2 -and (Has $r 'curl.exe was not found') -and (Has $r 'nothing is pinned without a check') -and (File-Hash $hosts) -eq $before) ("exit=$($r.Exit)")

$r = Invoke-Script $noCurl @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-Force')
Check 'no curl + -Force: pins the known-good list and admits it is unchecked' ($r.Exit -eq 0 -and (Has $r '-Force was passed') -and (Count-Lines $hosts '^162\.159\.') -eq 16) ("exit=$($r.Exit)")

# ---------- hosts write that does not stick ----------
$revert = New-Variant -Name 'revert' -Media 'dead' -AliveStub -Runner '@()' -RevertHosts
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $revert @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
Check 'revert: a write that does not stay is reported as a protected hosts file' ($r.Exit -eq 1 -and (Has $r 'disappeared right after it was written') -and (Has $r 'Controlled folder access')) ("exit=$($r.Exit)")
Check 'revert: it does not claim success' (-not (Has $r 'Address list updated') -and -not (Has $r 'Nothing stays running'))

# ---------- zapret: a binary deleted between the check and the start ----------
$fakeZapret = Join-Path $testRoot 'zapret-nowinws'
New-Item -ItemType Directory -Path $fakeZapret -Force | Out-Null
Set-Content -LiteralPath (Join-Path $fakeZapret 'general.bat') -Value '@echo off' -Encoding ASCII
Set-Content -LiteralPath (Join-Path $fakeZapret 'service.bat') -Value '@echo off' -Encoding ASCII
$nowinws = New-Variant -Name 'nowinws' -Media 'dead' -AliveEmpty -Runner '@()' -FastWinwsWait -NoWinws
$r = Invoke-Script $nowinws @('-ZapretDir', $fakeZapret, '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'zapret: a vanished winws.exe is named as an antivirus problem' ($r.Exit -eq 2 -and (Has $r 'did not appear within 1 s') -and (Has $r 'The file itself is gone')) ("exit=$($r.Exit)")

# ---------- zapret 2.0.0 layouts and an unknown binary ----------
$layoutVariant = New-Variant -Name 'layout-detect' -AliveStub -Runner '@()'
$layouts = @(
    @{ Name = 'layout-winws2'; Exe = @('bin\winws2.exe'); Label = 'bin\winws2.exe (zapret 2.0.0)' },
    @{ Name = 'layout-winws'; Exe = @('bin\winws.exe'); Label = 'bin\winws.exe (older build)' },
    @{ Name = 'layout-both'; Exe = @('bin\winws2.exe', 'bin\winws.exe'); Label = 'both binaries' }
)
foreach ($layout in $layouts) {
    $dir = New-FakeZapret -Name $layout.Name -ExePaths $layout.Exe
    New-HostsFile $hosts $plainHosts
    $r = Invoke-Script $layoutVariant @('-ZapretDir', $dir, '-HostsFile', $hosts, '-IgnoreVpn', '-DryRun', '-NoRestart')
    Check ("layout: {0} is accepted as zapret" -f $layout.Label) `
        ($r.Exit -eq 0 -and (Has $r 'zapret folder:') -and (Has $r 'Config: general.bat') -and
         -not (Has $r 'This looks like a zapret folder')) `
        ("exit=$($r.Exit)")
}

$dryRunWinws2 = New-Variant -Name 'dry-run-winws2' -SystemFile -Media 'ok' -AliveStub -Runner '@()' -ZapretProcesses @('winws2')
$dryRunDir = New-FakeZapret -Name 'layout-winws2' -ExePaths @('bin\winws2.exe')
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $dryRunWinws2 @('-ZapretDir', $dryRunDir, '-HostsFile', $hosts, '-IgnoreVpn', '-DryRun', '-NoRestart')
Check 'layout: dry run sees a running winws2 as zapret already running' `
    ($r.Exit -eq 0 -and (Has $r 'zapret is already running (winws2)')) `
    ("exit=$($r.Exit)")

# ---------- dry run: an unstarted bypass must not be blamed ----------
# A clean zapret folder (general.bat + bin\winws2.exe), no winws process, no
# live address, and Discord itself fails: the old verdict called the never
# started bypass "running" and advised another config. The dry run must say the
# bypass was not started, name the config a real run would try, and leave hosts
# alone. The marker general.bat writes proves nothing was launched.
$dryControlStub = @'
function Test-ControlHost { param([string]$HostName = 'discord.com', [int]$TimeoutSec = 8) return 'fail' }
function Get-BlockDiagnosis { param([string[]]$Addresses, [int]$TimeoutMs = 6000) return 'name|162.159.141.232' }
'@
$dryNoWinwsDir = Join-Path $testRoot 'dry-run-no-winws'
New-Item -ItemType Directory -Path (Join-Path $dryNoWinwsDir 'bin') -Force | Out-Null
$dryMarker = Join-Path $dryNoWinwsDir 'started.txt'
Set-Content -LiteralPath (Join-Path $dryNoWinwsDir 'general.bat') `
    -Value @('@echo off', 'echo started> "%~dp0started.txt"') -Encoding ASCII
Set-Content -LiteralPath (Join-Path $dryNoWinwsDir 'bin\winws2.exe') -Value '' -Encoding ASCII
$dryNoWinws = New-Variant -Name 'dry-run-no-winws' -FakeProbes -RealProbes -Runner '@()' `
    -ExtraStubs $dryControlStub -WinwsAfterStart -StartMarker $dryMarker
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $dryNoWinws @('-ZapretDir', $dryNoWinwsDir, '-HostsFile', $hosts, '-IgnoreVpn', '-DryRun', '-NoRestart')
Check 'dry run: an unstarted bypass is not called running or blamed' `
    ($r.Exit -eq 0 -and
     (Last-NonEmptyLine $r.Lines) -eq 'Done (dry run) - nothing was changed.' -and
     (Has $r 'Dry run: would start general.bat and probe through it.') -and
     (Has $r 'The bypass was not started in this dry run - a real run would try general.bat.') -and
     (Has $r 'So this result says nothing about whether the config works.') -and
     -not (Has $r 'running bypass') -and
     -not (Has $r 'config that is running') -and
     -not (Has $r 'The addresses answer') -and
     -not (Has $r 'another zapret config')) `
    ("exit=$($r.Exit) " + (($r.Lines | Where-Object { $_ -match 'bypass|addresses answer|another zapret|Done' }) -join ' | '))
Check 'dry run: an unstarted bypass is not launched and hosts stays unchanged' `
    (-not (Test-Path -LiteralPath $dryMarker) -and
     -not (Has $r 'Starting the bypass:') -and
     (File-Hash $hosts) -eq $before) `
    ("marker=$(Test-Path -LiteralPath $dryMarker) hash=$((File-Hash $hosts) -eq $before)")

# The same failed probe in a real run with a running winws keeps the old verdict.
$realControlDir = New-FakeZapret -Name 'real-control-zapret' -ExePaths @('bin\winws2.exe')
$realControl = New-Variant -Name 'real-control-running' -FakeProbes -RealProbes -Runner '@()' `
    -ExtraStubs $dryControlStub -ZapretProcesses @('winws2')
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $realControl @('-ZapretDir', $realControlDir, '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'zapret: a real run with a running winws keeps the running-bypass verdict' `
    ($r.Exit -eq 2 -and
     (Has $r 'The addresses answer, but Discord does not load through the running bypass') -and
     (Has $r 'config that is running') -and
     -not (Has $r 'The bypass was not started')) `
    ("exit=$($r.Exit) " + (($r.Lines | Where-Object { $_ -match 'bypass|config that is running' }) -join ' | '))

$unknownDir = New-FakeZapret -Name 'layout-unknown' -ExePaths @('bin\winws3.exe')
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $layoutVariant @('-ZapretDir', $unknownDir, '-HostsFile', $hosts, '-IgnoreVpn', '-DryRun', '-NoRestart')
Check 'layout: an unknown exe in a zapret-like folder is named, not called "not zapret"' `
    ($r.Exit -eq 0 -and (Has $r 'This looks like a zapret folder') -and
     (Has $r 'Executable found: bin\winws3.exe') -and (Has $r 'hosts-only mode') -and
     -not (Has $r 'No zapret folder next to this file')) `
    ("exit=$($r.Exit)")
Check 'layout: the unknown-exe run still leaves the real hosts alone' ((File-Hash $hosts) -eq $before)

$noExeDir = New-FakeZapret -Name 'layout-no-exe' -ExePaths @()
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $layoutVariant @('-ZapretDir', $noExeDir, '-HostsFile', $hosts, '-IgnoreVpn', '-DryRun', '-NoRestart')
Check 'layout: a zapret-like folder with no exe says so and continues' `
    ($r.Exit -eq 0 -and (Has $r 'This looks like a zapret folder') -and
     (Has $r 'No .exe was found in bin\ or in the folder root.') -and (Has $r 'hosts-only mode')) `
    ("exit=$($r.Exit)")

$serviceStub = @'
function Get-CimInstance { [CmdletBinding()] param([string]$ClassName) return [pscustomobject]@{ ProcessId = 4242; Name = 'zapret' } }
'@
$serviceWinws2 = New-Variant -Name 'service-winws2' -Media 'dead' -AliveEmpty -Runner '@()' `
    -ZapretProcesses @('winws2') -ExtraStubs $serviceStub
$serviceDir = New-FakeZapret -Name 'service-zapret' -ExePaths @('bin\winws2.exe')
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $serviceWinws2 @('-ZapretDir', $serviceDir, '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'service: winws2 is recognised as a service and is not restarted' `
    ($r.Exit -eq 2 -and (Has $r 'zapret (winws2) is installed as a Windows service') -and
     -not (Has $r 'Starting the bypass:') -and -not (Has $r 'Trying config')) `
    ("exit=$($r.Exit)")

# ---------- launch contract: the bundle's own general.bat ----------
# The exe is only used to recognise the folder and to say what is running; the
# thing that starts is the bundle's general.bat, whatever the exe inside is.
$launchDir = Join-Path $testRoot 'bundle-launch'
New-Item -ItemType Directory -Path (Join-Path $launchDir 'bin') -Force | Out-Null
Set-Content -LiteralPath (Join-Path $launchDir 'general.bat') `
    -Value @('@echo off', 'echo started> "%~dp0started.txt"') -Encoding ASCII
Set-Content -LiteralPath (Join-Path $launchDir 'bin\winws2.exe') -Value '' -Encoding ASCII
$launchMarker = Join-Path $launchDir 'started.txt'
Remove-Item -LiteralPath $launchMarker -ErrorAction SilentlyContinue
$launchVariant = New-Variant -Name 'launch-general' -Media 'ok' -AliveStub -Runner '@()' `
    -WinwsAfterStart -StartMarker $launchMarker
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $launchVariant @('-ZapretDir', $launchDir, '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'launch: the bundle general.bat is what starts, not the exe' `
    ((Test-Path -LiteralPath $launchMarker) -and
     (Has $r 'Starting the bypass: general.bat') -and
     -not (Has $r 'Starting the bypass: winws2.exe')) `
    ("exit=$($r.Exit) marker=$(Test-Path -LiteralPath $launchMarker)")

# ---------- config choice: listing, -Config, -MaxConfigs, sweep, RestartZapret ------
$settingsDir = Join-Path $script:testLocalAppData 'discord-media-hosts-fix'
$configLast = Join-Path $settingsDir 'last-config.txt'

# -ShowConfigs: lists every real config, marks default, skips service.bat, exits 0
# and writes nothing at all.
Remove-Item -LiteralPath $settingsDir -Recurse -Force -ErrorAction SilentlyContinue
$showFx = New-ConfigZapret -Name 'config-show' -Configs @('general (ALT).bat', 'general.bat', 'general-alt.bat') -ExtraFiles @('service.bat')
$showVariant = New-Variant -Name 'config-show' -SystemFile -AliveEmpty -Runner '@()'
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $showVariant @('-ZapretDir', $showFx.Dir, '-HostsFile', $hosts, '-ShowConfigs', '-IgnoreVpn', '-NoRestart')
Check 'config: -ShowConfigs lists configs, marks the default and skips service.bat' `
    ($r.Exit -eq 0 -and
     (Last-NonEmptyLine $r.Lines) -eq 'Done - you can close this window.' -and
     (Has $r 'Configs found:') -and
     (Has $r '[1] general (ALT).bat') -and
     (Has $r '[2] general.bat   <- default') -and
     (Has $r '[3] general-alt.bat') -and
     -not (Has $r 'service.bat')) `
    ("exit=$($r.Exit) " + (($r.Lines | Where-Object { $_ -match '^\s+\[\d+\]|service\.bat' }) -join ' | '))
Check 'config: -ShowConfigs writes nothing and starts nothing' `
    ((File-Hash $hosts) -eq $before -and
     -not (Test-Path -LiteralPath $configLast) -and
     -not (Test-Path -LiteralPath $showFx.Trace) -and
     -not (Test-Path -LiteralPath $showFx.State) -and
     -not (Has $r 'Starting the bypass')) `
    ("last=$(Test-Path -LiteralPath $configLast) trace=$(Test-Path -LiteralPath $showFx.Trace)")

# -Config NAME: exactly one config is tried, even when it fails.
$oneFx = New-ConfigZapret -Name 'config-one' -Configs @('general.bat', 'general-b.bat', 'general-c.bat')
Reset-ConfigZapret $oneFx
$oneStubs = New-ConfigStubs $oneFx -Media 'dead' -Control 'fail'
$oneVariant = New-Variant -Name 'config-one' -SystemFile -AliveEmpty -Runner '@()' -ExtraStubs $oneStubs
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $oneVariant @('-ZapretDir', $oneFx.Dir, '-Config', 'general-b.bat', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
$oneTrace = @(Get-ConfigTrace $oneFx.Trace)
Check 'config: -Config tries exactly that one config and never switches after failure' `
    ($r.Exit -eq 2 -and
     (Has $r 'Config: general-b.bat') -and
     (Has $r 'Trying config 1/1: general-b.bat') -and
     -not (Has $r 'Trying config 2') -and
     $oneTrace.Count -eq 1 -and $oneTrace[0] -eq 'start general-b.bat') `
    ("exit=$($r.Exit) trace=" + ($oneTrace -join ','))

# -MaxConfigs N: the first N configs in Get-ConfigOrder are tried, no more.
$maxFx = New-ConfigZapret -Name 'config-max' -Configs @('general.bat', 'general-b.bat', 'general-c.bat', 'zzz.bat')
Reset-ConfigZapret $maxFx
$maxStubs = New-ConfigStubs $maxFx -Media 'dead' -Control 'fail'
$maxVariant = New-Variant -Name 'config-max' -SystemFile -AliveEmpty -Runner '@()' -ExtraStubs $maxStubs
New-HostsFile $hosts $plainHosts
Remove-Item -LiteralPath $configLast -ErrorAction SilentlyContinue
$r = Invoke-Script $maxVariant @('-ZapretDir', $maxFx.Dir, '-MaxConfigs', '2', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
$maxTrace = @(Get-ConfigTrace $maxFx.Trace)
Check 'config: -MaxConfigs 2 tries only the first two configs in order' `
    ($r.Exit -eq 2 -and
     (Has $r 'Trying config 1/2: general.bat') -and
     (Has $r 'Trying config 2/2: general-b.bat') -and
     (Has $r 'First 2 configs were tried - none got the images through.') -and
     -not (Has $r 'Trying config 3') -and
     ($maxTrace -join '|') -eq 'start general.bat|stop|start general-b.bat') `
    ("exit=$($r.Exit) trace=" + ($maxTrace -join ','))

# Auto-switch: the first config fails, it is stopped, the next one works and is
# saved under the isolated LOCALAPPDATA; the next run tries it first.
$autoFx = New-ConfigZapret -Name 'config-auto' -Configs @('general.bat', 'general-b.bat')
Reset-ConfigZapret $autoFx
$autoStubs = New-ConfigStubs $autoFx -Winner 'general-b.bat' -Media 'ok' -Control 'fail'
$autoVariant = New-Variant -Name 'config-auto' -SystemFile -AliveEmpty -Runner '@()' -ExtraStubs $autoStubs
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $autoVariant @('-ZapretDir', $autoFx.Dir, '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
$autoTrace = @(Get-ConfigTrace $autoFx.Trace)
Check 'config: a failed config is stopped and the next working config is tried and kept' `
    ($r.Exit -eq 0 -and
     (Has $r 'Trying config 1/2: general.bat') -and
     (Has $r 'general.bat did not get images through.') -and
     (Has $r 'Trying config 2/2: general-b.bat') -and
     (Has $r 'This one works - keeping it.') -and
     ($autoTrace -join '|') -eq 'start general.bat|stop|start general-b.bat') `
    ("exit=$($r.Exit) trace=" + ($autoTrace -join ','))
$isolatedLastOk = ((Test-Path -LiteralPath $configLast) -and
    ($configLast.StartsWith($testRoot, [StringComparison]::OrdinalIgnoreCase)) -and
    ([IO.File]::ReadAllText($configLast)).Trim() -eq 'general-b.bat')
$isolatedContent = '<missing>'
if (Test-Path -LiteralPath $configLast) { $isolatedContent = ([IO.File]::ReadAllText($configLast) -replace '\s+', ' ') }
Check 'isolation: saved last-config lands inside testRoot' `
    $isolatedLastOk `
    ("path=$configLast exists=$(Test-Path -LiteralPath $configLast) content=$isolatedContent")
$realHashNow = '<absent>'
if ($script:realLastConfigPath -and (Test-Path -LiteralPath $script:realLastConfigPath)) {
    $realHashNow = (Get-FileHash -LiteralPath $script:realLastConfigPath -Algorithm SHA256).Hash
}
Check 'isolation: real user last-config is unchanged after a save scenario' `
    (Test-RealLastConfigUnchanged) `
    ("real=$($script:realLastConfigPath) existed=$($script:realLastConfigExists) before=$($script:realLastConfigHash) now=$realHashNow")

Reset-ConfigZapret $autoFx
$r = Invoke-Script $autoVariant @('-ZapretDir', $autoFx.Dir, '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
$autoTrace2 = @(Get-ConfigTrace $autoFx.Trace)
Check 'config: the next run tries the remembered config first' `
    ($r.Exit -eq 0 -and
     (Has $r 'Config: general-b.bat') -and
     (Has $r 'Trying config 1/2: general-b.bat') -and
     -not (Has $r 'Starting the bypass: general.bat') -and
     ($autoTrace2 -join '|') -eq 'start general-b.bat') `
    ("exit=$($r.Exit) trace=" + ($autoTrace2 -join ','))

# Blackhole: the first config exposes a dead TCP 443, the sweep stops at once and
# zapret is left running (no stop, no second config).
$holeFx = New-ConfigZapret -Name 'config-blackhole' -Configs @('general.bat', 'general-b.bat', 'general-c.bat')
Reset-ConfigZapret $holeFx
$holeStubs = New-ConfigStubs $holeFx -Media 'dead' -Control 'fail' -Diagnosis 'blackhole'
$holeVariant = New-Variant -Name 'config-blackhole' -SystemFile -AliveEmpty -Runner '@()' -ExtraStubs $holeStubs
New-HostsFile $hosts $plainHosts
Remove-Item -LiteralPath $configLast -ErrorAction SilentlyContinue
$r = Invoke-Script $holeVariant @('-ZapretDir', $holeFx.Dir, '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
$holeTrace = @(Get-ConfigTrace $holeFx.Trace)
Check 'config: blackhole stops the sweep and other configs are not tried' `
    ($r.Exit -eq 2 -and
     (Has $r 'Trying config 1/3: general.bat') -and
     (Has $r 'The Discord CDN does not answer at all here - another config cannot open it.') -and
     -not (Has $r 'Trying config 2') -and
     -not (Has $r 'All 3 configs were tried') -and
     ($holeTrace -join '|') -eq 'start general.bat') `
    ("exit=$($r.Exit) trace=" + ($holeTrace -join ','))
Check 'config: on blackhole zapret is left running, not stopped' `
    ((Test-Path -LiteralPath $holeFx.State) -and
     ([IO.File]::ReadAllText($holeFx.State)).Trim() -eq 'general.bat' -and
     @($holeTrace | Where-Object { $_ -eq 'stop' }).Count -eq 0) `
    ("state=$(Test-Path -LiteralPath $holeFx.State) trace=" + ($holeTrace -join ','))

# -RestartZapret: a healthy running bypass is left alone without the flag and
# restarted (stop, then start) with it.
$restartFx = New-ConfigZapret -Name 'config-restart' -Configs @('general.bat')
Reset-ConfigZapret $restartFx -InitialState 'general.bat'
$restartStubs = New-ConfigStubs $restartFx -Winner 'general.bat' -Media 'ok' -Control 'ok'
$restartVariant = New-Variant -Name 'config-restart' -SystemFile -AliveEmpty -Runner '@()' -ExtraStubs $restartStubs
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $restartVariant @('-ZapretDir', $restartFx.Dir, '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
$restartTrace = @(Get-ConfigTrace $restartFx.Trace)
$restartStateOk = ((Test-Path -LiteralPath $restartFx.State) -and
    (([IO.File]::ReadAllText($restartFx.State)).Trim() -eq 'general.bat'))
Check 'config: a healthy running winws is not restarted without -RestartZapret' `
    ($r.Exit -eq 0 -and
     (Has $r 'Images get through the running zapret.') -and
     -not (Has $r 'Starting the bypass') -and
     -not (Has $r 'Trying config') -and
     $restartTrace.Count -eq 0 -and
     $restartStateOk) `
    ("exit=$($r.Exit) trace=" + ($restartTrace -join ',') + " state=$restartStateOk")

Reset-ConfigZapret $restartFx -InitialState 'general.bat'
$r = Invoke-Script $restartVariant @('-ZapretDir', $restartFx.Dir, '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart', '-RestartZapret')
$restartTrace2 = @(Get-ConfigTrace $restartFx.Trace)
Check 'config: -RestartZapret stops and starts the bypass even when media works' `
    ($r.Exit -eq 0 -and
     (Has $r 'Trying config 1/1: general.bat') -and
     (Has $r 'Starting the bypass: general.bat') -and
     (Has $r 'This one works - keeping it.') -and
     ($restartTrace2 -join '|') -eq 'stop|start general.bat') `
    ("exit=$($r.Exit) trace=" + ($restartTrace2 -join ','))

# -Prompt: numbered menu, wrong input asks again, the chosen config starts and
# is remembered.
$promptFx = New-ConfigZapret -Name 'config-prompt' -Configs @('general.bat', 'general-b.bat')
Reset-ConfigZapret $promptFx
Remove-Item -LiteralPath $configLast -ErrorAction SilentlyContinue
$promptStubs = New-ConfigStubs $promptFx -Winner 'general-b.bat' -Media 'ok' -Control 'fail'
$promptVariant = New-Variant -Name 'config-prompt' -SystemFile -AliveEmpty -Runner '@()' -ExtraStubs $promptStubs
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $promptVariant @('-ZapretDir', $promptFx.Dir, '-Prompt', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart') -Feed -InputText "0`r`n2"
$promptTrace = @(Get-ConfigTrace $promptFx.Trace)
$promptLastText = '<missing>'
if (Test-Path -LiteralPath $configLast) { $promptLastText = ([IO.File]::ReadAllText($configLast) -replace '\s+', ' ') }
$promptLastOk = ((Test-Path -LiteralPath $configLast) -and
    ([IO.File]::ReadAllText($configLast)).Trim() -eq 'general-b.bat')
Check 'config: -Prompt shows the menu, re-asks on bad input and starts the pick' `
    ($r.Exit -eq 0 -and
     (Has $r 'Configs found:') -and
     (Has $r '[1] general.bat   <- default') -and
     (Has $r '[2] general-b.bat') -and
     (Has $r 'Type a number from the list.') -and
     (Has $r 'Config: general-b.bat') -and
     (Has $r 'This one works - keeping it.') -and
     -not (Has $r 'Starting the bypass: general.bat') -and
     ($promptTrace -join '|') -eq 'start general-b.bat' -and
     $promptLastOk) `
    ("exit=$($r.Exit) trace=" + ($promptTrace -join ',') + " last=$promptLastText")

# A missing name in last-config.txt falls back to general.bat without crashing.
$fallbackFx = New-ConfigZapret -Name 'config-fallback' -Configs @('general.bat', 'general-b.bat')
Reset-ConfigZapret $fallbackFx
New-Item -ItemType Directory -Path $settingsDir -Force | Out-Null
Set-Content -LiteralPath $configLast -Value 'no-such-config.bat' -Encoding ASCII
$fallbackStubs = New-ConfigStubs $fallbackFx -Winner 'general.bat' -Media 'ok' -Control 'fail'
$fallbackVariant = New-Variant -Name 'config-fallback' -SystemFile -AliveEmpty -Runner '@()' -ExtraStubs $fallbackStubs
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $fallbackVariant @('-ZapretDir', $fallbackFx.Dir, '-HostsFile', $hosts, '-ShowConfigs', '-IgnoreVpn', '-NoRestart')
Check 'config: a missing last-config name falls back to general.bat in the list' `
    ($r.Exit -eq 0 -and
     (Has $r '[1] general.bat   <- default') -and
     -not (Has $r 'no-such-config.bat') -and
     -not (Has $r 'Stopped')) `
    ("exit=$($r.Exit) " + (($r.Lines | Where-Object { $_ -match 'default|no-such' }) -join ' | '))
$r = Invoke-Script $fallbackVariant @('-ZapretDir', $fallbackFx.Dir, '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
$fallbackTrace = @(Get-ConfigTrace $fallbackFx.Trace)
Check 'config: a missing last-config name still starts general.bat without crashing' `
    ($r.Exit -eq 0 -and
     (Has $r 'Config: general.bat') -and
     (Has $r 'Starting the bypass: general.bat') -and
     (Has $r 'This one works - keeping it.') -and
     ($fallbackTrace -join '|') -eq 'start general.bat') `
    ("exit=$($r.Exit) trace=" + ($fallbackTrace -join ','))

# ---------- DNS vs DoH and IPv6: reported, never "fixed" ----------
$dnsMismatchStub = @'
function Get-DnsDiagnosis { param([string]$Name = 'media.discordapp.net', [string[]]$Pinned = @()) return [pscustomobject]@{ Name = $Name; System = @('10.9.9.9'); Doh = @('162.159.141.232'); Verdict = 'mismatch' } }
'@
$dnsMismatch = New-Variant -Name 'diag-dns-mismatch' -SystemFile -Media 'ok' -Runner '@()' -ExtraStubs $dnsMismatchStub
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $dnsMismatch @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'diagnostics: a DNS mismatch is named, not silently accepted' `
    ($r.Exit -eq 0 -and (Has $r 'DNS:    system answers 10.9.9.9') -and
     (Has $r 'DNS answers not what the world sees') -and (Has $r 'DNS answers differ from DoH')) `
    ("exit=$($r.Exit)")

$dnsMatch = New-Variant -Name 'diag-dns-match' -SystemFile -Media 'ok' -Runner '@()'
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $dnsMatch @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'diagnostics: agreeing system and DoH answers are stated as agreement' `
    ($r.Exit -eq 0 -and (Has $r 'system and DoH agree') -and
     -not (Has $r 'DNS answers not what the world sees')) `
    ("exit=$($r.Exit)")

$ipv6BrokenStub = @'
function Get-Ipv6Diagnosis { param([string[]]$Names = @('media.discordapp.net'), [int]$Max = 6) return [pscustomobject]@{ Present = $true; Answers = $false; Addresses = @('2606:4700::1') } }
'@
$ipv6Broken = New-Variant -Name 'diag-ipv6-broken' -SystemFile -Media 'ok' -Runner '@()' -ExtraStubs $ipv6BrokenStub
New-HostsFile $hosts $plainHosts
$beforeV6 = File-Hash $hosts
$r = Invoke-Script $ipv6Broken @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'diagnostics: IPv6 that exists but does not answer is called out' `
    ($r.Exit -eq 0 -and (Has $r 'IPv6:   AAAA present') -and
     (Has $r 'Discord may try IPv6 first') -and (Has $r 'IPv6 is present but does not answer')) `
    ("exit=$($r.Exit)")
Check 'diagnostics: the IPv6 finding does not change hosts' ((File-Hash $hosts) -eq $beforeV6)

$ipv6None = New-Variant -Name 'diag-ipv6-none' -SystemFile -Media 'ok' -Runner '@()'
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $ipv6None @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'diagnostics: no AAAA record is reported as a non-factor' `
    ($r.Exit -eq 0 -and (Has $r 'IPv6:   no AAAA record') -and
     -not (Has $r 'Discord may try IPv6 first')) `
    ("exit=$($r.Exit)")

# ---------- scenario diagnostics: proxy, answering IPv6, DoH, write error, split tunnel ------
$proxyStub = @'
function Get-SystemProxy { return '10.0.0.5:8080' }
'@
$proxyDiag = New-Variant -Name 'diag-proxy' -SystemFile -Media 'ok' -Runner '@()' -ExtraStubs $proxyStub
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $proxyDiag @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'diagnostics: an enabled system proxy is named in the report' `
    ($r.Exit -eq 0 -and
     (Has $r 'system proxy: 10.0.0.5:8080.') -and
     (Has $r 'a system proxy is set (10.0.0.5:8080)')) `
    ("exit=$($r.Exit) " + (($r.Lines | Where-Object { $_ -match 'proxy' }) -join ' | '))

$ipv6OkStub = @'
function Get-Ipv6Diagnosis { param([string[]]$Names = @('media.discordapp.net'), [int]$Max = 6) return [pscustomobject]@{ Present = $true; Answers = $true; Addresses = @('2606:4700::1','2606:4700::2') } }
'@
$ipv6Ok = New-Variant -Name 'diag-ipv6-answers' -SystemFile -Media 'ok' -Runner '@()' -ExtraStubs $ipv6OkStub
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $ipv6Ok @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'diagnostics: IPv6 that is present and answers gets no warning' `
    ($r.Exit -eq 0 -and
     (Has $r 'IPv6:   AAAA present (2606:4700::1, 2606:4700::2) and port 443 answers.') -and
     -not (Has $r 'Discord may try IPv6 first') -and
     -not (Has $r 'IPv6 is present but does not answer')) `
    ("exit=$($r.Exit) " + (($r.Lines | Where-Object { $_ -match 'IPv6' }) -join ' | '))

$dohUnavailable = New-Variant -Name 'diag-doh-unavailable' -SystemFile -Media 'ok' -Runner '@()' `
    -RealDnsDiagnosis -DnsIps @('162.159.141.232')
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $dohUnavailable @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'diagnostics: unavailable DoH is not called a poisoned DNS' `
    ($r.Exit -eq 0 -and
     (Has $r 'DNS:    DoH check unavailable; system answer: 162.159.141.232.') -and
     -not (Has $r 'DNS answers not what the world sees') -and
     -not (Has $r 'DNS answers differ from DoH') -and
     -not (Has $r 'poisoned')) `
    ("exit=$($r.Exit) " + (($r.Lines | Where-Object { $_ -match 'DNS' }) -join ' | '))

$failHosts = Join-Path $testRoot 'hosts-write-throws.txt'
New-HostsFile $failHosts $plainHosts
$failHostsBefore = File-Hash $failHosts
$failWrite = New-Variant -Name 'hosts-write-throws' -Media 'dead' -AliveStub -Runner '@()' -FailHostsWrite
$r = Invoke-Script $failWrite @('-NoZapret', '-HostsFile', $failHosts, '-IgnoreVpn', '-NoRestart')
Check 'write: a hosts write exception reports Could not write hosts and exits 1' `
    ($r.Exit -eq 1 -and
     (Has $r 'Could not write hosts: simulated hosts write failure') -and
     (Last-NonEmptyLine $r.Lines) -eq 'Stopped - see Next step above.') `
    ("exit=$($r.Exit) " + (($r.Lines | Where-Object { $_ -match 'Could not write|Stopped' }) -join ' | '))
$failBackups = @(Get-ChildItem -Path ("{0}.bak-*" -f $failHosts) -ErrorAction SilentlyContinue).Count
Check 'write: a hosts write exception is not counted as success or a backup' `
    ((File-Hash $failHosts) -eq $failHostsBefore -and
     $failBackups -eq 0 -and
     -not (Has $r 'Address list updated') -and
     -not (Has $r 'Nothing stays running in the background') -and
     -not (Has $r 'Done - you can close this window.')) `
    ("hashSame=$((File-Hash $failHosts) -eq $failHostsBefore) backups=$failBackups")

$splitStub = @'
function Get-VpnAdapters { return @([pscustomobject]@{ Name = 'TestVPN'; InterfaceIndex = 77; ifIndex = 77; Status = 'Up'; InterfaceDescription = 'TestVPN' }) }
'@
$splitVpn = New-Variant -Name 'diag-split-tunnel' -SystemFile -Media 'ok' -AliveStub -Runner '@()' -ExtraStubs $splitStub
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $splitVpn @('-NoZapret', '-HostsFile', $hosts, '-NoRestart')
Check 'vpn: an adapter up without the default route is only a note, not exit 3' `
    ($r.Exit -eq 0 -and
     (Has $r 'A VPN adapter is up (TestVPN), but your traffic does not go through it.') -and
     (Has $r 'Fine for this fix.') -and
     (Has $r 'TestVPN (adapter up, not the default route)') -and
     -not (Has $r 'VPN is on') -and
     -not (Has $r 'Stopped') -and
     (File-Hash $hosts) -eq $before) `
    ("exit=$($r.Exit) " + (($r.Lines | Where-Object { $_ -match 'VPN|vpn' }) -join ' | '))

# ---------- cdn.discordapp.com: one decision per host ----------
$cdnBrokenStub = @'
function Test-MediaEndpoint {
    param([string]$ResolveTo = '', [string]$HostName = 'media.discordapp.net', [int]$TimeoutSec = 8)
    if ($HostName -eq 'cdn.discordapp.com') {
        if (-not $ResolveTo) { return 'dead' }
        return 'ok'
    }
    return 'ok'
}
'@
$cdnFix = New-Variant -Name 'cdn-fix' -SystemFile -AliveStub -Runner '@()' -ExtraStubs $cdnBrokenStub
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $cdnFix @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'cdn: a broken cdn is pinned when an alternative address answers' `
    ($r.Exit -eq 0 -and (Has $r 'cdn.discordapp.com: no answer without a pin - pinning 4 address(es)') -and
     (Count-Lines $hosts 'cdn\.discordapp\.com') -eq 4) `
    ("exit=$($r.Exit)")
Check 'cdn: the hosts that already work are not pinned' `
    ((Count-Lines $hosts 'media\.discordapp\.net') -eq 0 -and
     (Count-Lines $hosts 'images-ext-1\.discordapp\.net') -eq 0 -and
     (Count-Lines $hosts 'images-ext-2\.discordapp\.net') -eq 0)

# Fixing one host must not unpin another that works through its current pin.
$pinnedMedia = "# >>> discord-media-pin (auto) >>>`r`n10.0.0.1 media.discordapp.net`r`n# <<< discord-media-pin (auto) <<<`r`n127.0.0.1 localhost`r`n"
New-HostsFile $hosts $pinnedMedia
$r = Invoke-Script $cdnFix @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'cdn: a working host keeps its existing pin while cdn is fixed' `
    ($r.Exit -eq 0 -and (Count-Lines $hosts '^10\.0\.0\.1 media\.discordapp\.net') -eq 1 -and
     (Count-Lines $hosts 'cdn\.discordapp\.com') -eq 4) `
    ("exit=$($r.Exit)")

$cdnWorks = New-Variant -Name 'cdn-works' -SystemFile -AliveStub -Runner '@()' `
    -ExtraStubs "function Test-MediaEndpoint { param([string]`$ResolveTo = '', [string]`$HostName = 'media.discordapp.net', [int]`$TimeoutSec = 8) return 'ok' }"
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $cdnWorks @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'cdn: a working cdn is not pinned' `
    ($r.Exit -eq 0 -and (Has $r 'cdn.discordapp.com: answers normally - not pinned') -and
     (Has $r 'hosts left as is') -and (File-Hash $hosts) -eq $before) `
    ("exit=$($r.Exit)")
Check 'cdn: a working cdn writes no pin block' ((Count-Lines $hosts 'discord-media-pin') -eq 0)

$cdnDeadStub = @'
function Test-MediaEndpoint {
    param([string]$ResolveTo = '', [string]$HostName = 'media.discordapp.net', [int]$TimeoutSec = 8)
    if ($HostName -eq 'cdn.discordapp.com') { return 'dead' }
    return 'ok'
}
'@
$cdnDead = New-Variant -Name 'cdn-dead' -SystemFile -AliveEmpty -Runner '@()' -ExtraStubs $cdnDeadStub
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $cdnDead @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'cdn: a cdn with no answering address is not pinned and is named' `
    ($r.Exit -eq 2 -and
     (Has $r 'cdn.discordapp.com: no answer normally and no alternative address answered - not pinned') -and
     (Has $r 'hosts was left unchanged') -and (File-Hash $hosts) -eq $before) `
    ("exit=$($r.Exit)")

# ---------- per-address evidence: the verdict must not depend on DNS order ----------
# Five A addresses, two answer. The result is "partial": pin exactly the two,
# name the three that did not answer.
$fiveDns = @('162.159.128.232', '162.159.129.232', '162.159.130.232', '162.159.131.232', '162.159.132.232')
$twoAlive = @('162.159.129.232', '162.159.131.232')
$probeStub = New-Variant -Name 'probe-partial' -SystemFile -RealHostProbe -FakeProbes `
    -DnsIps $fiveDns -AliveIps $twoAlive -Runner '@()'
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $probeStub @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'probe: 5 addresses, 2 answering -> pins exactly those 2' `
    ($r.Exit -eq 0 -and
     (Has $r 'cdn.discordapp.com: 2 of 5 answered') -and
     (Has $r 'cdn.discordapp.com: pinning 2 answered address(es); not answering: 162.159.128.232, 162.159.130.232, 162.159.132.232') -and
     (Count-Lines $hosts '^162\.159\.129\.232 cdn\.discordapp\.com') -eq 1 -and
     (Count-Lines $hosts '^162\.159\.131\.232 cdn\.discordapp\.com') -eq 1) `
    ("exit=$($r.Exit)")
Check 'probe: the addresses that did not answer are not pinned' `
    ((Count-Lines $hosts 'cdn\.discordapp\.com') -eq 2)
$firstHash = File-Hash $hosts

# The window must show work before the first long probe, not only after the
# whole 5-address host check has finished.
$startAt = -1
$firstProbeAt = -1
for ($i = 0; $i -lt $r.Lines.Count; $i++) {
    if ($r.Lines[$i] -eq 'Working - usually 1-3 minutes. Do not close this window until you see Done.') { $startAt = $i }
    if ($r.Lines[$i] -like '*checking 1/5 162.159.128.232*') { $firstProbeAt = $i }
}
Check 'progress: the start line comes before the first address probe' `
    ($r.Exit -eq 0 -and $startAt -ge 0 -and $firstProbeAt -gt $startAt) `
    ("start=$startAt probe=$firstProbeAt")
Check 'progress: a successful run ends with Done - you can close this window.' `
    ($r.Exit -eq 0 -and (Last-NonEmptyLine $r.Lines) -eq 'Done - you can close this window.') `
    ((Last-NonEmptyLine $r.Lines))
$captured = ($r.Lines -join "`n")
Check 'progress: captured output has no carriage return or backspace' `
    ($captured.IndexOf([char]13) -lt 0 -and $captured.IndexOf([char]8) -lt 0) `
    ("cr=$($captured.IndexOf([char]13)) bs=$($captured.IndexOf([char]8))")

# Five of five answer: nothing is pinned and the hosts file is left alone.
$probeAll = New-Variant -Name 'probe-all' -SystemFile -RealHostProbe -FakeProbes `
    -DnsIps $fiveDns -AliveIps $fiveDns -Runner '@()'
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $probeAll @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'probe: 5 of 5 answering -> not pinned' `
    ($r.Exit -eq 0 -and
     (Has $r 'cdn.discordapp.com: all 5 answered - not pinned') -and
     (Count-Lines $hosts 'cdn\.discordapp\.com') -eq 0 -and
     (File-Hash $hosts) -eq $before) `
    ("exit=$($r.Exit)")
Check 'progress: each address is announced before its probe' `
    ($r.Exit -eq 0 -and
     (Has $r 'checking 1/5 162.159.128.232') -and
     (Has $r 'checking 5/5 162.159.132.232')) `
    ("exit=$($r.Exit)")

# None answers: no pin and a concrete next step instead of a blind config sweep.
$probeDead = New-Variant -Name 'probe-dead' -SystemFile -RealHostProbe -FakeProbes `
    -DnsIps $fiveDns -AliveIps @() -AliveEmpty -Runner '@()'
New-HostsFile $hosts $plainHosts
$before = File-Hash $hosts
$r = Invoke-Script $probeDead @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'probe: 0 of 5 answering -> not pinned and names the next step' `
    ($r.Exit -eq 2 -and
     (Has $r 'cdn.discordapp.com: 0 of 5 answered - checking other addresses') -and
     (Has $r 'Next step:') -and
     (Count-Lines $hosts 'cdn\.discordapp\.com') -eq 0 -and
     (File-Hash $hosts) -eq $before) `
    ("exit=$($r.Exit)")
Check 'progress: a refused run ends with Stopped - see Next step above.' `
    ($r.Exit -eq 2 -and (Last-NonEmptyLine $r.Lines) -eq 'Stopped - see Next step above.') `
    ((Last-NonEmptyLine $r.Lines))

# The same five answers in the opposite order: same set of pins. This is the bug
# the old one-sample check had - whichever address DNS returned first decided.
$probeReverse = New-Variant -Name 'probe-reverse' -SystemFile -RealHostProbe -FakeProbes `
    -DnsIps @($fiveDns[4..0]) -AliveIps $twoAlive -Runner '@()'
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $probeReverse @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'probe: reversed DNS order gives the same verdict and the same pins' `
    ($r.Exit -eq 0 -and
     (Has $r 'cdn.discordapp.com: 2 of 5 answered') -and
     (Count-Lines $hosts 'cdn\.discordapp\.com') -eq 2 -and
     (Count-Lines $hosts '^162\.159\.129\.232 cdn\.discordapp\.com') -eq 1 -and
     (Count-Lines $hosts '^162\.159\.131\.232 cdn\.discordapp\.com') -eq 1 -and
     (File-Hash $hosts) -eq $firstHash) `
    ("exit=$($r.Exit)")

# The same run again on the block it just wrote: the sorted pins make the text
# identical, so there is no write, no backup and no client restart.
$probeSecond = New-Variant -Name 'probe-second' -SystemFile -RealHostProbe -FakeProbes `
    -DnsIps $fiveDns -AliveIps $twoAlive -Runner "@('Discord')"
$backupsBefore = @(Get-ChildItem -Path ("{0}.bak-*" -f $hosts) -ErrorAction SilentlyContinue).Count
$r = Invoke-Script $probeSecond @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn')
$backupsAfter = @(Get-ChildItem -Path ("{0}.bak-*" -f $hosts) -ErrorAction SilentlyContinue).Count
Check 'probe: a second run on the same pins says already correct and writes nothing' `
    ($r.Exit -eq 0 -and
     (Has $r 'The address list is already correct - nothing to change.') -and
     -not (Has $r 'Address list updated') -and
     (File-Hash $hosts) -eq $firstHash -and
     $backupsAfter -eq $backupsBefore -and
     -not (Has $r '[test] stop Discord')) `
    ("exit=$($r.Exit) backups=$backupsBefore->$backupsAfter")

# A healthy host with a dead pin in the block: the pin must go, everything else
# must stay, and the file must be written exactly once.
$staleHostsPath = Join-Path $testRoot 'hosts-stale.txt'
$staleText = "# >>> discord-media-pin (auto) >>>`r`n10.0.0.1 media.discordapp.net`r`n# <<< discord-media-pin (auto) <<<`r`n127.0.0.1 localhost`r`n"
New-HostsFile $staleHostsPath $staleText
$probeStale = New-Variant -Name 'probe-stale' -SystemFile -RealHostProbe -FakeProbes `
    -DnsIps $fiveDns -AliveIps $fiveDns -Runner "@('Discord')"
$r = Invoke-Script $probeStale @('-NoZapret', '-HostsFile', $staleHostsPath, '-IgnoreVpn', '-NoRestart')
$staleBackups = @(Get-ChildItem -Path ("{0}.bak-*" -f $staleHostsPath) -ErrorAction SilentlyContinue).Count
Check 'probe: a healthy host drops a stale pin, keeps other lines and rewrites once' `
    ($r.Exit -eq 0 -and
     (Has $r 'dropping 1 stale pin(s): 10.0.0.1') -and
     (Count-Lines $staleHostsPath '^10\.0\.0\.1 ') -eq 0 -and
     (Count-Lines $staleHostsPath '^127\.0\.0\.1 localhost') -eq 1 -and
     (Count-Lines $staleHostsPath 'discord-media-pin') -eq 0 -and
     $staleBackups -eq 1) `
    ("exit=$($r.Exit) backups=$staleBackups")

# The cdn case from the 04.12 log: the first address hangs, the second answers.
# Pinning the one that answered - not "cdn is dead" - is the correct verdict.
$cdnHang = @('162.159.128.232', '162.159.129.232', '162.159.130.232', '162.159.131.232', '162.159.132.232')
$cdnAnswering = @('162.159.129.232', '162.159.130.232', '162.159.131.232', '162.159.132.232')
$probeHang = New-Variant -Name 'probe-cdn-hang' -SystemFile -RealHostProbe -FakeProbes `
    -DnsIps $cdnHang -AliveIps $cdnAnswering -Runner '@()'
New-HostsFile $hosts $plainHosts
$r = Invoke-Script $probeHang @('-NoZapret', '-HostsFile', $hosts, '-IgnoreVpn', '-NoRestart')
Check 'probe: first cdn address hangs, the rest answer -> pin the answering 4' `
    ($r.Exit -eq 0 -and
     (Has $r '162.159.128.232  code=000') -and
     (Has $r 'timeout (connect)') -and
     (Has $r 'cdn.discordapp.com: 4 of 5 answered') -and
     (Has $r 'not answering: 162.159.128.232') -and
     (Count-Lines $hosts 'cdn\.discordapp\.com') -eq 4 -and
     (Count-Lines $hosts '^162\.159\.128\.232 ') -eq 0) `
    ("exit=$($r.Exit)")

# ---------- real console entry points: VPN menu, remove-pins, admin refusal ---
# The three .bat files are driven through cmd. The actual Windows UAC consent
# dialog cannot be answered headlessly: fltmc answers 0 in the already-elevated
# cases, and 1 with a declined elevation command in the refusal case. The real
# UAC prompt and an elevated double-click stay a manual check (see BACKLOG.md).
function Invoke-BatConsole {
    param(
        [string]$Directory,
        [string]$FileName,
        [string]$Arguments = '',
        [string]$InputText = '',
        [string]$PathPrefix = ''
    )
    $outFile = Join-Path $Directory 'bat-console-out.txt'
    $inFile = Join-Path $Directory 'bat-console-in.txt'
    Remove-Item -LiteralPath $outFile -ErrorAction SilentlyContinue
    $textIn = $InputText -replace "`r?`n", "`r`n"
    if (-not $textIn.EndsWith("`r`n")) { $textIn += "`r`n" }
    [IO.File]::WriteAllText($inFile, $textIn, [Text.Encoding]::ASCII)
    $savedPath = $env:PATH
    Push-Location $Directory
    try {
        if ($PathPrefix) { $env:PATH = $PathPrefix + ';' + $savedPath }
        # The input arrives through a pipe, not a file handle: the .bat runs
        # chcp 65001 first, and chcp drains a redirected input file before the
        # script can read the answer. A pipe keeps the whole line for Read-Host.
        & cmd /c "type `"$inFile`" | `"$FileName`" $Arguments > `"$outFile`" 2>&1"
        $code = $LASTEXITCODE
        $text = ''
        if (Test-Path -LiteralPath $outFile) { $text = [IO.File]::ReadAllText($outFile) }
        return @{ Exit = $code; Text = $text }
    }
    finally {
        $env:PATH = $savedPath
        Pop-Location
    }
}

function New-BatBundle {
    param([string]$Name, [string]$VariantPath)
    $dir = Join-Path $testRoot ("bat-console-{0}" -f $Name)
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $root 'fix-discord-media.bat') -Destination $dir -Force
    Copy-Item -LiteralPath (Join-Path $root 'remove-pins.bat') -Destination $dir -Force
    Copy-Item -LiteralPath $VariantPath -Destination (Join-Path $dir 'fix-discord-media.ps1') -Force
    return $dir
}

# The .bat calls fltmc and powershell as commands. A .cmd stub cannot stand in
# for them: cmd transfers control to another batch file and never returns to the
# caller. Real executables copied from System32 keep that contract:
#   hostname.exe exits 0 silently (elevated);
#   where.exe exits non-zero silently with these arguments (not elevated /
#   declined elevation).
function New-BatPathStubs {
    param([string]$Name, [int]$FltmcExit = 0, [switch]$DeclineElevation)
    $dir = Join-Path $testRoot ("bat-path-{0}" -f $Name)
    Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $okExe = Join-Path $env:SystemRoot 'System32\hostname.exe'
    $failExe = Join-Path $env:SystemRoot 'System32\where.exe'
    if ($FltmcExit -eq 0) { Copy-Item -LiteralPath $okExe -Destination (Join-Path $dir 'fltmc.exe') -Force }
    else { Copy-Item -LiteralPath $failExe -Destination (Join-Path $dir 'fltmc.exe') -Force }
    if ($DeclineElevation) {
        Copy-Item -LiteralPath $failExe -Destination (Join-Path $dir 'powershell.exe') -Force
    }
    return $dir
}

$batElevatedPath = New-BatPathStubs -Name 'elevated' -FltmcExit 0
$batDeclinedPath = New-BatPathStubs -Name 'declined' -FltmcExit 1 -DeclineElevation

# VPN menu, choice 1 (Enter = classic): the real .bat enables the menu, the
# script reads the answer from the console and stops with code 3, hosts untouched.
$batVpn1Hosts = Join-Path $testRoot 'bat-vpn1-hosts.txt'
New-HostsFile $batVpn1Hosts $plainHosts
$before = File-Hash $batVpn1Hosts
$batVpn1Variant = New-Variant -Name 'bat-vpn-choose-1' -Media 'ok' -VpnStub -Runner '@()' -DefaultHosts $batVpn1Hosts
$batVpn1Dir = New-BatBundle -Name 'vpn-choose-1' -VariantPath $batVpn1Variant
$b = Invoke-BatConsole -Directory $batVpn1Dir -FileName 'fix-discord-media.bat' -Arguments '' -InputText '' -PathPrefix $batElevatedPath
Check 'console: fix-discord-media.bat VPN choice 1 stops with code 3 and changes nothing' `
    ($b.Exit -eq 3 -and
     $b.Text.Contains('Classic - stop here') -and
     $b.Text.Contains('With the VPN on') -and
     $b.Text.Contains('VPN is on: TestVPN. Nothing was changed.') -and
     $b.Text.Contains('Finished with exit code 3.') -and
     (File-Hash $batVpn1Hosts) -eq $before) `
    ("exit=$($b.Exit) " + (($b.Text -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 5) -join ' | '))

# VPN menu, choice 2: the same .bat, the answer comes through the console, and
# the pins land in the temp hosts file.
$batVpn2Hosts = Join-Path $testRoot 'bat-vpn2-hosts.txt'
New-HostsFile $batVpn2Hosts $plainHosts
$batVpn2Variant = New-Variant -Name 'bat-vpn-choose-2' -Media 'dead' -AliveStub -VpnStub -Runner '@()' -DefaultHosts $batVpn2Hosts
$batVpn2Dir = New-BatBundle -Name 'vpn-choose-2' -VariantPath $batVpn2Variant
$b = Invoke-BatConsole -Directory $batVpn2Dir -FileName 'fix-discord-media.bat' -Arguments '-NoZapret -NoRestart' -InputText '2' -PathPrefix $batElevatedPath
Check 'console: fix-discord-media.bat VPN choice 2 continues and pins hosts' `
    ($b.Exit -eq 0 -and
     $b.Text.Contains('Classic - stop here') -and
     $b.Text.Contains('Continuing with the VPN on (TestVPN).') -and
     (Count-Lines $batVpn2Hosts '^162\.159\.') -eq 16 -and
     -not $b.Text.Contains('Finished with exit code')) `
    ("exit=$($b.Exit) pins=$(Count-Lines $batVpn2Hosts '^162\.159\.')")

# remove-pins.bat, with the block present: the block goes, the rest stays.
$batRemoveHosts = Join-Path $testRoot 'bat-remove-hosts.txt'
$batWithBlock = "# >>> discord-media-pin (auto) >>>`r`n162.159.141.232 media.discordapp.net`r`n# <<< discord-media-pin (auto) <<<`r`n127.0.0.1 localhost`r`n"
New-HostsFile $batRemoveHosts $batWithBlock
$batRemoveVariant = New-Variant -Name 'bat-remove-pins' -Media 'ok' -Runner '@()' -DefaultHosts $batRemoveHosts
$batRemoveDir = New-BatBundle -Name 'remove-pins' -VariantPath $batRemoveVariant
$b = Invoke-BatConsole -Directory $batRemoveDir -FileName 'remove-pins.bat' -Arguments '' -PathPrefix $batElevatedPath
Check 'console: remove-pins.bat removes the block and confirms it' `
    ($b.Exit -eq 0 -and
     $b.Text.Contains('Removing the pin block from hosts.') -and
     $b.Text.Contains('Done - the pins are removed.') -and
     (Count-Lines $batRemoveHosts 'discord-media-pin') -eq 0 -and
     (Count-Lines $batRemoveHosts '127\.0\.0\.1 localhost') -eq 1) `
    ("exit=$($b.Exit) " + (($b.Text -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 4) -join ' | '))

# remove-pins.bat, no block: says so (the "no" confirmation) and changes nothing.
$batNoBlockHosts = Join-Path $testRoot 'bat-remove-noblock-hosts.txt'
New-HostsFile $batNoBlockHosts $plainHosts
$before = File-Hash $batNoBlockHosts
$batNoBlockVariant = New-Variant -Name 'bat-remove-no-pins' -Media 'ok' -Runner '@()' -DefaultHosts $batNoBlockHosts
$batNoBlockDir = New-BatBundle -Name 'remove-pins-noblock' -VariantPath $batNoBlockVariant
$b = Invoke-BatConsole -Directory $batNoBlockDir -FileName 'remove-pins.bat' -Arguments '' -PathPrefix $batElevatedPath
Check 'console: remove-pins.bat with no block confirms nothing changed' `
    ($b.Exit -eq 0 -and
     $b.Text.Contains('No pin block found - hosts not changed.') -and
     $b.Text.Contains('Done - the pins are removed.') -and
     (File-Hash $batNoBlockHosts) -eq $before) `
    ("exit=$($b.Exit) " + (($b.Text -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 4) -join ' | '))

# Without admin rights the .bat asks for elevation; when elevation is declined
# it says so and runs neither script. This is the .bat half of the refusal path.
$batDeclineHosts = Join-Path $testRoot 'bat-decline-hosts.txt'
New-HostsFile $batDeclineHosts $plainHosts
$before = File-Hash $batDeclineHosts
$batDeclineVariant = New-Variant -Name 'bat-decline' -Media 'ok' -Runner '@()' -DefaultHosts $batDeclineHosts
$batDeclineDir = New-BatBundle -Name 'decline-fix' -VariantPath $batDeclineVariant
$b = Invoke-BatConsole -Directory $batDeclineDir -FileName 'fix-discord-media.bat' -Arguments '' -PathPrefix $batDeclinedPath
Check 'console: fix-discord-media.bat reports a declined elevation prompt' `
    ($b.Text.Contains('Requesting administrator rights...') -and
     $b.Text.Contains('Administrator rights were declined.') -and
     $b.Text.Contains('Right-click this file and choose "Run as administrator".') -and
     -not $b.Text.Contains('was unexpected') -and
     (File-Hash $batDeclineHosts) -eq $before) `
    ("exit=$($b.Exit) " + (($b.Text -split "`r?`n" | Where-Object { $_.Trim() }) -join ' | '))

$batDeclineRemoveDir = New-BatBundle -Name 'decline-remove' -VariantPath $batDeclineVariant
$b = Invoke-BatConsole -Directory $batDeclineRemoveDir -FileName 'remove-pins.bat' -Arguments '' -PathPrefix $batDeclinedPath
Check 'console: remove-pins.bat reports a declined elevation prompt' `
    ($b.Text.Contains('Requesting administrator rights...') -and
     $b.Text.Contains('Administrator rights were declined.') -and
     -not $b.Text.Contains('was unexpected') -and
     (File-Hash $batDeclineHosts) -eq $before) `
    ("exit=$($b.Exit) " + (($b.Text -split "`r?`n" | Where-Object { $_.Trim() }) -join ' | '))

# The script itself refuses a system hosts write without admin rights: driven
# through the real .bat with a variant whose Test-Admin answers false.
$batNoAdminHosts = Join-Path $testRoot 'bat-no-admin-hosts.txt'
New-HostsFile $batNoAdminHosts $plainHosts
$before = File-Hash $batNoAdminHosts
$batNoAdminVariant = New-Variant -Name 'bat-no-admin' -SystemFile -NotAdmin -Media 'ok' -Runner '@()' -DefaultHosts $batNoAdminHosts
$batNoAdminDir = New-BatBundle -Name 'no-admin-fix' -VariantPath $batNoAdminVariant
$b = Invoke-BatConsole -Directory $batNoAdminDir -FileName 'fix-discord-media.bat' -Arguments '-NoZapret' -PathPrefix $batElevatedPath
Check 'console: fix-discord-media.bat refuses a system hosts write without admin rights' `
    ($b.Exit -eq 1 -and
     $b.Text.Contains('Administrator rights are required to edit the hosts file.') -and
     $b.Text.Contains('Finished with exit code 1.') -and
     -not $b.Text.Contains('Probing Cloudflare addresses') -and
     (File-Hash $batNoAdminHosts) -eq $before) `
    ("exit=$($b.Exit) " + (($b.Text -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 5) -join ' | '))

# ---------- result ----------
Write-Host ''
if ($script:fail -eq 0) {
    Write-Host ("RESULT: all {0} checks passed" -f $script:pass) -ForegroundColor Green
}
else {
    Write-Host ("RESULT: {0} passed, {1} FAILED" -f $script:pass, $script:fail) -ForegroundColor Red
    $script:failures | ForEach-Object { Write-Host ("  - {0}" -f $_) -ForegroundColor Red }
    exit 1
}

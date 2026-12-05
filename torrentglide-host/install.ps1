<#
  Sets up TorrentGlide's torrent service on Windows: downloads rqbit
  (https://github.com/ikatson/rqbit), checks it against the sha256 GitHub
  publishes for it, installs TorrentGlide's native messaging host
  (io.github.torrentglide) for Chrome, Edge, Brave, Vivaldi, Chromium and
  Firefox, and starts rqbit, whose HTTP API is then on http://127.0.0.1:3030.
  No administrator rights are needed.

  Nothing starts at logon. The extension asks the host to start rqbit when
  its page finds it not running, and rqbit runs until you sign out. While a
  TV plays, the host also runs torrentglide-relay.ps1, which TVs stream
  rqbit's files from.
  Everything goes in %LOCALAPPDATA%\TorrentGlide; the browsers find the host
  through HKCU\Software\<browser>\NativeMessagingHosts\io.github.torrentglide.

    powershell -ExecutionPolicy Bypass -File install.ps1              install, update or repair, and start rqbit
    powershell -ExecutionPolicy Bypass -File install.ps1 -Uninstall   remove the host, its registrations and rqbit
    powershell -ExecutionPolicy Bypass -File install.ps1 -HostOnly    write the host and register it, nothing else
    powershell -ExecutionPolicy Bypass -File install.ps1 -RqbitExe <file>
                                         install that rqbit.exe, no download (TorrentGlide-Setup.exe)

  TorrentGlide's Start window runs it from the landing page's site:
    irm https://torrentglide.github.io/install.ps1 | iex
    & ([scriptblock]::Create((irm https://torrentglide.github.io/install.ps1))) -Uninstall

  Environment (optional), or the -Version parameter:
    TORRENTGLIDE_RQBIT_VERSION   rqbit release to install (default v9.1.0)
    TORRENTGLIDE_URL             where rqbit listens (default http://127.0.0.1:3030)
#>
param(
    [switch]$Uninstall,
    [switch]$HostOnly,
    [string]$RqbitExe,
    [string]$Version = $env:TORRENTGLIDE_RQBIT_VERSION
)

# A child scope, so `irm ... | iex` leaves the caller's session settings alone.
& {
    $ErrorActionPreference = 'Stop'
    # Invoke-WebRequest is very slow with a progress bar in Windows PowerShell.
    $ProgressPreference = 'SilentlyContinue'
    Set-StrictMode -Version 3.0
    # Windows PowerShell 5.1 can default to TLS 1.0, which GitHub refuses.
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    $Name = 'torrentglide'
    $HostName = 'io.github.torrentglide'
    $HostVersion = '1.2.0'
    $Repo = 'ikatson/rqbit'
    $DefaultVersion = 'v9.1.0'
    # Who may run the host: the Chrome Web Store's TorrentGlide (Edge, Brave
    # and Vivaldi install it from there too), and the Firefox add-on's gecko id.
    $ChromeOrigin = 'chrome-extension://ankgbfpkdlajgojmgijifehjbkfekhpb/'
    $FirefoxId = '@rangeglide'
    $AppDir = Join-Path $env:LOCALAPPDATA 'TorrentGlide'
    $Exe = Join-Path $AppDir 'rqbit.exe'
    $Download = Join-Path $AppDir 'rqbit.download.exe'
    $HostScript = Join-Path $AppDir 'torrentglide-host.ps1'
    $HostCmd = Join-Path $AppDir 'torrentglide-host.cmd'
    $Manifests = @{ chrome = (Join-Path $AppDir "$HostName.chrome.json"); firefox = (Join-Path $AppDir "$HostName.firefox.json") }
    $Log = Join-Path $AppDir 'rqbit.log'
    $RelayScript = Join-Path $AppDir 'torrentglide-relay.ps1'
    $RelayLog = Join-Path $AppDir 'relay.log'
    $FirewallRule = 'rqbit (TorrentGlide)'
    # TVs reach the relay for rqbit on 3030 at 3040.
    $RelayRule = 'TV relay (TorrentGlide)'
    $RelayPort = 3040
    # Key: where the browser looks for native messaging hosts; Data: its
    # profile folder, there when it's installed.
    $Browsers = @(
        @{ Name = 'Chrome'; Kind = 'chrome'; Key = 'HKCU:\Software\Google\Chrome\NativeMessagingHosts'; Data = Join-Path $env:LOCALAPPDATA 'Google\Chrome\User Data' },
        @{ Name = 'Edge'; Kind = 'chrome'; Key = 'HKCU:\Software\Microsoft\Edge\NativeMessagingHosts'; Data = Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\User Data' },
        @{ Name = 'Brave'; Kind = 'chrome'; Key = 'HKCU:\Software\BraveSoftware\Brave-Browser\NativeMessagingHosts'; Data = Join-Path $env:LOCALAPPDATA 'BraveSoftware\Brave-Browser\User Data' },
        @{ Name = 'Vivaldi'; Kind = 'chrome'; Key = 'HKCU:\Software\Vivaldi\NativeMessagingHosts'; Data = Join-Path $env:LOCALAPPDATA 'Vivaldi\User Data' },
        @{ Name = 'Chromium'; Kind = 'chrome'; Key = 'HKCU:\Software\Chromium\NativeMessagingHosts'; Data = Join-Path $env:LOCALAPPDATA 'Chromium\User Data' },
        @{ Name = 'Firefox'; Kind = 'firefox'; Key = 'HKCU:\Software\Mozilla\NativeMessagingHosts'; Data = Join-Path $env:APPDATA 'Mozilla\Firefox' }
    )

    function Write-Status([string]$Message) { Write-Host "${Name}: $Message" }

    function Test-Elevated {
        $principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }

    function Get-RqbitVersion([string]$Path) {
        if (-not (Test-Path -LiteralPath $Path)) { return $null }
        try { return [string](& $Path --version) } catch { return $null }
    }

    # The release to install: its tag, download URL and published sha256
    # (empty when the GitHub API is out of reach).
    function Resolve-Release {
        $v = $Version
        if (-not $v) { $v = $DefaultVersion }
        $tag = 'v' + $v.TrimStart('v')
        $hash = $null
        try {
            $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/tags/$tag" -UseBasicParsing
            $asset = $release.assets | Where-Object { $_.name -eq 'rqbit.exe' } | Select-Object -First 1
            if (-not $asset) { throw "rqbit $tag has no rqbit.exe download" }
            if ($asset.PSObject.Properties['digest'] -and "$($asset.digest)" -like 'sha256:*') {
                $hash = "$($asset.digest)".Substring(7)
            } else {
                Write-Warning "GitHub has no sha256 for rqbit.exe, so the download isn't checked"
            }
        } catch [System.Net.WebException] {
            Write-Warning "couldn't reach the GitHub API ($($_.Exception.Message)), so the download can't be checked against its published sha256"
        }
        return @{ Tag = $tag; Url = "https://github.com/$Repo/releases/download/$tag/rqbit.exe"; Hash = $hash }
    }

    # Downloads and checks rqbit.exe; returns its path, or $null when the
    # installed one is already that version.
    function Get-Rqbit($Release) {
        $want = 'rqbit ' + $Release.Tag.TrimStart('v')
        if ((Get-RqbitVersion $Exe) -eq $want) {
            Write-Status "$want is already installed"
            return $null
        }
        New-Item -ItemType Directory -Force -Path $AppDir | Out-Null
        Write-Status "downloading $($Release.Url)"
        try {
            Invoke-WebRequest -Uri $Release.Url -OutFile $Download -UseBasicParsing
        } catch {
            throw "couldn't download $($Release.Url): $($_.Exception.Message)"
        }
        if ($Release.Hash) {
            $actual = (Get-FileHash -LiteralPath $Download -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($actual -ne $Release.Hash) {
                Remove-Item -LiteralPath $Download -Force
                throw "rqbit.exe doesn't match its published sha256 (expected $($Release.Hash), got $actual)"
            }
            Write-Status 'its sha256 matches the one GitHub published'
        }
        Unblock-File -LiteralPath $Download
        if ((Get-RqbitVersion $Download) -notmatch '^rqbit \d') {
            Remove-Item -LiteralPath $Download -Force
            throw "the downloaded rqbit.exe doesn't run on this system"
        }
        return $Download
    }

    # The same for -RqbitExe: a copy of it, or $null when the installed one is that same file.
    function Copy-Rqbit([string]$Path) {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "there's no rqbit.exe at $Path" }
        if ((Test-Path -LiteralPath $Exe) -and (Get-FileHash -LiteralPath $Exe).Hash -eq (Get-FileHash -LiteralPath $Path).Hash) {
            Write-Status "$(Get-RqbitVersion $Exe) is already installed"
            return $null
        }
        New-Item -ItemType Directory -Force -Path $AppDir | Out-Null
        Copy-Item -LiteralPath $Path -Destination $Download -Force
        if ((Get-RqbitVersion $Download) -notmatch '^rqbit \d') {
            Remove-Item -LiteralPath $Download -Force
            throw "$Path doesn't run on this system"
        }
        return $Download
    }

    # rqbit.exe processes running $Exe, and the headless conhost.exe hosting them.
    function Stop-OurRqbit {
        $procs = @(Get-CimInstance Win32_Process -Filter "Name = 'rqbit.exe' OR Name = 'conhost.exe'" | Where-Object {
                if ($_.Name -eq 'conhost.exe') { return "$($_.CommandLine)".IndexOf($Exe, [StringComparison]::OrdinalIgnoreCase) -ge 0 }
                return "$($_.ExecutablePath)" -eq $Exe
            })
        foreach ($proc in $procs) {
            try {
                Stop-Process -Id $proc.ProcessId -Force -ErrorAction Stop
                if ($proc.Name -eq 'rqbit.exe') { Write-Status "stopped rqbit (pid $($proc.ProcessId))" }
            } catch { }
        }
        if ($procs) {
            Wait-Process -Id ($procs | ForEach-Object { $_.ProcessId }) -Timeout 10 -ErrorAction SilentlyContinue
        }
    }

    # The TV relays the host started, and the headless conhost.exe hosting
    # each: the page starts them again when it needs them.
    function Stop-OurRelay {
        $procs = @(Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe' OR Name = 'conhost.exe'" | Where-Object {
                "$($_.CommandLine)".IndexOf($RelayScript, [StringComparison]::OrdinalIgnoreCase) -ge 0
            })
        foreach ($proc in $procs) {
            try {
                Stop-Process -Id $proc.ProcessId -Force -ErrorAction Stop
                if ($proc.Name -eq 'powershell.exe') { Write-Status "stopped the TV relay (pid $($proc.ProcessId))" }
            } catch { }
        }
    }

    # The browser runs torrentglide-host.cmd for each message TorrentGlide
    # sends, which runs this script. It finds rqbit.exe next to itself.
    $HostSource = @'
# TorrentGlide native messaging host io.github.torrentglide, written by
# install.ps1. The browser starts torrentglide-host.cmd, which runs this, for
# each message: 4 bytes of length, then that much JSON. It answers the same
# way and exits.
#
#   {"type":"ping"}   -> {"ok":true,"host":"<its version>","rqbit":"<rqbit's>"|null}
#   {"type":"start","url":"http://localhost:3030"}
#                     -> {"ok":true,"started":true|false,"version":"9.1.0"}
#   {"type":"discover"}
#                     -> {"ok":true,"devices":[{"location":"<its description's URL>",
#                         "usn":"...","server":"...","address":"<this computer's address
#                         on the network the answer came from>"}]}
#   {"type":"relay","url":"http://localhost:3030"}
#                     -> {"ok":true,"port":3040,"started":true|false}
#   {"type":"relay","url":"http://localhost:3030","stop":true}
#                     -> {"ok":true,"stopped":true|false}
#   any of them, when it fails:
#                        {"ok":false,"error":"<code>","message":"<text>"}
#
# start creates `rqbit server start <Downloads>` through WMI: the browser
# runs its hosts in a job object that ends their child processes with them,
# and WMI's aren't in it. rqbit runs until you sign out, through
# `conhost.exe --headless`, without a window. It listens on the URL's
# address. Whatever already answers there is left alone.
#
# discover asks for UPnP MediaRenderers (TVs) with an SSDP M-SEARCH sent from
# every IPv4 address this computer has, and collects the answers for 2.5 s.
#
# relay creates torrentglide-relay.ps1 (beside this script) the same way,
# for the rqbit at the URL, on the port 10 above rqbit's, on every network:
# TVs stream from it. It passes on reads of rqbit's files (GET and HEAD of
# /torrents/<info hash>/stream/<file>) and nothing else, so rqbit's API stays
# on this computer, and gives rqbit's answers with their header names
# capitalized, which some TVs need. It runs until stopped (stop) or you sign
# out; the one already running is left as it is.
#
# With TORRENTGLIDE_HOST_CLI=start it starts rqbit and says so on the console
# instead (install.ps1 does that); with TORRENTGLIDE_HOST_CLI=discover it
# prints discover's devices; relay and relay-stop do those (the URL in
# TORRENTGLIDE_HOST_URL, as for start).

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Set-StrictMode -Version 3.0
$Exe = Join-Path $PSScriptRoot 'rqbit.exe'
$Log = Join-Path $PSScriptRoot 'rqbit.log'
$Relay = Join-Path $PSScriptRoot 'torrentglide-relay.ps1'
$RelayLog = Join-Path $PSScriptRoot 'relay.log'
$Conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
$DefaultUrl = 'http://127.0.0.1:3030'
# rqbit's own crate logs a line per torrent every second at info.
$RustLog = 'info,rqbit=warn'

function Get-RqbitVersion {
    if (-not (Test-Path -LiteralPath $Exe)) { return $null }
    try { if ([string](& $Exe --version) -match '^rqbit (\S+)') { return $Matches[1] } } catch { }
    return $null
}

function Get-DownloadsFolder {
    try {
        $folders = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
        $path = $folders.'{374DE290-123F-4565-9164-39C4925E467B}'
        if ($path) { return [Environment]::ExpandEnvironmentVariables($path).TrimEnd('\') }
    } catch { }
    return Join-Path $env:USERPROFILE 'Downloads'
}

# One argument of a Windows command line.
function ConvertTo-Argument([string]$Value) {
    if ($Value -and $Value -notmatch '[\s"]') { return $Value }
    return '"' + (($Value -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
}

# What rqbit listens on for a local http:// URL, or $null.
function ConvertTo-ListenAddress([string]$Url) {
    $uri = $null
    if (-not [Uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -ne 'http') { return $null }
    $h = $uri.Host
    if ($h -eq '[::1]') { return "[::1]:$($uri.Port)" }
    if ($h -eq 'localhost' -or $h.EndsWith('.localhost') -or $h -eq '127.0.0.1') { return "127.0.0.1:$($uri.Port)" }
    return $null
}

# What answers at $Addr: its body ('' for an error status), $null when nothing does.
function Get-Body([string]$Addr) {
    try {
        return [string](Invoke-WebRequest -Uri "http://$Addr/" -TimeoutSec 2 -UseBasicParsing).Content
    } catch [System.Net.WebException] {
        if ($_.Exception.Response) { return '' }
        return $null
    } catch {
        return $null
    }
}

# rqbit's version when rqbit answers at $Addr, '' when something else does, $null when nothing does.
function Get-Answer([string]$Addr) {
    $body = Get-Body $Addr
    if ($null -eq $body) { return $null }
    try {
        $json = $body | ConvertFrom-Json
        if ($json.server -eq 'rqbit') { return "$($json.version)" }
    } catch { }
    return ''
}

# rqbit on the URL's address.
function Start-Rqbit([string]$Url) {
    if (-not $Url) { $Url = $DefaultUrl }
    $addr = ConvertTo-ListenAddress $Url
    if (-not $addr) { return [ordered]@{ ok = $false; error = 'bad-url'; message = "not a local http:// address: $Url" } }
    $answer = Get-Answer $addr
    if ($null -ne $answer -and -not $answer) { return [ordered]@{ ok = $false; error = 'port-taken'; message = "something other than rqbit answers at $addr" } }
    # Another rqbit (by hand, say) is left alone.
    if ($answer) { return [ordered]@{ ok = $true; started = $false; version = $answer } }
    $result = Invoke-Rqbit $addr
    if ($result.ok) { return [ordered]@{ ok = $true; started = $true; version = $result.version } }
    return $result
}

# Creates $Arguments (a program and its arguments) through WMI, without a
# window; returns the created process's id, or $null.
function New-HeadlessProcess([string[]]$Arguments) {
    $line = ($Arguments | ForEach-Object { ConvertTo-Argument $_ }) -join ' '
    $startup = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly -Property @{ ShowWindow = [uint16]0 }
    $created = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{
        CommandLine = $line; CurrentDirectory = $PSScriptRoot; ProcessStartupInformation = $startup
    }
    if ($created.ReturnValue -ne 0) { return $null }
    return $created.ProcessId
}

# Runs rqbit with its HTTP API on $Addr and waits until it answers there.
function Invoke-Rqbit([string]$Addr) {
    if (-not (Test-Path -LiteralPath $Exe)) {
        return [ordered]@{ ok = $false; error = 'no-rqbit'; message = "rqbit.exe isn't installed in $PSScriptRoot; run install.ps1 again" }
    }
    $downloads = Get-DownloadsFolder
    New-Item -ItemType Directory -Force -Path $downloads | Out-Null
    $port = [int]($Addr -replace '^.*:', '')
    $logFile = $Log
    $own = @()
    $session = @()
    # Another port gets a peer port, a session and DHT of its own: with rqbit's
    # defaults it would want the port, session and DHT file of the rqbit on
    # 3030, and exit ("Address already in use") while that one runs.
    if ($port -ne ([Uri]$DefaultUrl).Port) {
        $peer = if ($port + 1210 -le 65535) { $port + 1210 } else { $port - 1210 }
        $logFile = Join-Path $PSScriptRoot "rqbit-$port.log"
        $own = @('--listen-port', "$peer", '--disable-dht-persistence')
        $session = @('--persistence-location', (Join-Path $PSScriptRoot "sessions\$port"))
    }
    if (Test-Path -LiteralPath $logFile) { Move-Item -LiteralPath $logFile -Destination "$logFile.1" -Force }
    $id = New-HeadlessProcess (@($Conhost, '--headless', $Exe, '--log-file', $logFile, '--log-file-rust-log', $RustLog,
            '--http-api-listen-addr', $Addr) + $own + @('server', 'start') + $session + @($downloads))
    if ($null -eq $id) {
        return [ordered]@{ ok = $false; error = 'exited'; message = "Windows didn't start rqbit (Win32_Process.Create failed)" }
    }
    for ($i = 0; $i -lt 120; $i++) {
        $answer = Get-Answer $Addr
        if ($answer) { return [ordered]@{ ok = $true; version = $answer } }
        if (-not (Get-Process -Id $id -ErrorAction SilentlyContinue)) {
            $tail = if (Test-Path -LiteralPath $logFile) { (Get-Content -LiteralPath $logFile -Tail 3) -join ' ' } else { '' }
            return [ordered]@{ ok = $false; error = 'exited'; message = "rqbit stopped: $tail" }
        }
        Start-Sleep -Milliseconds 250
    }
    return [ordered]@{ ok = $false; error = 'not-answering'; message = "rqbit started but doesn't answer at $Addr; see $logFile" }
}

# The relay for the rqbit at $Url: rqbit's address, and the relay's port, 10 above rqbit's. $null when $Url isn't local.
function Get-RelayTarget([string]$Url) {
    if (-not $Url) { $Url = $DefaultUrl }
    $addr = ConvertTo-ListenAddress $Url
    if (-not $addr) { return $null }
    $port = [int]($addr -replace '^.*:', '') + 10
    if ($port -gt 65535) { return $null }
    return @{ Rqbit = $addr; Port = $port }
}

# The torrentglide-relay.ps1 processes beside this script that listen on $Port.
function Get-OurRelay([int]$Port) {
    @(Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" | Where-Object {
            $line = "$($_.CommandLine)"
            $line.IndexOf($Relay, [StringComparison]::OrdinalIgnoreCase) -ge 0 -and $line -match "-Port\s+$Port(\s|$)"
        })
}

# The TV relay for the rqbit at $Url, on every network.
function Start-Relay([string]$Url) {
    $target = Get-RelayTarget $Url
    if (-not $target) { return [ordered]@{ ok = $false; error = 'bad-url'; message = "not a local http:// address: $Url" } }
    $body = Get-Body "127.0.0.1:$($target.Port)"
    if ($null -ne $body) {
        if ($body -eq "{`"server`":`"torrentglide-relay`",`"rqbit`":`"$($target.Rqbit)`"}") {
            return [ordered]@{ ok = $true; port = $target.Port; started = $false }
        }
        return [ordered]@{ ok = $false; error = 'port-taken'; message = "something else answers at port $($target.Port), where the TV relay goes" }
    }
    if (-not (Test-Path -LiteralPath $Relay)) {
        return [ordered]@{ ok = $false; error = 'no-relay'; message = "the TV relay isn't installed in $PSScriptRoot; run install.ps1 again" }
    }
    if (Test-Path -LiteralPath $RelayLog) { Move-Item -LiteralPath $RelayLog -Destination "$RelayLog.1" -Force }
    $id = New-HeadlessProcess @($Conhost, '--headless', (Join-Path $PSHOME 'powershell.exe'), '-NoLogo', '-NoProfile', '-NonInteractive',
        '-ExecutionPolicy', 'Bypass', '-File', $Relay, '-Port', "$($target.Port)", '-Rqbit', $target.Rqbit)
    if ($null -eq $id) {
        return [ordered]@{ ok = $false; error = 'exited'; message = "Windows didn't start the TV relay (Win32_Process.Create failed)" }
    }
    for ($i = 0; $i -lt 40; $i++) {
        if ($null -ne (Get-Body "127.0.0.1:$($target.Port)")) { return [ordered]@{ ok = $true; port = $target.Port; started = $true } }
        if (-not (Get-Process -Id $id -ErrorAction SilentlyContinue)) {
            $tail = if (Test-Path -LiteralPath $RelayLog) { (Get-Content -LiteralPath $RelayLog -Tail 3) -join ' ' } else { '' }
            return [ordered]@{ ok = $false; error = 'exited'; message = "the TV relay stopped: $tail" }
        }
        Start-Sleep -Milliseconds 250
    }
    return [ordered]@{ ok = $false; error = 'not-answering'; message = "the TV relay started but doesn't answer at port $($target.Port); see $RelayLog" }
}

# Ends the TV relay for the rqbit at $Url, with the reads it passes on, and the headless conhost.exe that hosts it.
function Stop-Relay([string]$Url) {
    $target = Get-RelayTarget $Url
    if (-not $target) { return [ordered]@{ ok = $false; error = 'bad-url'; message = "not a local http:// address: $Url" } }
    $stopped = $false
    foreach ($proc in (Get-OurRelay $target.Port)) {
        $ids = @($proc.ProcessId)
        $parent = Get-CimInstance Win32_Process -Filter "ProcessId = $($proc.ParentProcessId)" -ErrorAction SilentlyContinue
        if ($parent -and $parent.Name -eq 'conhost.exe') { $ids += $parent.ProcessId }
        foreach ($id in $ids) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
        Wait-Process -Id $ids -Timeout 5 -ErrorAction SilentlyContinue
        $stopped = $true
    }
    return [ordered]@{ ok = $true; stopped = $stopped }
}

# This computer's IPv4 addresses on the networks that are up, but loopback's.
function Get-LocalIPv4 {
    foreach ($interface in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($interface.OperationalStatus -ne 'Up' -or $interface.NetworkInterfaceType -eq 'Loopback') { continue }
        foreach ($unicast in $interface.GetIPProperties().UnicastAddresses) {
            if ($unicast.Address.AddressFamily -eq 'InterNetwork') { $unicast.Address }
        }
    }
}

# The MediaRenderers that answer an SSDP M-SEARCH sent from each of this
# computer's addresses within $Seconds, with the address each answer came to.
function Find-Renderers([double]$Seconds = 2.5) {
    $search = [Text.Encoding]::ASCII.GetBytes((@('M-SEARCH * HTTP/1.1', 'HOST: 239.255.255.250:1900', 'MAN: "ssdp:discover"',
                'MX: 2', 'ST: urn:schemas-upnp-org:device:MediaRenderer:1', 'USER-AGENT: TorrentGlide UPnP/1.1', '', '') -join "`r`n"))
    $group = New-Object Net.IPEndPoint ([Net.IPAddress]::Parse('239.255.255.250')), 1900
    $sockets = @()
    foreach ($address in @(Get-LocalIPv4)) {
        try {
            # Bound to the address, and multicast out of its interface: the
            # search goes on every network, and each answer comes back to the
            # socket of the network it came from.
            $client = New-Object Net.Sockets.UdpClient (New-Object Net.IPEndPoint $address, 0)
            $client.Client.SetSocketOption([Net.Sockets.SocketOptionLevel]::IP, [Net.Sockets.SocketOptionName]::MulticastInterface, $address.GetAddressBytes())
            $client.Client.SetSocketOption([Net.Sockets.SocketOptionLevel]::IP, [Net.Sockets.SocketOptionName]::MulticastTimeToLive, 2)
            [void]$client.Send($search, $search.Length, $group)
            $sockets += [pscustomobject]@{ Client = $client; Address = "$address" }
        } catch { }
    }
    $devices = @()
    $seen = @{}
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $resent = $false
    try {
        while ($sockets -and $clock.Elapsed.TotalSeconds -lt $Seconds) {
            # A second search, in case the first was lost.
            if (-not $resent -and $clock.Elapsed.TotalSeconds -ge 0.3) {
                foreach ($socket in $sockets) { try { [void]$socket.Client.Send($search, $search.Length, $group) } catch { } }
                $resent = $true
            }
            $any = $false
            foreach ($socket in $sockets) {
                while ($socket.Client.Available -gt 0) {
                    $any = $true
                    $from = New-Object Net.IPEndPoint ([Net.IPAddress]::Any), 0
                    try { $reply = [Text.Encoding]::ASCII.GetString($socket.Client.Receive([ref]$from)) } catch { continue }
                    if ($reply -notmatch '^HTTP/1\.[01] 200') { continue }
                    $headers = @{}
                    foreach ($line in $reply -split "`r?`n") {
                        if ($line -match '^([^:\s]+):\s*(.*?)\s*$') { $headers[$Matches[1].ToLowerInvariant()] = $Matches[2] }
                    }
                    $location = "$($headers['location'])"
                    # Once per network: the page picks the one the TV is on.
                    $key = "$location $($socket.Address)"
                    if ($location -notmatch '^http://' -or $seen.ContainsKey($key)) { continue }
                    $seen[$key] = $true
                    $devices += [ordered]@{ location = $location; usn = "$($headers['usn'])"; server = "$($headers['server'])"; address = $socket.Address }
                }
            }
            if (-not $any) { Start-Sleep -Milliseconds 50 }
        }
    } finally {
        foreach ($socket in $sockets) { $socket.Client.Close() }
    }
    return , $devices
}

function Read-Exactly($Stream, [int]$Count) {
    $buffer = New-Object byte[] $Count
    $read = 0
    while ($read -lt $Count) {
        $n = $Stream.Read($buffer, $read, $Count - $read)
        if ($n -le 0) { return $null }
        $read += $n
    }
    return , $buffer
}

function Send-Message($Reply) {
    # -Depth: discover's devices are three levels down, past the default of two.
    $bytes = [Text.Encoding]::UTF8.GetBytes(($Reply | ConvertTo-Json -Compress -Depth 5))
    $stdout = [Console]::OpenStandardOutput()
    $stdout.Write([BitConverter]::GetBytes([int]$bytes.Length), 0, 4)
    $stdout.Write($bytes, 0, $bytes.Length)
    $stdout.Flush()
}

if ($env:TORRENTGLIDE_HOST_CLI -eq 'start') {
    $result = Start-Rqbit $env:TORRENTGLIDE_HOST_URL
    if (-not $result.ok) {
        [Console]::Error.WriteLine($result.message)
        exit 1
    }
    if ($result.started) { "started rqbit $($result.version) (log: $Log)" } else { "rqbit $($result.version) is already running" }
    exit 0
}
if ($env:TORRENTGLIDE_HOST_CLI -eq 'discover') {
    ConvertTo-Json -InputObject (Find-Renderers) -Depth 5
    exit 0
}
if ($env:TORRENTGLIDE_HOST_CLI -eq 'relay' -or $env:TORRENTGLIDE_HOST_CLI -eq 'relay-stop') {
    $result = if ($env:TORRENTGLIDE_HOST_CLI -eq 'relay') { Start-Relay $env:TORRENTGLIDE_HOST_URL } else { Stop-Relay $env:TORRENTGLIDE_HOST_URL }
    if (-not $result.ok) {
        [Console]::Error.WriteLine($result.message)
        exit 1
    }
    $result | ConvertTo-Json -Compress
    exit 0
}

try {
    $stdin = [Console]::OpenStandardInput()
    $length = Read-Exactly $stdin 4
    if ($null -eq $length) { exit 0 }
    $message = [Text.Encoding]::UTF8.GetString((Read-Exactly $stdin ([BitConverter]::ToInt32($length, 0)))) | ConvertFrom-Json
    $type = if ($message.PSObject.Properties['type']) { "$($message.type)" } else { '' }
    switch ($type) {
        'ping' { Send-Message ([ordered]@{ ok = $true; host = $HostVersion; rqbit = (Get-RqbitVersion) }) }
        'start' {
            $url = if ($message.PSObject.Properties['url']) { "$($message.url)" } else { '' }
            Send-Message (Start-Rqbit $url)
        }
        'discover' { Send-Message ([ordered]@{ ok = $true; devices = (Find-Renderers) }) }
        'relay' {
            $url = if ($message.PSObject.Properties['url']) { "$($message.url)" } else { '' }
            if ($message.PSObject.Properties['stop'] -and $message.stop -eq $true) { Send-Message (Stop-Relay $url) } else { Send-Message (Start-Relay $url) }
        }
        default { Send-Message ([ordered]@{ ok = $false; error = 'unknown-type'; message = "unknown message: $type" }) }
    }
} catch {
    Send-Message ([ordered]@{ ok = $false; error = 'host-error'; message = "$($_.Exception.Message)" })
}
'@

    # The TV relay the host starts (relay).
    $RelaySource = @'
# TorrentGlide TV relay, written by install.ps1.
#
#   powershell -File torrentglide-relay.ps1 -Port <port> -Rqbit <rqbit's address, 127.0.0.1:3030>
#
# Listens on <port> on every network and passes TVs' reads of rqbit's files
# (GET and HEAD of /torrents/<info hash>/stream/<file>[/<name>]) on to rqbit,
# one request per connection, each in a runspace of its own. Nothing else of
# rqbit's API is reachable through it. rqbit (hyper) writes header names in
# lowercase, and some TVs look for "Content-Length" and "Content-Range" as
# written: their players give up on rqbit's answers. The relay writes them
# capitalized, and adds the DLNA headers TVs ask for. GET / says what it is,
# for the host. The host ends it to stop it; its reads end with it.
param([int]$Port, [string]$Rqbit)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 3.0
$Log = Join-Path $PSScriptRoot 'relay.log'

# One connection: the TV's request, rqbit's answer.
$Handler = {
    param([Net.Sockets.TcpClient]$Client, [string]$Rqbit)
    # Runspaces don't take the script's settings.
    $ErrorActionPreference = 'Stop'
    $latin1 = [Text.Encoding]::GetEncoding(28591)
    $features = 'DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000'
    $tv = $Client.GetStream()
    $up = $null
    function Send-Text($Stream, [string]$Text) {
        $bytes = $latin1.GetBytes($Text)
        $Stream.Write($bytes, 0, $bytes.Length)
    }
    function Send-Answer([int]$Code, [string]$Reason, [string]$Body = '', [string]$Type = 'text/plain') {
        if (-not $Body) { $Body = "$Reason`n" }
        Send-Text $tv "HTTP/1.1 $Code $Reason`r`nContent-Type: $Type`r`nContent-Length: $($Body.Length)`r`nConnection: close`r`n`r`n$Body"
    }
    # The head of what comes on $Stream (its lines, each with its CRLF), and the bytes of it read past the head.
    function Read-Head($Stream, [int]$Limit) {
        $buffer = New-Object byte[] $Limit
        $length = 0
        while ($length -lt $Limit) {
            $n = $Stream.Read($buffer, $length, $Limit - $length)
            if ($n -le 0) { return $null }
            $length += $n
            $end = $latin1.GetString($buffer, 0, $length).IndexOf("`r`n`r`n")
            if ($end -ge 0) {
                return @{ Head = $latin1.GetString($buffer, 0, $end + 2); Rest = $buffer; From = $end + 4; To = $length }
            }
        }
        return $null
    }
    try {
        $Client.ReceiveTimeout = 30000
        $request = Read-Head $tv 16384
        if (-not $request) { return }
        $Client.ReceiveTimeout = 0
        if (-not ($request.Head -cmatch '^([A-Z]+) (\S+) HTTP/1\.[01]\r\n')) { Send-Answer 400 'Bad Request'; return }
        $method = $Matches[1]
        $target = $Matches[2]
        $headers = @{}
        foreach ($line in $request.Head -split "`r`n") {
            if ($line -match '^([^:\s]+):[ \t]*(.*?)[ \t]*$') { $headers[$Matches[1].ToLowerInvariant()] = $Matches[2] }
        }
        if ($method -ceq 'GET' -and $target -ceq '/') {
            Send-Answer 200 'OK' "{`"server`":`"torrentglide-relay`",`"rqbit`":`"$Rqbit`"}" 'application/json'
            return
        }
        if ($method -cne 'GET' -and $method -cne 'HEAD') { Send-Answer 405 'Method Not Allowed'; return }
        if ($target -cnotmatch '^/torrents/[0-9a-fA-F]{40}/stream/\d+(/[^?#]*)?$') { Send-Answer 404 'Not Found'; return }

        $null = $Rqbit -match '^\[?([^\[\]]+)\]?:(\d+)$'
        $ip = [Net.IPAddress]::Parse($Matches[1])
        $up = New-Object Net.Sockets.TcpClient ($ip.AddressFamily)
        try { $up.Connect($ip, [int]$Matches[2]) } catch { Send-Answer 502 'Bad Gateway' "rqbit doesn't answer at $Rqbit`n"; return }
        $upstream = $up.GetStream()
        $out = "$method $target HTTP/1.1`r`nHost: $Rqbit`r`n"
        foreach ($name in 'Range', 'If-Range', 'User-Agent', 'Accept') {
            if ($headers.ContainsKey($name.ToLowerInvariant())) { $out += "${name}: $($headers[$name.ToLowerInvariant()])`r`n" }
        }
        Send-Text $upstream "${out}Connection: close`r`n`r`n"

        $answer = Read-Head $upstream 65536
        if (-not $answer) { Send-Answer 502 'Bad Gateway'; return }
        $lines = @($answer.Head -split "`r`n" | Where-Object { $_ })
        $head = New-Object Collections.Generic.List[string]
        $head.Add($lines[0])
        foreach ($line in ($lines | Select-Object -Skip 1)) {
            if ($line -notmatch '^([^:]+):[ \t]*(.*)$') { continue }
            $name = $Matches[1].ToLowerInvariant()
            $value = $Matches[2]
            if ($name -eq 'connection' -or $name -eq 'keep-alive') { continue }
            $title = ($name -split '-' | ForEach-Object { if ($_) { $_.Substring(0, 1).ToUpperInvariant() + $_.Substring(1) } }) -join '-'
            $head.Add("${title}: $value")
        }
        if ($headers.ContainsKey('transfermode.dlna.org')) { $head.Add('transferMode.dlna.org: Streaming') }
        if ($headers.ContainsKey('getcontentfeatures.dlna.org') -and $headers['getcontentfeatures.dlna.org'] -eq '1') { $head.Add("contentFeatures.dlna.org: $features") }
        $head.Add('Connection: close')
        Send-Text $tv (($head -join "`r`n") + "`r`n`r`n")
        if ($answer.To -gt $answer.From) { $tv.Write($answer.Rest, $answer.From, $answer.To - $answer.From) }

        # Until rqbit has said all (it closes) or the TV hangs up, which ends
        # rqbit's read (and frees its stream permit).
        $copy = $upstream.CopyToAsync($tv, 65536)
        $hangUp = $tv.ReadAsync((New-Object byte[] 1), 0, 1)
        [void][Threading.Tasks.Task]::WaitAny([Threading.Tasks.Task[]]@($copy, $hangUp))
    } catch {
    } finally {
        if ($up) { $up.Close() }
        $Client.Close()
    }
}

try {
    $listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Any), $Port
    $listener.Start()
} catch {
    Add-Content -LiteralPath $Log "can't listen on port ${Port}: $($_.Exception.Message)"
    exit 1
}
Add-Content -LiteralPath $Log "relaying port $Port to rqbit at $Rqbit"
$pool = [RunspaceFactory]::CreateRunspacePool(1, 64)
$pool.Open()
$running = New-Object Collections.Generic.List[object]
while ($true) {
    $client = $listener.AcceptTcpClient()
    $shell = [PowerShell]::Create()
    $shell.RunspacePool = $pool
    [void]$shell.AddScript($Handler.ToString()).AddArgument($client).AddArgument($Rqbit)
    $running.Add([pscustomobject]@{ Shell = $shell; Handle = $shell.BeginInvoke() })
    foreach ($done in @($running | Where-Object { $_.Handle.IsCompleted })) {
        try { [void]$done.Shell.EndInvoke($done.Handle) } catch { }
        $done.Shell.Dispose()
        [void]$running.Remove($done)
    }
}
'@

    function Write-HostFiles {
        New-Item -ItemType Directory -Force -Path $AppDir | Out-Null
        [IO.File]::WriteAllText($HostScript, "`$HostVersion = '$HostVersion'`r`n" + $HostSource)
        [IO.File]::WriteAllText($RelayScript, $RelaySource)
        [IO.File]::WriteAllText($HostCmd, "@echo off`r`nrem TorrentGlide native messaging host $HostName, written by install.ps1.`r`n" +
            "powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"%~dp0torrentglide-host.ps1`" %*`r`n")
        foreach ($kind in 'chrome', 'firefox') {
            $manifest = [ordered]@{ name = $HostName; description = 'TorrentGlide: starts the torrent service (rqbit)'; path = $HostCmd; type = 'stdio' }
            if ($kind -eq 'chrome') { $manifest.allowed_origins = @($ChromeOrigin) } else { $manifest.allowed_extensions = @($FirefoxId) }
            [IO.File]::WriteAllText($Manifests[$kind], ($manifest | ConvertTo-Json))
        }
    }

    function Register-Host {
        $added = @()
        foreach ($browser in $Browsers) {
            if (-not (Test-Path -LiteralPath $browser.Data)) { continue }
            try {
                $key = "$($browser.Key)\$HostName"
                New-Item -Path $key -Force | Out-Null
                Set-Item -Path $key -Value $Manifests[$browser.Kind]
                $added += $browser.Name
            } catch {
                Write-Warning "couldn't add the host to $($browser.Name): $($_.Exception.Message)"
            }
        }
        if ($added.Count -gt 0) {
            Write-Status "installed the native messaging host $HostName for $($added -join ', ')"
        } else {
            Write-Warning 'found none of Chrome, Edge, Brave, Vivaldi, Chromium or Firefox; run this again after installing one'
        }
    }

    function Unregister-Host {
        foreach ($browser in $Browsers) {
            $key = "$($browser.Key)\$HostName"
            if (-not (Test-Path -Path $key)) { continue }
            Remove-Item -Path $key -Recurse -Force
            Write-Status "removed the native messaging host from $($browser.Name)"
        }
    }

    # Lets peers connect in, and TVs reach the relay (Windows PowerShell on
    # its port alone). Only possible elevated; returns whether it did.
    function Set-FirewallRule {
        if (-not (Test-Elevated)) { return $false }
        # Drop every rule for this program first: dismissing Windows' firewall
        # prompt leaves block rules behind, and a block rule beats an allow rule.
        Get-NetFirewallApplicationFilter -Program $Exe -ErrorAction SilentlyContinue |
            Get-NetFirewallRule -ErrorAction SilentlyContinue |
            Remove-NetFirewallRule -ErrorAction SilentlyContinue
        New-NetFirewallRule -DisplayName $FirewallRule -Description 'Incoming BitTorrent peer connections for rqbit, added by TorrentGlide.' `
            -Direction Inbound -Program $Exe -Action Allow -Profile Any | Out-Null
        Remove-NetFirewallRule -DisplayName $RelayRule -ErrorAction SilentlyContinue
        New-NetFirewallRule -DisplayName $RelayRule -Description 'TVs on this network streaming from rqbit through TorrentGlide''s relay, added by TorrentGlide.' `
            -Direction Inbound -Program (Join-Path $PSHOME 'powershell.exe') -Protocol TCP -LocalPort $RelayPort -Action Allow -Profile Any | Out-Null
        return $true
    }

    function Install-Service {
        if ($RqbitExe) {
            $newExe = Copy-Rqbit $RqbitExe
        } else {
            $newExe = Get-Rqbit (Resolve-Release)
        }
        if ($newExe) {
            Stop-OurRqbit
            # Antivirus scanners can hold a fresh .exe open for a moment.
            for ($i = 0; ; $i++) {
                try {
                    Move-Item -LiteralPath $newExe -Destination $Exe -Force
                    break
                } catch {
                    if ($i -ge 9) { throw "couldn't replace $($Exe): $($_.Exception.Message)" }
                    Start-Sleep -Seconds 1
                }
            }
        }
        # A relay already running would go on with the old one's code.
        Stop-OurRelay
        $firewall = Set-FirewallRule
        Write-HostFiles
        Register-Host

        $env:TORRENTGLIDE_HOST_CLI = 'start'
        $env:TORRENTGLIDE_HOST_URL = $env:TORRENTGLIDE_URL
        try {
            & powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $HostScript
            $code = $LASTEXITCODE
        } finally {
            Remove-Item Env:TORRENTGLIDE_HOST_CLI
            Remove-Item Env:TORRENTGLIDE_HOST_URL -ErrorAction SilentlyContinue
        }
        if ($code -ne 0) { throw "$(Get-RqbitVersion $Exe) is installed, but didn't start" }

        Write-Host "  folder     $AppDir"
        if (-not $firewall) {
            Write-Host '  firewall   no rules added (that needs an elevated PowerShell); Windows may ask once whether rqbit, and Windows PowerShell for the TV relay, can accept incoming connections'
        }
        Write-Host '  uninstall  & ([scriptblock]::Create((irm https://torrentglide.github.io/install.ps1))) -Uninstall'
        Write-Status 'done. Nothing starts at logon: TorrentGlide starts rqbit when it needs it.'
    }

    function Uninstall-Service {
        Unregister-Host
        Stop-OurRelay
        Stop-OurRqbit
        foreach ($rule in $FirewallRule, $RelayRule) {
            if (Get-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue) {
                if (Test-Elevated) {
                    Remove-NetFirewallRule -DisplayName $rule
                } else {
                    Write-Warning "the firewall rule '$rule' is still there; removing it needs an elevated PowerShell"
                }
            }
        }
        Remove-Item -LiteralPath $Exe, $Download, $HostScript, $HostCmd, $RelayScript, $Manifests.chrome, $Manifests.firefox, $Log, "$Log.1",
            $RelayLog, "$RelayLog.1" -Force -ErrorAction SilentlyContinue
        # sessions\, the torrent lists of the rqbits on other ports than 3030, stays.
        Get-ChildItem -LiteralPath $AppDir -Filter 'rqbit-*.log*' -ErrorAction SilentlyContinue | Remove-Item -Force
        if ((Test-Path -LiteralPath $AppDir) -and -not (Get-ChildItem -LiteralPath $AppDir -Force)) {
            Remove-Item -LiteralPath $AppDir -Force
        }
        Write-Status "uninstalled. Downloaded files and rqbit's own session data were kept."
    }

    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
        throw 'install.ps1 is for Windows; on macOS and Linux, use install.sh'
    }
    if (-not [Environment]::Is64BitOperatingSystem) {
        throw 'rqbit only has a 64-bit Windows build'
    }
    if ($Uninstall) {
        Uninstall-Service
    } elseif ($HostOnly) {
        Write-HostFiles
        Register-Host
    } else {
        Install-Service
    }
}

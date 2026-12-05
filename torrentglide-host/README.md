# torrentglide-host

Sets up TorrentGlide's torrent service: [rqbit](https://github.com/ikatson/rqbit)
and TorrentGlide's native messaging host, `io.github.torrentglide`, on macOS,
Linux and Windows. The landing page's build copies both scripts to
https://torrentglide.github.io/, and the extension's Start window shows the
command that runs them from there.

Nothing starts at login. The extension asks the host to start rqbit when its
page finds rqbit not answering, and rqbit then runs until you log out.

For people who don't open terminals, `packages/build.ts` wraps the scripts
in installers to double-click: `TorrentGlide-Setup.pkg` (macOS, signed and
notarized) and `TorrentGlide-Setup.exe` (Windows, not signed yet), which
TorrentGlide bundles; see [Installers](#installers).

```
 extension page ── runtime.sendNativeMessage ──▶ torrentglide-host ── starts ──▶ rqbit server start <Downloads>
   (ping, start,        (4-byte length + JSON)     (sh / PowerShell)              (HTTP API on 127.0.0.1:3030)
    discover, relay)                                       │                              ▲ stream reads only
                                                           ├── starts ──▶ torrentglide-relay (0.0.0.0:3040) ◀── TVs
                                                           └── SSDP M-SEARCH from every IPv4 address ──▶ TVs
```

The host also does what playing on a TV takes and a page can't: it looks
for TVs (UPnP MediaRenderers) with an SSDP search, and `relay` runs a small
relay on the network that TVs stream rqbit's files from, while rqbit stays
on this computer (see [The host](#the-host)).

## Install

From the site, as Start shows it. macOS (Linux: `wget -qO- … | sh`, since a
fresh Ubuntu has wget and no curl; curl works where it's installed):

```bash
curl -fsSL https://torrentglide.github.io/install.sh | sh
curl -fsSL https://torrentglide.github.io/install.sh | sh -s -- --uninstall
```

Windows (PowerShell):

```powershell
irm https://torrentglide.github.io/install.ps1 | iex
& ([scriptblock]::Create((irm https://torrentglide.github.io/install.ps1))) -Uninstall
```

From a clone: `sh torrentglide-host/install.sh`, or `powershell
-ExecutionPolicy Bypass -File torrentglide-host\install.ps1`.

**Publishing.** A change here reaches users with the next `npm run
landing:deploy`, which rebuilds the site with both scripts at its root (a
landing test checks the build copies them, and that the extension's commands
point at the site). The extension itself doesn't bundle them. GitHub Pages
serves the `.ps1` as `application/octet-stream`; `irm` still returns a
string, so `| iex` works. Everything in `install.sh` runs from `main` at the
end, so a `curl | sh` cut off mid-download runs nothing.

The installers never ask anything and need no administrator rights. Each one
downloads rqbit v9.1.0 from GitHub, checks it against the sha256 the GitHub
API publishes for it (`digest`; without the API it warns and goes on
unchecked), installs the host and its manifests, and starts rqbit at once,
so an open TorrentGlide page turns green. Neither the scripts nor the
installers add the extension to any browser. Run it again to update or
repair; it skips the download when that version is already installed.

| Option | |
| --- | --- |
| `--rqbit <file>` / `-RqbitExe <file>` | installs that rqbit binary instead of downloading one (the installers, which carry it); skipped when the installed one is the same file |
| `--uninstall` / `-Uninstall` | stops rqbit and removes it, the host and its manifests. Downloads and rqbit's session (its torrent list) stay. |
| `--host-only` / `-HostOnly` | writes the host and its manifests, nothing else: no download, no start (the tests use it) |
| `TORRENTGLIDE_RQBIT_VERSION` (or `-Version`) | another rqbit release, such as `v9.0.1` |
| `TORRENTGLIDE_URL` | where rqbit listens, `http://127.0.0.1:3030` by default (the tests use a free port) |

## Installers

`packages/build.ts` builds two installers into `dist/` (not in git), each
carrying rqbit at `install.sh`'s default version (downloaded from GitHub,
checked against the API's sha256, cached in `packages/.cache/`) and the
script, which it runs with `--rqbit` / `-RqbitExe`:

| File | |
| --- | --- |
| `TorrentGlide-Setup.pkg` | macOS Installer package for the current user only, so it asks for no password: Continue, Install, Close. `packages/macos/plugins/InstallerSections.plist` leaves Installer only the welcome and install panes, so there's no Destination Select or Installation Type pane and no "Change Install Location…" button (an old, barely documented Installer mechanism: if a macOS drops it, the panes come back; the domains still keep it in the home folder). No payload: its `postinstall` (`packages/macos/`) runs `install.sh --rqbit` with the rqbit beside it; the output is in Installer's log (Window → Installer Log). rqbit is signed with the Developer ID (hardened runtime, timestamp), the package with the Developer ID Installer certificate, then notarized and stapled, so Gatekeeper opens it without a warning. |
| `TorrentGlide-Setup.exe` | Windows (x64; Arm runs it emulated). A GUI program with no window (`packages/windows/main.go`): it writes `install.ps1` and `rqbit.exe` to a temp folder, runs `install.ps1 -RqbitExe` hidden, and ends with a message box: done, or the end of the error, with the whole output in `%TEMP%\TorrentGlide-Setup.log`. `TorrentGlide-Setup.exe -Uninstall` uninstalls. **Not signed**: SmartScreen says "Windows protected your PC" until the user clicks More info → Run anyway, and Start says so. |

Their texts (welcome and conclusion pages, message boxes) are in
`packages/messages.ts`, in the pages' 12 languages; the .pkg picks by the
system's language, the .exe by Windows' display language.

Build on macOS, with Go:

```bash
bun torrentglide-host/packages/build.ts             # signed and notarized .pkg, unsigned .exe
bun torrentglide-host/packages/build.ts --unsigned  # nothing signed, nothing sent to Apple
bun torrentglide-host/packages/build.ts --exe-only  # the .exe alone; any system with Go
```

Signing needs, once:

1. **Developer ID Application** and **Developer ID Installer** certificates
   in the login keychain (developer.apple.com → Certificates; only the
   Account Holder can create them). With several of a kind, name one in
   `TORRENTGLIDE_SIGN_APP` / `TORRENTGLIDE_SIGN_INSTALLER`.
2. notarytool credentials under the profile `torrentglide`
   (`TORRENTGLIDE_NOTARY_PROFILE` for another), with an app-specific
   password from account.apple.com:
   `xcrun notarytool store-credentials torrentglide --apple-id <id> --team-id <team>`.

The .exe icon, version info and manifest (asInvoker, so no UAC prompt) come
from [go-winres](https://github.com/tc-hib/go-winres), pinned in `build.ts`
and fetched by Go.

**Signing the .exe.** The .exe is to be signed by
[SignPath](https://signpath.org) (free for open-source projects, certificate
by SignPath Foundation), which signs only what a GitHub workflow built from a
public repo's sources. So `.github/workflows/windows-installer.yml` runs in
the public repo, trszdev/torrentglide, which carries `torrentglide-host/`:
started by hand (Actions → Windows installer → Run workflow) or by a
`host-v*` tag, it builds with `--exe-only` on Ubuntu and uploads the
unsigned .exe as the artifact `TorrentGlide-Setup-unsigned`. Once SignPath
is set up, it sends that artifact to SignPath, waits up to an hour for an
approver to approve the request there, and uploads the signed .exe as
`TorrentGlide-Setup`; put it in `dist/` before building the extension.

Setting up SignPath, once:

1. Apply at https://signpath.org/apply. Their conditions
   (https://signpath.org/terms): an OSI-approved license for the whole repo,
   2FA on GitHub and SignPath, and a "Code signing policy" section on the
   project's home page (the repo's README) with "Free code signing provided
   by SignPath.io, certificate by SignPath Foundation", who commits and
   reviews, who approves signing, and a privacy statement. rqbit.exe may ride
   in the installer unsigned; only our own build is signed.
2. In SignPath: link the project to the trusted build system *GitHub.com*,
   and give it an artifact configuration for the zip GitHub stores the
   artifact as, with the metadata SignPath Foundation requires (`VERSION` in
   `build.ts` is the product version):

   ```xml
   <artifact-configuration xmlns="http://signpath.io/artifact-configuration/v1">
     <zip-file>
       <pe-file path="TorrentGlide-Setup.exe" product-name="TorrentGlide" product-version="1.0.0">
         <authenticode-sign />
       </pe-file>
     </zip-file>
   </artifact-configuration>
   ```
3. In the GitHub repo's Settings → Secrets and variables → Actions: the
   variables `SIGNPATH_ORGANIZATION_ID`, `SIGNPATH_PROJECT_SLUG`,
   `SIGNPATH_POLICY_SLUG` and the secret `SIGNPATH_API_TOKEN` (a SignPath
   user with submitter rights). Without the organization id the workflow
   only builds.

A signed .exe still meets SmartScreen's warning until the certificate has
gathered reputation; what it changes at once is the publisher the warning
names.

**Publishing.** TorrentGlide bundles both (its Vite alias
`@torrentglide-host` points here; `Install.tsx` imports them), and Start
saves the one for the system to Downloads and opens it (`downloads.open`).
So build them before the extension: its build fails without `dist/`, and
a change here reaches users with the next extension release. Bump `VERSION` in
`build.ts` when what the installers do changes; a new rqbit version comes
from `install.sh`'s `default_version` (the build checks `install.ps1`
agrees).

## Where things go

| | macOS | Linux | Windows |
| --- | --- | --- | --- |
| folder | `~/Library/Application Support/TorrentGlide` | `~/.local/share/torrentglide` | `%LOCALAPPDATA%\TorrentGlide` |
| in it | `rqbit`, `torrentglide-host`, `torrentglide-relay`, `rqbit.log`, `relay.log` | the same | `rqbit.exe`, `torrentglide-host.ps1` and `.cmd`, `torrentglide-relay.ps1`, the two manifests, `rqbit.log`, `relay.log` |
| manifests | `<browser's folder>/NativeMessagingHosts/io.github.torrentglide.json`; Firefox: `~/Library/Application Support/Mozilla/NativeMessagingHosts/` | `~/.config/<browser>/NativeMessagingHosts/`; Firefox: `~/.mozilla/native-messaging-hosts/` | `HKCU\Software\<browser>\NativeMessagingHosts\io.github.torrentglide` → the manifest's path; Firefox: `HKCU\Software\Mozilla\NativeMessagingHosts\...` |

A browser gets its manifest when its folder exists (on Windows its profile
folder): Chrome, Edge, Brave, Vivaldi, Chromium and Firefox. The Chromium ones
let in `chrome-extension://ankgbfpkdlajgojmgijifehjbkfekhpb/` (the Chrome Web
Store's TorrentGlide, which Edge, Brave and Vivaldi install too), Firefox the
add-on's gecko id. An unpacked build has another id, so the host doesn't
answer it unless its manifest is edited.

rqbit's per-second status lines are filtered out (`RUST_LOG=info,rqbit=warn`,
`--log-file-rust-log` on Windows). Each start moves the last log to
`rqbit.log.1`.

## The host

The browser starts the host for each message and stops it after the answer.
A message is 4 bytes of length in native byte order, then that much JSON;
the answer comes back the same way.

| Message | Answer |
| --- | --- |
| `{"type":"ping"}` | `{"ok":true,"host":"1.2.0","rqbit":"9.1.0"}` (`rqbit` is `null` when its binary is missing) |
| `{"type":"start","url":"http://localhost:3030"}` | `{"ok":true,"started":true,"version":"9.1.0"}`; `started` is false when an rqbit already answered there. |
| `{"type":"discover"}` | `{"ok":true,"devices":[{"location":"http://192.168.1.50:9197/dmr","usn":"uuid:…","server":"…","address":"192.168.1.10"}]}` |
| `{"type":"relay","url":"http://localhost:3030"}` | `{"ok":true,"port":3040,"started":true}`; `started` is false when the relay already ran. |
| `{"type":"relay","url":"http://localhost:3030","stop":true}` | `{"ok":true,"stopped":true}`; `stopped` is false when none ran. |
| any, failing | `{"ok":false,"error":"<code>","message":"<text>"}`: `bad-url` (not `http://` on localhost, 127.0.0.1 or [::1]), `port-taken` (something else answers there), `no-rqbit`, `no-relay`, `exited`, `not-answering`, `no-perl`, `search-failed`, `unknown-type` |

`start` runs `rqbit --http-api-listen-addr <the URL's address> server start
<Downloads>` (`xdg-user-dir DOWNLOAD` on Linux, the Downloads known folder
on Windows) as a process of its own, and answers once rqbit's `GET /`
answers, within 30 s. Whatever already answers there is left alone: another
rqbit (by hand, say) is `started: false`, anything else `port-taken`.
rqbit never listens on the network: TVs go through the relay.

### The TV relay

`relay` starts `torrentglide-relay` (perl beside the host on macOS and
Linux; `torrentglide-relay.ps1` on Windows, created through WMI like rqbit)
for the rqbit at the URL, listening on the port 10 above rqbit's (3040 for
3030) on every network, as a process of its own that runs until `stop` or
logout. It answers once the relay's `GET /` answers. A TV gets
`http://<this computer's address on its network>:3040/torrents/<info
hash>/stream/<file>/<name>`, and the relay:

- passes on GET and HEAD of `/torrents/<info hash>/stream/<file>[/<name>]`
  alone, one request per connection (`Connection: close`, with `Range`,
  `If-Range`, `User-Agent` and `Accept`), and answers anything else 404 or
  405 without asking rqbit: rqbit's API, which has no password, stays off
  the network. Any device on the network can stream rqbit's files while it
  runs;
- writes rqbit's header names capitalized (`Content-Length`,
  `Content-Range`, …). rqbit's hyper writes them in lowercase, which some
  TVs' players don't read: a Platinum-based renderer connected, took rqbit's
  answer and stopped after ~5 s with "unable to play this media source".
  It adds `transferMode.dlna.org: Streaming` and
  `contentFeatures.dlna.org` when the TV asks for them;
- ends rqbit's read when the TV hangs up, so rqbit's 8 stream permits come
  back;
- answers `GET /` with `{"server":"torrentglide-relay","rqbit":"127.0.0.1:3030"}`,
  which is how the host tells it runs (something else on 3040 is
  `port-taken`).

`stop` ends it (found by command line: the relay beside the host, with
that port) and the reads it passes on, and answers once its port is free.
`install.sh` and `install.ps1` stop running relays when they install or
uninstall. On Windows the elevated install adds a firewall rule for Windows
PowerShell on TCP 3040; without one Windows asks once, as for rqbit.

From a terminal: `torrentglide-host --relay [url]` and `--relay-stop [url]`
(Windows: `TORRENTGLIDE_HOST_CLI=relay` or `relay-stop`, the URL in
`TORRENTGLIDE_HOST_URL`). Its log is `relay.log` beside the host.

`discover` sends an SSDP `M-SEARCH` for
`urn:schemas-upnp-org:device:MediaRenderer:1` (MX 2) from a UDP socket bound
to each IPv4 address the computer has but loopback's, multicast out of that
address's interface (`IP_MULTICAST_IF`), twice (0.3 s apart, for a lost
packet), and collects the `200` answers with an `http://` LOCATION for 2.5 s:
one device per LOCATION and address, with `address` the computer's own on
the network the answer came in on, which is where the TV can reach rqbit.
The page reads each description (the TV's name, its AVTransport service)
itself. On macOS and Linux the search is a perl script (`perl -` with the
script on stdin; core `Socket` only), the addresses from `ifconfig` (macOS)
or `ip -4 -o addr` (Linux); on Windows .NET's `UdpClient` and
`NetworkInterface`. `torrentglide-host --discover` (PowerShell:
`TORRENTGLIDE_HOST_CLI=discover`) prints the devices.

On macOS 15 and later, a program that sends to the local network needs the
Local Network permission (System Settings → Privacy & Security → Local
Network). The host runs as the browser's child, so macOS should ask about
the browser, which reaches the TVs itself anyway; not yet checked with a
browser that hadn't been allowed. Without it the search finds nothing.

On another port than 3030 rqbit also gets `--listen-port <port + 1210>`
(`<port − 1210>` past 65535), `--disable-dht-persistence` and `server start
--persistence-location <folder>/sessions/<port>`, and logs to
`rqbit-<port>.log`. With rqbit's defaults it would want the rqbit on 3030's
peer port (4240), session and DHT file, and exit ("Address already in use")
while that one runs. So each port is an rqbit with its own torrent list;
`--uninstall` keeps `sessions/`. The rqbit itself is started:

- **macOS and Linux**: in a new session (`setsid`, or Perl's `POSIX::setsid`
  on macOS, which has no `setsid` command; `nohup` when neither is there), so
  signals to the host's process group don't reach rqbit.
- **Windows**: through WMI (`Win32_Process.Create`), with `conhost.exe
  --headless` and a hidden window. Chrome runs native hosts in a job object
  that ends their child processes with them; WMI's processes aren't in it.

The host is plain sh on macOS and Linux and Windows PowerShell 5.1 on
Windows (`torrentglide-host.cmd` runs `torrentglide-host.ps1`), so it needs
nothing installed. The installers write it from their own text, which is why
the extension can hand out a single file. `torrentglide-host --start [url]`
(PowerShell: `TORRENTGLIDE_HOST_CLI=start`) does the same from a terminal,
and the installers use it.

## Tests

```bash
bun test ./torrentglide-host/test     # also part of the root npm test
```

`test/host.test.ts` runs `install.sh --host-only` in a temporary HOME, then
speaks to the host as a browser does, with `test/fake-rqbit.ts` as rqbit on a
free port: the manifests, ping, start (arguments, environment, surviving the
host's process group), port taken, another rqbit, a remote address, rqbit
missing, discover (against a fake TV that joins the SSDP group on every
interface; skipped where the group can't be joined), the TV relay (against
an rqbit stand-in that writes header names in lowercase: capitalized
answers, DLNA headers, nothing but stream reads passed on, reads ended when
the TV hangs up and by `stop`, port taken), and `--uninstall` (which stops
the relay too). A full install with `--rqbit <fake-rqbit.ts>` checks that
rqbit is that file and nothing but the host goes in the browsers' folders.
It also checks the installers let
in the extension's own ids. `test/packages.test.ts` checks the installers'
texts and what `build.ts` makes of them.

`install.sh` is POSIX sh (dash on Debian and Ubuntu, bash 3.2 as macOS's
`/bin/sh`): keep `shellcheck -s sh install.sh` clean. Test a real install in
a container: on your own computer it writes into your browsers' folders, and
starts rqbit on port 3030 when nothing answers there.

```bash
docker run --rm -v "$PWD/torrentglide-host:/s:ro" ubuntu:24.04 sh -c \
  'apt-get update -qq && apt-get install -y -qq curl ca-certificates >/dev/null && sh /s/install.sh && curl -s localhost:3030/'
```

`install.ps1` needs Windows. Its host's discover also runs in pwsh on Linux
(Docker's `mcr.microsoft.com/powershell`, with `SystemRoot` set to anything):
`TORRENTGLIDE_HOST_CLI=discover pwsh -File <the host>`; start needs WMI.

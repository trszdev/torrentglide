#!/bin/sh
# Sets up TorrentGlide's torrent service on macOS and Linux: downloads rqbit
# (https://github.com/ikatson/rqbit), checks it against the sha256 GitHub
# publishes for it, installs TorrentGlide's native messaging host
# (io.github.torrentglide) for Chrome, Edge, Brave, Vivaldi, Chromium and
# Firefox, and starts rqbit, whose HTTP API is then on http://127.0.0.1:3030.
#
# Nothing starts at login. The extension asks the host to start rqbit when
# its page finds it not running, and rqbit runs until you log out. While a
# TV plays, the host also runs torrentglide-relay (perl), which TVs stream
# rqbit's files from.
#
#   macOS  ~/Library/Application Support/TorrentGlide
#   Linux  ~/.local/share/torrentglide
#
#   sh install.sh                 install, update or repair, and start rqbit
#   sh install.sh --rqbit <file>  the same with that rqbit binary, no download
#                                 (the macOS .pkg, which carries a signed one)
#   sh install.sh --uninstall     remove the host, its manifests and rqbit
#   sh install.sh --host-only     write the host and its manifests, nothing else
#
# TorrentGlide's Start window runs it from the landing page's site:
#   curl -fsSL https://torrentglide.github.io/install.sh | sh
#   curl -fsSL https://torrentglide.github.io/install.sh | sh -s -- --uninstall
#   (on Linux it shows `wget -qO-`: a fresh Ubuntu has no curl)
#
# Environment (optional):
#   TORRENTGLIDE_RQBIT_VERSION  rqbit release to install (default v9.1.0)
#   TORRENTGLIDE_URL            where rqbit listens (default http://127.0.0.1:3030)
#
# Everything happens in main, so a `curl | sh` cut off mid-download runs nothing.

set -eu

name=torrentglide
host_name=io.github.torrentglide
host_version=1.2.0
repo=ikatson/rqbit
default_version=v9.1.0
# Who may run the host: the Chrome Web Store's TorrentGlide (Edge, Brave and
# Vivaldi install it from there too), and the Firefox add-on's gecko id.
chrome_origin=chrome-extension://ankgbfpkdlajgojmgijifehjbkfekhpb/
firefox_id=@rangeglide

say() { printf '%s: %s\n' "$name" "$*"; }
warn() { printf '%s: warning: %s\n' "$name" "$*" >&2; }
die() {
	printf '%s: error: %s\n' "$name" "$*" >&2
	exit 1
}

usage() {
	cat <<EOF
Usage: install.sh [--rqbit <file> | --uninstall | --host-only]

Downloads rqbit $default_version, installs TorrentGlide's native messaging host
($host_name) for Chrome, Edge, Brave, Vivaldi, Chromium and Firefox,
and starts rqbit with its HTTP API on http://127.0.0.1:3030. Nothing starts at
login: TorrentGlide asks the host to start rqbit when it needs it.

  --rqbit <file>  install that rqbit binary instead of downloading one
  --uninstall     remove the host, its manifests and rqbit
                  (downloaded files and rqbit's torrent list are kept)
  --host-only     write the host and its manifests, nothing else

Environment:
  TORRENTGLIDE_RQBIT_VERSION  rqbit release to install (default $default_version)
  TORRENTGLIDE_URL            where rqbit listens (default http://127.0.0.1:3030)
EOF
}

setup_paths() {
	case $(uname -s) in
	Darwin)
		os=macos
		asset=rqbit-osx-universal
		app_dir="$HOME/Library/Application Support/TorrentGlide"
		;;
	Linux)
		os=linux
		case $(uname -m) in
		x86_64 | amd64) asset=rqbit-linux-amd64 ;;
		aarch64 | arm64) asset=rqbit-linux-arm64 ;;
		armv7* | armv8l) asset=rqbit-linux-arm-v7 ;;
		*) die "rqbit has no Linux build for $(uname -m)" ;;
		esac
		config_home=${XDG_CONFIG_HOME:-$HOME/.config}
		app_dir=${XDG_DATA_HOME:-$HOME/.local/share}/$name
		;;
	*) die "unsupported system $(uname -s); on Windows, use install.ps1" ;;
	esac
	bin="$app_dir/rqbit"
	host="$app_dir/torrentglide-host"
	relay="$app_dir/torrentglide-relay"
	log="$app_dir/rqbit.log"
}

setup_fetch() {
	if command -v curl >/dev/null 2>&1; then
		fetch() { curl -fsSL --retry 3 --connect-timeout 20 "$1"; }
		if [ -t 2 ]; then progress=--progress-bar; else progress=-sS; fi
		fetch_file() { curl -fL --retry 3 --connect-timeout 20 "$progress" -o "$2" "$1"; }
	elif command -v wget >/dev/null 2>&1; then
		fetch() { wget -q -T 20 -O - "$1"; }
		fetch_file() { wget -q -T 20 -O "$2" "$1"; }
	else
		die "curl or wget is needed to download rqbit"
	fi
}

sha256() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$1"
	elif command -v shasum >/dev/null 2>&1; then
		shasum -a 256 "$1"
	fi | awk '{ print $1 }'
}

# Sets tag, url and digest (the sha256 GitHub recorded for the asset, or
# empty when the API is out of reach).
resolve_release() {
	version=${TORRENTGLIDE_RQBIT_VERSION:-$default_version}
	tag=v${version#v}
	url="https://github.com/$repo/releases/download/$tag/$asset"
	digest=
	release_url="https://api.github.com/repos/$repo/releases/tags/$tag"
	if json=$(fetch "$release_url" 2>/dev/null); then
		# One "key": value per line; the digest is the one that follows the
		# asset's name (an asset without one says null).
		# shellcheck disable=SC2020 # each of , { } becomes a newline
		asset_digest=$(printf '%s\n' "$json" | tr ',{}' '\n\n\n' | awk -v want="\"$asset\"" '
			/"name":/ { v = $0; sub(/.*"name": */, "", v); found = (v == want); seen = seen || found; next }
			found && /"digest":/ { v = $0; sub(/.*"digest": */, "", v); gsub(/"/, "", v); digest = v }
			END { if (seen) print (digest == "" ? "null" : digest) }')
		case $asset_digest in
		"") die "rqbit $tag has no $asset download" ;;
		sha256:*) digest=${asset_digest#sha256:} ;;
		*) warn "GitHub has no sha256 for $asset, so the download isn't checked" ;;
		esac
	else
		warn "couldn't reach the GitHub API, so the download can't be checked against its published sha256"
	fi
}

# Leaves a checked, runnable binary in $new_bin, or sets new_bin empty when
# the installed one is already that version.
download_rqbit() {
	new_bin=
	installed=$("$bin" --version 2>/dev/null) || installed=
	if [ "$installed" = "rqbit ${tag#v}" ]; then
		say "rqbit ${tag#v} is already installed"
		return
	fi
	mkdir -p "$app_dir"
	tmp="$app_dir/rqbit.download"
	say "downloading $url"
	fetch_file "$url" "$tmp" || die "couldn't download $url"
	if [ -n "$digest" ]; then
		actual=$(sha256 "$tmp")
		if [ -z "$actual" ]; then
			warn "neither sha256sum nor shasum is installed, so the download isn't checked"
		elif [ "$actual" != "$digest" ]; then
			die "$asset doesn't match its published sha256 (expected $digest, got $actual)"
		else
			say "its sha256 matches the one GitHub published"
		fi
	fi
	chmod 755 "$tmp"
	"$tmp" --version >/dev/null 2>&1 || die "the downloaded rqbit ($asset) doesn't run on this system"
	new_bin=$tmp
}

# The same for --rqbit <file>: a copy of it in $new_bin, or new_bin empty
# when the installed one is that same file.
copy_rqbit() {
	new_bin=
	[ -f "$local_rqbit" ] || die "there's no rqbit at $local_rqbit"
	if cmp -s "$local_rqbit" "$bin"; then
		say "$("$bin" --version 2>/dev/null) is already installed"
		return
	fi
	mkdir -p "$app_dir"
	tmp="$app_dir/rqbit.download"
	cp -f "$local_rqbit" "$tmp" || die "couldn't copy $local_rqbit"
	chmod 755 "$tmp"
	"$tmp" --version >/dev/null 2>&1 || die "$local_rqbit doesn't run on this system"
	new_bin=$tmp
}

# --- the native messaging host ---------------------------------------------

# The browser runs it for each message TorrentGlide sends. It's plain sh, so
# it needs nothing installed; it finds rqbit next to itself.
write_host() {
	mkdir -p "$app_dir"
	{
		printf '#!/bin/sh\n# TorrentGlide native messaging host %s, written by install.sh.\nhost_version=%s\n' "$host_name" "$host_version"
		cat <<'EOF'
#
# The browser starts it for each message: 4 bytes of length in native byte
# order, then that much JSON. It answers the same way and exits.
#
#   {"type":"ping"}   -> {"ok":true,"host":"<its version>","rqbit":"<rqbit's>"|null}
#   {"type":"start","url":"http://localhost:3030"}
#                     -> {"ok":true,"started":true|false,"version":"9.1.0"}
#   {"type":"discover"}
#                     -> {"ok":true,"devices":[{"location":"<its description's URL>",
#                         "usn":"…","server":"…","address":"<this computer's address
#                         on the network the answer came from>"}]}
#   {"type":"relay","url":"http://localhost:3030"}
#                     -> {"ok":true,"port":3040,"started":true|false}
#   {"type":"relay","url":"http://localhost:3030","stop":true}
#                     -> {"ok":true,"stopped":true|false}
#   any of them, when it fails:
#                        {"ok":false,"error":"<code>","message":"<text>"}
#
# start runs `rqbit server start <Downloads>` in a session of its own, so it
# outlives the host, which the browser stops after the answer; rqbit runs
# until you log out. It listens on the URL's address. Whatever already
# answers there is left alone.
#
# discover asks for UPnP MediaRenderers (TVs) with an SSDP M-SEARCH sent from
# every IPv4 address this computer has, and collects the answers for 2.5 s.
# It needs perl: sh has no UDP.
#
# relay starts torrentglide-relay (perl, beside this host) for the rqbit at
# the URL, on the port 10 above rqbit's, on every network: TVs stream from it.
# It passes on reads of rqbit's files (GET and HEAD of /torrents/<info
# hash>/stream/<file>) and nothing else, so rqbit's API stays on this
# computer, and gives rqbit's answers with their header names capitalized,
# which some TVs need. It runs until stopped (stop) or you log out; the one
# already running is left as it is.
#
#   torrentglide-host --start [url]   start, from a terminal (install.sh)
#   torrentglide-host --discover      discover's devices, from a terminal
#   torrentglide-host --relay [url]   relay, from a terminal
#   torrentglide-host --relay-stop [url]

set -u
dir=$(cd "$(dirname "$0")" && pwd)
bin="$dir/rqbit"
log="$dir/rqbit.log"
relay="$dir/torrentglide-relay"
relay_log="$dir/relay.log"
default_url=http://127.0.0.1:3030
# rqbit's own crate logs a line per torrent every second at info.
rust_log=info,rqbit=warn
# How long discover waits for answers; TVs answer within the M-SEARCH's MX (2 s).
discover_seconds=2.5

json_str() { printf '"%s"' "$(printf '%s' "$1" | tr -d '\000-\037' | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')"; }

rqbit_version() { "$bin" --version 2>/dev/null | awk 'NR == 1 { print $2 }'; }

downloads_dir() {
	d=
	if [ "$(uname -s)" = Linux ]; then
		d=$(xdg-user-dir DOWNLOAD 2>/dev/null) || d=
		# xdg-user-dir answers $HOME when no Downloads folder is configured.
		case $d in "$HOME" | "$HOME/") d= ;; esac
	fi
	printf '%s\n' "${d:-$HOME/Downloads}"
}

# Sets addr, what rqbit listens on, from a local http:// URL.
parse_url() {
	rest=${1#http://}
	[ "$rest" != "$1" ] || return 1
	hostport=${rest%%/*}
	case $hostport in
	\[::1\]:*) ip='[::1]' port=${hostport#\[::1\]:} ;;
	\[::1\]) ip='[::1]' port=80 ;;
	*:*) ip=${hostport%:*} port=${hostport##*:} ;;
	*) ip=$hostport port=80 ;;
	esac
	case $ip in
	'[::1]') ;;
	localhost | *.localhost | 127.0.0.1) ip=127.0.0.1 ;;
	*) return 1 ;;
	esac
	case $port in "" | *[!0-9]*) return 1 ;; esac
	addr="$ip:$port"
}

# What answers at $1 (else $addr): prints the answer; fails when nothing does.
probe() {
	if command -v curl >/dev/null 2>&1; then
		curl -s --max-time 2 "http://${1:-$addr}/" 2>/dev/null
	else
		out=$(wget -q -T 2 -O - "http://${1:-$addr}/" 2>/dev/null)
		code=$?
		printf '%s' "$out"
		# 8: the server answered with an error status.
		[ $code = 0 ] || [ $code = 8 ]
	fi
}

rqbit_answer() {
	case $1 in *'"server":"rqbit"'*) ;; *) return 1 ;; esac
	printf '%s' "$1" | sed -n 's/.*"version":"\([^"]*\)".*/\1/p'
}

# Runs its arguments in a new session, away from the host's process group.
detach() {
	if command -v setsid >/dev/null 2>&1; then
		exec setsid "$@"
	elif command -v perl >/dev/null 2>&1; then
		# macOS has no setsid command.
		exec perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV or exit 127' "$@"
	else
		exec nohup "$@"
	fi
}

# start <url>: rqbit on the URL's address. Sets started (true|false) and
# version, or error and message and fails.
start() {
	started=false version='' error='' message=''
	if ! parse_url "${1:-$default_url}"; then
		error=bad-url message="not a local http:// address: ${1:-}"
		return 1
	fi
	if answer=$(probe); then
		# Another rqbit (by hand, say) is left alone.
		if version=$(rqbit_answer "$answer"); then return 0; fi
		error=port-taken message="something other than rqbit answers at $addr"
		return 1
	fi
	launch && started=true
}

# Runs rqbit with its HTTP API on $addr and waits until it answers there.
# Sets version, or error and message and fails.
launch() {
	if [ ! -x "$bin" ]; then
		error=no-rqbit message="rqbit isn't installed in $dir; run install.sh again"
		return 1
	fi
	downloads=$(downloads_dir)
	mkdir -p "$downloads"
	set -- --http-api-listen-addr "$addr"
	session=
	# Another port gets a peer port, a session and DHT of its own: with rqbit's
	# defaults it would want the port, session and DHT file of the rqbit on
	# 3030, and exit ("Address already in use") while that one runs.
	if [ "$port" != "${default_url##*:}" ]; then
		peer=$((port + 1210))
		[ "$peer" -le 65535 ] || peer=$((port - 1210))
		session="$dir/sessions/$port"
		log="$dir/rqbit-$port.log"
		set -- "$@" --listen-port "$peer" --disable-dht-persistence
	fi
	set -- "$@" server start
	[ -z "$session" ] || set -- "$@" --persistence-location "$session"
	if [ -s "$log" ]; then mv -f "$log" "$log.1"; fi
	export NO_COLOR=1 RUST_LOG="$rust_log"
	detach "$bin" "$@" "$downloads" </dev/null >>"$log" 2>&1 &
	pid=$!
	i=0
	while [ $i -lt 120 ]; do
		if answer=$(probe) && version=$(rqbit_answer "$answer"); then return 0; fi
		if ! kill -0 "$pid" 2>/dev/null; then
			error=exited message="rqbit stopped: $(tail -n 3 "$log" 2>/dev/null | tr '\n' ' ')"
			return 1
		fi
		sleep 0.25
		i=$((i + 1))
	done
	error=not-answering message="rqbit started but doesn't answer at $addr; see $log"
	return 1
}

# This computer's IPv4 addresses, but loopback's: one M-SEARCH goes out from each.
local_ipv4s() {
	if [ "$(uname -s)" = Linux ] && command -v ip >/dev/null 2>&1; then
		ip -4 -o addr show up 2>/dev/null | sed -n 's/.* inet \([0-9.]*\)\/.*/\1/p'
	else
		# macOS's, and net-tools' "inet addr:" on older Linux.
		ifconfig 2>/dev/null | sed -n 's/^[[:space:]]*inet \(addr:\)\{0,1\}\([0-9.]*\).*/\2/p'
	fi | grep -v '^127\.' | sort -u
}

# The SSDP search, in perl: <seconds to wait> <address>... -> a JSON array of
# the MediaRenderers that answered. Core modules only: perl-base has Socket.
ssdp_search() {
	cat <<'PERL'
use strict;
use Socket qw(PF_INET SOCK_DGRAM IPPROTO_IP IPPROTO_UDP inet_aton sockaddr_in);
my ($wait, @addrs) = @ARGV;
my $linux = $^O eq "linux";
my $IF = eval { Socket::IP_MULTICAST_IF() } || ($linux ? 32 : 9);
my $TTL = eval { Socket::IP_MULTICAST_TTL() } || ($linux ? 33 : 10);
my $now = eval { require Time::HiRes; \&Time::HiRes::time } || sub { time };
my $group = sockaddr_in(1900, inet_aton("239.255.255.250"));
my $search = join("\r\n", "M-SEARCH * HTTP/1.1", "HOST: 239.255.255.250:1900", "MAN: \"ssdp:discover\"",
  "MX: 2", "ST: urn:schemas-upnp-org:device:MediaRenderer:1", "USER-AGENT: TorrentGlide UPnP/1.1", "", "");
my (@socks, %by_fd);
my $rin = "";
for my $addr (@addrs) {
  my $ip = inet_aton($addr) or next;
  socket(my $s, PF_INET, SOCK_DGRAM, IPPROTO_UDP) or next;
  # Bound to the address, and multicast out of its interface: the search
  # goes on every network, and each answer comes back to the socket of the
  # network it came from.
  bind($s, sockaddr_in(0, $ip)) or next;
  setsockopt($s, IPPROTO_IP, $IF, $ip) or next;
  setsockopt($s, IPPROTO_IP, $TTL, pack("C", 2));
  send($s, $search, 0, $group) or next;
  push @socks, [$s, $addr];
  $by_fd{fileno $s} = [$s, $addr];
  vec($rin, fileno $s, 1) = 1;
}
sub str {
  my $v = shift // "";
  $v =~ s/[^\x20-\x7e]/?/g;
  $v =~ s/([\\"])/\\$1/g;
  return "\"$v\"";
}
my (%seen, @out);
my $start = $now->();
my $resent = 0;
while (@socks) {
  my $left = $start + $wait - $now->();
  last if $left <= 0;
  # A second search, in case the first was lost.
  if (!$resent && $now->() - $start >= 0.3) {
    send($_->[0], $search, 0, $group) for @socks;
    $resent = 1;
  }
  my $n = select(my $rout = $rin, undef, undef, $resent ? $left : 0.3);
  next if $n <= 0;
  for my $fd (keys %by_fd) {
    next unless vec($rout, $fd, 1);
    my ($s, $addr) = @{ $by_fd{$fd} };
    defined recv($s, my $reply, 8192, 0) or next;
    next unless $reply =~ m{^HTTP/1\.[01] 200};
    my %h;
    for my $line (split /\r?\n/, $reply) {
      $h{lc $1} = $2 if $line =~ /^([^:\s]+):\s*(.*?)\s*$/;
    }
    my $location = $h{location} // "";
    next unless $location =~ m{^http://}i;
    # Once per network: the page picks the one the TV is on.
    next if $seen{"$location $addr"}++;
    push @out, "{\"location\":" . str($location) . ",\"usn\":" . str($h{usn}) . ",\"server\":" . str($h{server})
      . ",\"address\":" . str($addr) . "}";
  }
}
print "[" . join(",", @out) . "]";
PERL
}

# Sets devices (a JSON array), or error and message and fails.
discover() {
	devices='' error='' message=''
	if ! command -v perl >/dev/null 2>&1; then
		error=no-perl message="looking for TVs needs perl, which isn't installed"
		return 1
	fi
	# shellcheck disable=SC2046 # one argument per address
	if ! devices=$(ssdp_search | perl - "$discover_seconds" $(local_ipv4s) 2>/dev/null) || [ -z "$devices" ]; then
		error=search-failed message="the search for TVs failed"
		return 1
	fi
}

# Sets addr (rqbit's, from the URL) and relay_port: 10 above rqbit's.
relay_parse() {
	if ! parse_url "$1" || [ $((port + 10)) -gt 65535 ]; then
		error=bad-url message="not a local http:// address: $1"
		return 1
	fi
	relay_port=$((port + 10))
}

# "<pid> <port>" for each torrentglide-relay beside this host.
# (Not pgrep: busybox's differs.)
our_relays() {
	{
		if [ -r /proc/self/status ]; then
			for f in /proc/[0-9]*/cmdline; do
				args=$(tr '\0' ' ' <"$f" 2>/dev/null) || continue
				p=${f#/proc/}
				printf '%s %s\n' "${p%/cmdline}" "$args"
			done
		else
			ps -ww -U "$(id -u)" -o pid= -o args=
		fi
	} | while read -r p args; do
		case "$args" in *"$relay "*) ;; *) continue ;; esac
		rest=${args#*"$relay "}
		printf '%s %s\n' "$p" "${rest%% *}"
	done
}

# relay_start <url>: torrentglide-relay for the rqbit at the URL, listening
# on every network. Sets relay_port and started (true|false), or error and
# message and fails.
relay_start() {
	started=false error='' message=''
	relay_parse "${1:-$default_url}" || return 1
	if answer=$(probe "127.0.0.1:$relay_port"); then
		case $answer in
		*"\"server\":\"torrentglide-relay\",\"rqbit\":\"$addr\""*) return 0 ;;
		*)
			error=port-taken message="something else answers at port $relay_port, where the TV relay goes"
			return 1
			;;
		esac
	fi
	if ! command -v perl >/dev/null 2>&1; then
		error=no-perl message="playing on a TV needs perl, which isn't installed"
		return 1
	fi
	if [ ! -f "$relay" ]; then
		error=no-relay message="the TV relay isn't installed in $dir; run install.sh again"
		return 1
	fi
	if [ -s "$relay_log" ]; then mv -f "$relay_log" "$relay_log.1"; fi
	detach perl "$relay" "$relay_port" "$addr" </dev/null >>"$relay_log" 2>&1 &
	pid=$!
	i=0
	while [ $i -lt 40 ]; do
		if probe "127.0.0.1:$relay_port" >/dev/null; then
			started=true
			return 0
		fi
		if ! kill -0 "$pid" 2>/dev/null; then
			error=exited message="the TV relay stopped: $(tail -n 3 "$relay_log" 2>/dev/null | tr '\n' ' ')"
			return 1
		fi
		sleep 0.25
		i=$((i + 1))
	done
	error=not-answering message="the TV relay started but doesn't answer at port $relay_port; see $relay_log"
	return 1
}

# relay_stop <url>: stops the relay for the rqbit at the URL, and the reads
# it passes on. Sets stopped (true|false), or error and message and fails.
relay_stop() {
	stopped=false error='' message=''
	relay_parse "${1:-$default_url}" || return 1
	for p in $(our_relays | awk -v port="$relay_port" '$2 == port { print $1 }'); do
		# It ends its reads on TERM.
		kill "$p" 2>/dev/null && stopped=true
	done
	# The port is free once nothing answers there.
	i=0
	while [ "$stopped" = true ] && probe "127.0.0.1:$relay_port" >/dev/null && [ $i -lt 30 ]; do
		sleep 0.1
		i=$((i + 1))
	done
	return 0
}

send() {
	n=$(printf '%s' "$1" | wc -c | tr -d ' ')
	# shellcheck disable=SC2059 # the format is the four length bytes
	printf "$(printf '\\%03o\\%03o\\%03o\\%03o' $((n & 255)) $((n >> 8 & 255)) $((n >> 16 & 255)) $((n >> 24 & 255)))"
	printf '%s' "$1"
}

native() {
	n=$(dd bs=1 count=4 2>/dev/null | od -An -tu4 | tr -d ' \n')
	[ -n "$n" ] || exit 0
	request=$(dd bs=1 count="$n" 2>/dev/null)
	type=$(printf '%s' "$request" | sed -n 's/.*"type" *: *"\([a-z]*\)".*/\1/p')
	url=$(printf '%s' "$request" | sed -n 's/.*"url" *: *"\([^"]*\)".*/\1/p')
	case $type in
	ping)
		v=$(rqbit_version)
		send "{\"ok\":true,\"host\":$(json_str "$host_version"),\"rqbit\":$(if [ -n "$v" ]; then json_str "$v"; else printf null; fi)}"
		;;
	start)
		if start "$url"; then
			send "{\"ok\":true,\"started\":$started,\"version\":$(json_str "$version")}"
		else
			send_error
		fi
		;;
	discover)
		if discover; then
			send "{\"ok\":true,\"devices\":$devices}"
		else
			send_error
		fi
		;;
	relay)
		stop=$(printf '%s' "$request" | sed -n 's/.*"stop" *: *true.*/true/p')
		if [ "$stop" = true ]; then
			if relay_stop "$url"; then
				send "{\"ok\":true,\"stopped\":$stopped}"
			else
				send_error
			fi
		elif relay_start "$url"; then
			send "{\"ok\":true,\"port\":$relay_port,\"started\":$started}"
		else
			send_error
		fi
		;;
	*) send "{\"ok\":false,\"error\":\"unknown-type\",\"message\":$(json_str "unknown message: $type")}" ;;
	esac
}

send_error() { send "{\"ok\":false,\"error\":$(json_str "$error"),\"message\":$(json_str "$message")}"; }

case ${1:-} in
--discover)
	if discover; then
		printf '%s\n' "$devices"
	else
		printf '%s\n' "$message" >&2
		exit 1
	fi
	;;
--start)
	if start "${2:-}"; then
		if [ "$started" = true ]; then
			printf 'started rqbit %s at http://%s (log: %s)\n' "$version" "$addr" "$log"
		else
			printf 'rqbit %s is already running at http://%s\n' "$version" "$addr"
		fi
	else
		printf '%s\n' "$message" >&2
		exit 1
	fi
	;;
--relay)
	if relay_start "${2:-}"; then
		if [ "$started" = true ]; then w=started; else w='already running:'; fi
		printf '%s the TV relay on port %s, for rqbit at http://%s (log: %s)\n' "$w" "$relay_port" "$addr" "$relay_log"
	else
		printf '%s\n' "$message" >&2
		exit 1
	fi
	;;
--relay-stop)
	if relay_stop "${2:-}"; then
		if [ "$stopped" = true ]; then printf 'stopped the TV relay on port %s\n' "$relay_port"; else printf 'no TV relay runs on port %s\n' "$relay_port"; fi
	else
		printf '%s\n' "$message" >&2
		exit 1
	fi
	;;
--version) printf '%s\n' "$host_version" ;;
# The browser passes the extension's origin (Chrome) or the manifest's path (Firefox).
*) native ;;
esac
EOF
	} >"$host.tmp"
	chmod 755 "$host.tmp"
	mv -f "$host.tmp" "$host"
	write_relay
}

# The TV relay the host starts (relay): perl, with core modules only
# (perl-base has Socket and POSIX).
write_relay() {
	{
		printf '#!/usr/bin/perl\n# TorrentGlide TV relay, written by install.sh.\n'
		cat <<'PERL'
#
#   perl torrentglide-relay <port> <rqbit's address, 127.0.0.1:3030>
#
# Listens on <port> on every network and passes TVs' reads of rqbit's files
# (GET and HEAD of /torrents/<info hash>/stream/<file>[/<name>]) on to rqbit,
# one request per connection. Nothing else of rqbit's API is reachable
# through it. rqbit (hyper) writes header names in lowercase, and some TVs
# look for "Content-Length" and "Content-Range" as written: their players
# give up on rqbit's answers. The relay writes them capitalized, and adds the
# DLNA headers TVs ask for. GET / says what it is, for the host. On TERM it
# ends the reads it passes on, and exits.

use strict;
use warnings;
use POSIX ();
use Socket qw(PF_INET PF_INET6 AF_INET6 SOCK_STREAM SOL_SOCKET SO_REUSEADDR IPPROTO_TCP INADDR_ANY SOMAXCONN
  inet_aton inet_pton sockaddr_in sockaddr_in6);

my ($port, $rqbit) = @ARGV;
die "usage: torrentglide-relay <port> <rqbit's address>\n" unless defined $rqbit && $port =~ /^\d+$/;
my ($rqbit_host, $rqbit_port) = $rqbit =~ /^\[?([^\[\]]+)\]?:(\d+)$/ or die "not an address: $rqbit\n";
my $v6 = $rqbit_host =~ /:/;
my $upstream = $v6 ? sockaddr_in6($rqbit_port, inet_pton(AF_INET6, $rqbit_host)) : sockaddr_in($rqbit_port, inet_aton($rqbit_host));
my $features = 'DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000';

socket(my $server, PF_INET, SOCK_STREAM, IPPROTO_TCP) or die "socket: $!\n";
setsockopt($server, SOL_SOCKET, SO_REUSEADDR, 1) or die "setsockopt: $!\n";
bind($server, sockaddr_in($port, INADDR_ANY)) or die "can't listen on port $port: $!\n";
listen($server, SOMAXCONN) or die "listen: $!\n";
$| = 1;
print "relaying port $port to rqbit at $rqbit\n";

my %kids;
$SIG{PIPE} = 'IGNORE';
$SIG{CHLD} = sub {
  while ((my $kid = waitpid(-1, POSIX::WNOHANG())) > 0) { delete $kids{$kid} }
};
$SIG{TERM} = $SIG{INT} = sub {
  kill 'TERM', keys %kids;
  exit 0;
};
while (1) {
  if (!accept(my $client, $server)) {
    # Not a signal: out of files, say. Not a busy loop.
    select(undef, undef, undef, 0.1) unless $! == POSIX::EINTR();
    next;
  } else {
    my $pid = fork;
    if (!defined $pid) {
      close $client;
      next;
    }
    if (!$pid) {
      $SIG{TERM} = $SIG{INT} = $SIG{CHLD} = 'DEFAULT';
      close $server;
      serve($client);
      exit 0;
    }
    $kids{$pid} = 1;
    close $client;
  }
}

sub serve {
  my ($client) = @_;
  my ($head) = read_head($client, 30) or return;
  my ($method, $target) = $head =~ m{^([A-Z]+) (\S+) HTTP/1\.[01]\r\n} or return answer($client, 400, 'Bad Request');
  my %h;
  for (split /\r\n/, $head) {
    $h{ lc $1 } = $2 if /^([^:\s]+):[ \t]*(.*?)[ \t]*$/;
  }
  return answer($client, 200, 'OK', "{\"server\":\"torrentglide-relay\",\"rqbit\":\"$rqbit\"}", 'application/json')
    if $method eq 'GET' && $target eq '/';
  return answer($client, 405, 'Method Not Allowed') unless $method eq 'GET' || $method eq 'HEAD';
  return answer($client, 404, 'Not Found') unless $target =~ m{^/torrents/[0-9a-fA-F]{40}/stream/\d+(?:/[^?#]*)?$};
  my $up;
  socket($up, $v6 ? PF_INET6 : PF_INET, SOCK_STREAM, IPPROTO_TCP) && connect($up, $upstream)
    or return answer($client, 502, 'Bad Gateway', "rqbit doesn't answer at $rqbit\n");
  my $request = "$method $target HTTP/1.1\r\nHost: $rqbit\r\n";
  for my $name ('Range', 'If-Range', 'User-Agent', 'Accept') {
    my $value = $h{ lc $name };
    $request .= "$name: $value\r\n" if defined $value;
  }
  write_all($up, "${request}Connection: close\r\n\r\n") or return;
  pass_on($client, $up, \%h);
}

# rqbit's answer to the TV, its head rewritten, until rqbit has said all
# (it closes: Connection: close) or the TV hangs up, which ends rqbit's read
# (and frees its stream permit).
sub pass_on {
  my ($client, $up, $request) = @_;
  my ($buffer, $sent_head) = ('', 0);
  my $rin = '';
  vec($rin, fileno $client, 1) = 1;
  vec($rin, fileno $up, 1) = 1;
  while (1) {
    select(my $rout = $rin, undef, undef, undef) > 0 or next;
    if (vec($rout, fileno $client, 1)) {
      # The TV hung up; it sends nothing more on a connection that closes.
      return unless sysread($client, my $ignored, 65536);
    }
    next unless vec($rout, fileno $up, 1);
    return unless sysread($up, my $data, 65536);
    if ($sent_head) {
      write_all($client, $data) or return;
      next;
    }
    $buffer .= $data;
    my $end = index($buffer, "\r\n\r\n");
    if ($end < 0) {
      return answer($client, 502, 'Bad Gateway') if length $buffer > 65536;
      next;
    }
    write_all($client, rewrite(substr($buffer, 0, $end), $request) . substr($buffer, $end + 4)) or return;
    ($buffer, $sent_head) = ('', 1);
  }
}

# The response head with capitalized header names, the DLNA ones the TV
# asked for, and Connection: close.
sub rewrite {
  my ($head, $request) = @_;
  my ($status, @lines) = split /\r\n/, $head;
  my @out = ($status);
  for (@lines) {
    my ($name, $value) = /^([^:]+):[ \t]*(.*)$/ or next;
    next if $name =~ /^(?:connection|keep-alive)$/i;
    (my $title = lc $name) =~ s/(^|-)([a-z])/$1\u$2/g;
    push @out, "$title: $value";
  }
  push @out, 'transferMode.dlna.org: Streaming' if defined $request->{'transfermode.dlna.org'};
  push @out, "contentFeatures.dlna.org: $features" if ($request->{'getcontentfeatures.dlna.org'} // '') eq '1';
  return join("\r\n", @out, 'Connection: close', '', '');
}

# The request's head (its lines, each with its CRLF), within $seconds; empty when it doesn't come.
sub read_head {
  my ($sock, $seconds) = @_;
  my $buffer = '';
  my $deadline = time + $seconds;
  while (1) {
    my $end = index($buffer, "\r\n\r\n");
    return substr($buffer, 0, $end + 2) if $end >= 0;
    return if length $buffer > 16384;
    my $left = $deadline - time;
    return if $left <= 0;
    my $rin = '';
    vec($rin, fileno $sock, 1) = 1;
    my $ready = select(my $rout = $rin, undef, undef, $left);
    next if $ready < 0;
    return unless $ready && sysread($sock, $buffer, 4096, length $buffer);
  }
}

sub answer {
  my ($sock, $code, $reason, $body, $type) = @_;
  $body //= "$reason\n";
  $type //= 'text/plain';
  write_all($sock, "HTTP/1.1 $code $reason\r\nContent-Type: $type\r\nContent-Length: " . length($body)
    . "\r\nConnection: close\r\n\r\n$body");
  return;
}

sub write_all {
  my ($sock, $data) = @_;
  while (length $data) {
    my $n = syswrite($sock, $data);
    if (!defined $n) {
      next if $! == POSIX::EINTR();
      return 0;
    }
    substr($data, 0, $n, '');
  }
  return 1;
}
PERL
	} >"$relay.tmp"
	mv -f "$relay.tmp" "$relay"
}

# One "<browser>|<chrome|firefox>|<its folder>|<manifest folder>" line per
# browser. A browser gets the manifest when its folder exists.
browser_dirs() {
	case $os in
	macos)
		s="$HOME/Library/Application Support"
		printf '%s\n' \
			"Chrome|chrome|$s/Google/Chrome|$s/Google/Chrome/NativeMessagingHosts" \
			"Edge|chrome|$s/Microsoft Edge|$s/Microsoft Edge/NativeMessagingHosts" \
			"Brave|chrome|$s/BraveSoftware/Brave-Browser|$s/BraveSoftware/Brave-Browser/NativeMessagingHosts" \
			"Vivaldi|chrome|$s/Vivaldi|$s/Vivaldi/NativeMessagingHosts" \
			"Chromium|chrome|$s/Chromium|$s/Chromium/NativeMessagingHosts" \
			"Firefox|firefox|$s/Firefox|$s/Mozilla/NativeMessagingHosts"
		;;
	linux)
		c=$config_home
		printf '%s\n' \
			"Chrome|chrome|$c/google-chrome|$c/google-chrome/NativeMessagingHosts" \
			"Edge|chrome|$c/microsoft-edge|$c/microsoft-edge/NativeMessagingHosts" \
			"Brave|chrome|$c/BraveSoftware/Brave-Browser|$c/BraveSoftware/Brave-Browser/NativeMessagingHosts" \
			"Vivaldi|chrome|$c/vivaldi|$c/vivaldi/NativeMessagingHosts" \
			"Chromium|chrome|$c/chromium|$c/chromium/NativeMessagingHosts" \
			"Firefox|firefox|$HOME/.mozilla|$HOME/.mozilla/native-messaging-hosts"
		# Ubuntu's Firefox is a snap; it reads ~/.mozilla's manifests through a portal.
		if [ -d "$HOME/snap/firefox" ] && [ ! -d "$HOME/.mozilla" ]; then
			printf '%s\n' "Firefox|firefox|$HOME/snap/firefox|$HOME/.mozilla/native-messaging-hosts"
		fi
		;;
	esac
}

json_path() { printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }

manifest() {
	if [ "$1" = chrome ]; then allowed="\"allowed_origins\": [\"$chrome_origin\"]"; else allowed="\"allowed_extensions\": [\"$firefox_id\"]"; fi
	cat <<EOF
{
  "name": "$host_name",
  "description": "TorrentGlide: starts the torrent service (rqbit)",
  "path": "$(json_path "$host")",
  "type": "stdio",
  $allowed
}
EOF
}

register_host() {
	added=
	while IFS='|' read -r browser kind folder dir; do
		[ -n "$dir" ] && [ -d "$folder" ] || continue
		if mkdir -p "$dir" && manifest "$kind" >"$dir/$host_name.json"; then
			case ", $added, " in *", $browser, "*) ;; *) added="$added${added:+, }$browser" ;; esac
		else
			warn "couldn't add the host to $browser ($dir)"
		fi
	done <<EOF
$(browser_dirs)
EOF
	if [ -n "$added" ]; then
		say "installed the native messaging host $host_name for $added"
	else
		warn "found none of Chrome, Edge, Brave, Vivaldi, Chromium or Firefox; run this again after installing one"
	fi
}

unregister_host() {
	while IFS='|' read -r browser kind folder dir; do
		[ -n "$dir" ] && [ -f "$dir/$host_name.json" ] || continue
		rm -f "$dir/$host_name.json"
		rmdir "$dir" 2>/dev/null || true
		say "removed the native messaging host from $browser"
	done <<EOF
$(browser_dirs)
EOF
}

# This user's `rqbit server` processes running $bin (through an interpreter
# too, as the tests' stand-in). (Not pgrep: busybox's differs.)
our_rqbit_pids() {
	if [ -r /proc/self/status ]; then
		for f in /proc/[0-9]*/cmdline; do
			args=$(tr '\0' ' ' <"$f" 2>/dev/null) || continue
			case $args in
			*"$bin "*" server "*)
				p=${f#/proc/}
				printf '%s\n' "${p%/cmdline}"
				;;
			esac
		done
	else
		ps -U "$(id -u)" -o pid= -o args= | while read -r p args; do
			case "$args " in *"$bin "*" server "*) printf '%s\n' "$p" ;; esac
		done
	fi
}

# The TV relays the host started: the page starts them again when it needs them.
stop_our_relays() {
	if [ -r /proc/self/status ]; then
		for f in /proc/[0-9]*/cmdline; do
			args=$(tr '\0' ' ' <"$f" 2>/dev/null) || continue
			p=${f#/proc/}
			printf '%s %s\n' "${p%/cmdline}" "$args"
		done
	else
		ps -ww -U "$(id -u)" -o pid= -o args=
	fi | while read -r p args; do
		case "$args" in *"$relay "*) kill "$p" 2>/dev/null && say "stopped the TV relay (pid $p)" ;; esac
	done
}

stop_our_rqbit() {
	pids=$(our_rqbit_pids)
	for p in $pids; do
		kill "$p" 2>/dev/null && say "stopped rqbit (pid $p)"
	done
	i=0
	for p in $pids; do
		while kill -0 "$p" 2>/dev/null && [ $i -lt 10 ]; do
			sleep 1
			i=$((i + 1))
		done
		kill -9 "$p" 2>/dev/null || true
	done
}

# --- install / uninstall ----------------------------------------------------

install() {
	if [ -n "$local_rqbit" ]; then
		copy_rqbit
	else
		setup_fetch
		resolve_release
		download_rqbit
	fi
	if [ -n "$new_bin" ]; then
		stop_our_rqbit
		mv -f "$new_bin" "$bin"
	fi
	# A relay already running would go on with the old one's code.
	stop_our_relays
	write_host
	register_host
	"$host" --start "${TORRENTGLIDE_URL:-}" || die "rqbit $("$bin" --version | awk '{ print $2 }') is installed, but didn't start"
	printf '  folder     %s\n' "$app_dir"
	if command -v curl >/dev/null 2>&1; then get='curl -fsSL'; else get='wget -qO-'; fi
	printf '  uninstall  %s https://torrentglide.github.io/install.sh | sh -s -- --uninstall\n' "$get"
	say "done. Nothing starts at login: TorrentGlide starts rqbit when it needs it."
}

uninstall() {
	unregister_host
	stop_our_relays
	stop_our_rqbit
	rm -f "$bin" "$host" "$host.tmp" "$relay" "$relay.tmp" "$app_dir/rqbit.download" "$log" "$log.1" "$app_dir"/rqbit-*.log "$app_dir"/rqbit-*.log.1 \
		"$app_dir/relay.log" "$app_dir/relay.log.1"
	# sessions/, the torrent lists of the rqbits on other ports than 3030, stays.
	rmdir "$app_dir" 2>/dev/null || true
	say "uninstalled. Downloaded files and rqbit's own session data were kept."
}

main() {
	action=install
	local_rqbit=
	while [ $# -gt 0 ]; do
		case $1 in
		--uninstall) action=uninstall ;;
		--host-only) action=host ;;
		--rqbit)
			[ $# -gt 1 ] || die "--rqbit needs a file"
			local_rqbit=$2
			shift
			;;
		-h | --help)
			usage
			exit 0
			;;
		*)
			usage >&2
			die "unknown option $1"
			;;
		esac
		shift
	done
	[ -n "${HOME:-}" ] || die "HOME isn't set"
	if [ "$(id -u)" = 0 ] && [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
		die "don't run this with sudo: it installs for your user. Run it again without sudo."
	fi

	setup_paths
	trap 'rm -f "$app_dir/rqbit.download" "$host.tmp" "$relay.tmp"' EXIT
	trap 'exit 130' INT TERM HUP

	case $action in
	install) install ;;
	uninstall) uninstall ;;
	host)
		write_host
		register_host
		;;
	esac
}

main "$@"

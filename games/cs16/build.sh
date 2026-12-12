#!/bin/bash
# Builds and installs a CS 1.6 mod stack into a Pterodactyl server volume on the Wings node.
# Runs as root on wings-01 (see deploy.sh, started by `mise run cs16:deploy <mode>` on base42).
#
#   ReHLDS (from the egg) + ReGameDLL + Metamod-R + ReUnion + AMX Mod X + ReAPI [+ YaPB]
#   + mode plugins compiled from pinned sources + maps from maps.lock
#
# Safe while the server runs: files are replaced as new inodes, the restart picks them up.
# Never overwritten once present: reunion.cfg (salt) and amxmodx/configs/users.ini, except that the
# admin's password is set to the shared one from deploy.sh (ADMIN_PASSWORD_FILE) when given, and the
# extra admins from ADMINS_FILE are added or have their password updated.
set -euo pipefail

MODE=${1:?usage: build.sh <mode>}
HERE=$(cd "$(dirname "$0")" && pwd)
ENV_FILE=$HERE/modes/$MODE.env
[ -f "$ENV_FILE" ] || { echo "unknown mode '$MODE'" >&2; exit 1; }
# shellcheck disable=SC1090
source "$ENV_FILE"
[ -n "${SERVER_UUID:-}" ] || { echo "SERVER_UUID is not set in modes/$MODE.env" >&2; exit 1; }

VOL=/var/lib/pterodactyl/volumes/$SERVER_UUID
CS=$VOL/cstrike
[ -x "$VOL/hlds_linux" ] || { echo "$VOL is not an installed HLDS server" >&2; exit 1; }

ADMIN_NAME=${ADMIN_NAME:-telenoodle}
CACHE=/var/cache/cs16-build
COMPILER_IMAGE=ghcr.io/parkervcp/games:source   # has the 32-bit libs amxxpc needs
UNPACK_IMAGE=alpine:3.22                        # bsdtar for the .rar map archives
RAR_IMAGE=debian:13-slim                        # unar: for map RARs bsdtar cannot read
WORK=$(mktemp -d /tmp/cs16-build.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
OUT=$WORK/cstrike
mkdir -p "$CACHE" "$OUT"

log() { printf '==> %s\n' "$*"; }

# fetch <name>: download a sources.lock entry into the cache and verify its sha256
fetch() {
    local line sha url file
    line=$(grep -E "^$1[[:space:]]" "$HERE/sources.lock") || { echo "$1 not in sources.lock" >&2; exit 1; }
    read -r _ sha url <<<"$line"
    file=$CACHE/$sha
    if [ ! -f "$file" ]; then curl -fsSL -o "$file.part" "$url"; mv "$file.part" "$file"; fi
    echo "$sha  $file" | sha256sum -c --quiet - || { rm -f "$file"; echo "$1: sha256 mismatch" >&2; exit 1; }
    echo "$file"
}
unzip_to() { python3 -c 'import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$1" "$2"; }

# setcfg <file> <cvar> <value>: set or append a cvar line
setcfg() {
    touch "$1"
    if grep -qE "^[[:space:]]*$2([[:space:]]|$)" "$1"; then sed -i -E "s#^[[:space:]]*$2([[:space:]].*)?\$#$2 $3#" "$1"
    else printf '%s %s\n' "$2" "$3" >>"$1"; fi
}

# --- base stack ---------------------------------------------------------------
log "base stack"
# (fetch results go through variables so a failed download/hash check stops the script)
f=$(fetch regamedll); unzip_to "$f" "$WORK/regamedll"; cp -a "$WORK/regamedll/bin/linux32/cstrike/." "$OUT/"
f=$(fetch metamod); unzip_to "$f" "$OUT"
f=$(fetch amxx-base); tar -xzf "$f" -C "$OUT"
f=$(fetch amxx-cstrike); tar -xzf "$f" -C "$OUT"
f=$(fetch reapi); unzip_to "$f" "$OUT"
f=$(fetch reunion); unzip_to "$f" "$WORK/reunion"
install -D -m 755 "$WORK/reunion/bin/Linux/reunion_mm_i386.so" "$OUT/addons/reunion/reunion_mm_i386.so"
# ReSemiclip: teammates walk through each other (config.ini "team = 3"); enemies still collide
f=$(fetch resemiclip); unzip_to "$f" "$WORK/resemiclip"
install -D -m 755 "$WORK/resemiclip/addons/resemiclip/resemiclip_mm_i386.so" "$OUT/addons/resemiclip/resemiclip_mm_i386.so"
install -m 644 "$WORK/resemiclip/addons/resemiclip/config.ini" "$OUT/addons/resemiclip/config.ini"
if [ "${BOTS:-0}" = 1 ]; then f=$(fetch yapb); tar -xJf "$f" -C "$OUT"; fi

# --- mode plugins (sources -> scripting/, assets -> their game paths) -----------
SCRIPTING=$OUT/addons/amxmodx/scripting
case $MODE in
    gungame)
        f=$(fetch src-gungame); mkdir -p "$WORK/src"; tar -xzf "$f" -C "$WORK/src" --strip-components=1
        cp "$WORK/src/scripting/gungame.sma" "$SCRIPTING/"
        cp "$WORK/src/configs/gungame.cfg" "$OUT/addons/amxmodx/configs/"
        cp "$WORK/src/data/lang/gungame.txt" "$OUT/addons/amxmodx/data/lang/"
        mkdir -p "$OUT/sound"; cp -a "$WORK/src/resources/sound/." "$OUT/sound/"
        ;;
    deathrun)
        f=$(fetch src-deathrun); mkdir -p "$WORK/src"; tar -xzf "$f" -C "$WORK/src" --strip-components=1
        cp -a "$WORK/src/addons/amxmodx/scripting/." "$SCRIPTING/"
        cp -a "$WORK/src/addons/amxmodx/data/." "$OUT/addons/amxmodx/data/"
        ;;
    zombieplague)
        f=$(fetch src-zp50); unzip_to "$f" "$WORK/src"
        f=$(fetch src-zp50-resources); unzip_to "$f" "$WORK/res"
        ZP=$WORK/src/addons/amxmodx
        # sources only, flat in scripting/ (zp50/ is just how the zip groups the core plugins)
        cp "$ZP"/scripting/*.sma "$ZP"/scripting/zp50/*.sma "$SCRIPTING/"
        cp -a "$ZP/scripting/include/." "$SCRIPTING/include/"
        cp "$ZP"/configs/zombieplague.cfg "$ZP"/configs/zombieplague.ini "$ZP"/configs/zp_*.ini "$OUT/addons/amxmodx/configs/"
        cp -a "$ZP/configs/csdm" "$OUT/addons/amxmodx/configs/"
        cp "$ZP"/data/lang/*.txt "$OUT/addons/amxmodx/data/lang/"
        cp -a "$WORK/res/models" "$WORK/res/sound" "$WORK/res/sprites" "$OUT/"
        # what loads, in ZP's own order, minus the lines it ships commented out (money economy etc.)
        PLUGINS=$(tr -d '\r' <"$ZP/configs/plugins-zp50_ammopacks.ini" | grep -E '^[a-z0-9_]+\.amxx' | tr '\n' ' ')
        # atmosphere: rain, fog and thunderclaps under the dark DrkG sky (ZP's default "space" is not installed)
        sed -i -E 's/^(RAIN|FOG) = 0/\1 = 1/; s/^SKY NAMES = .*/SKY NAMES = DrkG/' "$OUT/addons/amxmodx/configs/zombieplague.ini"
        setcfg "$OUT/addons/amxmodx/configs/zombieplague.cfg" zp_thunder_time 90
        ;;
esac
# Kill announcer (plugins/lan_announcer.sma) for modes that list it in PLUGINS: the plugin plus exactly
# the sounds it names between SOUNDS-BEGIN/END, converted to 22 kHz mono 16-bit wav for "spk".
if [[ " ${PLUGINS:-} " == *" lan_announcer.amxx "* ]]; then
    cp "$HERE/plugins/lan_announcer.sma" "$SCRIPTING/"
    f=$(fetch src-quakesounds); mkdir -p "$WORK/qs"; tar -xzf "$f" -C "$WORK/qs" --strip-components=1
    SOUNDS=$(sed -n '/SOUNDS-BEGIN/,/SOUNDS-END/p' "$HERE/plugins/lan_announcer.sma" | grep -o '"[a-z]*"' | tr -d '"' | tr '\n' ' ')
    mkdir -p "$OUT/sound/quake"
    docker run --rm -v "$WORK/qs/sound/quake/standard:/in:ro" -v "$OUT/sound/quake:/out" -e SOUNDS="$SOUNDS" "$UNPACK_IMAGE" sh -c \
        'apk add -q --no-cache ffmpeg >/dev/null && for n in $SOUNDS; do f=$(ls /in/$n.* | head -1) && ffmpeg -loglevel error -y -i "$f" -ac 1 -ar 22050 -c:a pcm_s16le /out/$n.wav || exit 1; done'
    for n in $SOUNDS; do [ -s "$OUT/sound/quake/$n.wav" ] || { echo "announcer sound $n.wav missing" >&2; exit 1; }; done
    log "announcer: $(echo $SOUNDS | wc -w) sounds"
fi
for plugin in ${PLUGINS:-}; do
    sma=${plugin%.amxx}.sma
    log "compiling $sma"
    docker run --rm --network none -u "$(id -u):$(id -g)" -v "$OUT/addons/amxmodx:/a" -w /a/scripting --entrypoint ./amxxpc \
        "$COMPILER_IMAGE" "$sma" "-o../plugins/$plugin" | grep -v -E '^(AMX Mod X Compiler|Copyright|Portions)' || true
    [ -s "$OUT/addons/amxmodx/plugins/$plugin" ] || { echo "compile failed: $sma" >&2; exit 1; }
done

# --- maps ---------------------------------------------------------------------
for map in ${MAPS:-}; do
    [ -f "$CS/maps/$map.bsp" ] && continue
    entry=$(grep -E "^$map[[:space:]]" "$HERE/maps.lock") || { echo "$map not in maps.lock" >&2; exit 1; }
    read -r _ md5 url <<<"$entry"
    log "map $map"
    archive=$CACHE/map-$md5
    [ -f "$archive" ] || curl -fsSL -o "$archive" "$url"
    echo "$md5  $archive" | md5sum -c --quiet - || { rm -f "$archive"; echo "$map: md5 mismatch" >&2; exit 1; }
    mkdir -p "$WORK/map-$map"
    # bsdtar (alpine) reads zip and most rar; RARs with compression filters (zm_italy) need unar.
    # The archive is mounted read-only and only /x is writable.
    if ! docker run --rm -v "$archive:/a:ro" -v "$WORK/map-$map:/x" "$UNPACK_IMAGE" \
        sh -c 'apk add -q --no-cache libarchive-tools >/dev/null && bsdtar -xf /a -C /x' 2>/dev/null; then
        log "map $map: bsdtar failed, unpacking with unar"
        rm -rf "$WORK/map-$map" && mkdir -p "$WORK/map-$map"
        docker run --rm -v "$archive:/a:ro" -v "$WORK/map-$map:/x" "$RAR_IMAGE" sh -c \
            'apt-get update -qq >/dev/null && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq unar >/dev/null && unar -q -D -o /x /a >/dev/null'
    fi
    python3 -I "$HERE/tools/stage_map.py" "$WORK/map-$map" "$OUT" "$CS" "$VOL/valve"
done

# --- install --------------------------------------------------------------------
log "installing into $CS"
# Keep server-specific state; everything else in the stack is managed by this script.
PRESERVE=(addons/amxmodx/configs/users.ini)
for p in "${PRESERVE[@]}"; do [ -f "$CS/$p" ] && rm -f "$OUT/$p"; done
(cd "$OUT" && find . -type d -exec mkdir -p "$CS/{}" \; && find . -type f -exec cp --remove-destination {} "$CS/{}" \;)

# Engine -> Metamod -> plugins
sed -i -E 's|^gamedll_linux .*|gamedll_linux "addons/metamod/metamod_i386.so"|' "$CS/liblist.gam"
{
    echo "linux addons/reunion/reunion_mm_i386.so"
    echo "linux addons/resemiclip/resemiclip_mm_i386.so"
    echo "linux addons/amxmodx/dlls/amxmodx_mm_i386.so"
    [ "${BOTS:-0}" = 1 ] && echo "linux addons/yapb/bin/yapb.so"
} >"$CS/addons/metamod/plugins.ini"

# ReUnion: accept non-Steam clients; the SteamID salt is generated once per server
if [ ! -f "$CS/reunion.cfg" ]; then
    sed -E "s|^SteamIdHashSalt =.*|SteamIdHashSalt = $(openssl rand -hex 24)|" "$WORK/reunion/reunion.cfg" >"$CS/reunion.cfg"
fi
# With sv_lan 1 the official Steam client skips its Steam ticket and arrives as a "no-steam" p.47/p.48
# client, which ReUnion rejects by default (5). Give those an IP-based STEAM_ id (3) instead; on the LAN
# every player connects from their own address. Enforced on every build, the file itself is kept.
sed -i -E 's/^(cid_NoSteam4[78][[:space:]]*=).*/\1 3/' "$CS/reunion.cfg"

# AMXX admin by name + password (SteamIDs are not trustworthy with non-Steam clients)
USERS=$CS/addons/amxmodx/configs/users.ini
ADMIN_PASSWORD=$( [ -s "${ADMIN_PASSWORD_FILE:-}" ] && tr -d '\r\n' <"$ADMIN_PASSWORD_FILE" || true)
case $ADMIN_PASSWORD in *[\"\\\|\&]*) echo "admin password must not contain \" \\ | or &" >&2; exit 1 ;; esac
ADMIN_FLAGS=abcdefghijklmnopqrstu   # everything except "v" (reserved for the server's own loopback entry)
if ! grep -q "^\"$ADMIN_NAME\"" "$USERS"; then
    printf '"%s" "%s" "%s" "a"\n' "$ADMIN_NAME" "${ADMIN_PASSWORD:-$(openssl rand -hex 8)}" "$ADMIN_FLAGS" >>"$USERS"
    log "created admin '$ADMIN_NAME' - password is in cstrike/addons/amxmodx/configs/users.ini (panel file manager)"
elif [ -n "$ADMIN_PASSWORD" ]; then
    sed -i -E "s|^(\"$ADMIN_NAME\" )\"[^\"]*\"|\\1\"$ADMIN_PASSWORD\"|" "$USERS"
fi
# Extra admins, same rights (ADMINS_FILE from deploy.sh: .secrets/cs16-admins, one "name password" per
# line, # comments). Players: name <name> + setinfo _pw "<password>". Taking a line out does not remove
# the admin: delete it from users.ini too (panel file manager).
if [ -s "${ADMINS_FILE:-}" ]; then
    while read -r name pw _ || [ -n "${name:-}" ]; do
        case $name in ''|\#*) continue ;; esac
        [[ $name =~ ^[A-Za-z0-9_-]+$ ]] || { echo "admin name '$name': only letters, digits, _ and -" >&2; exit 1; }
        [[ -n ${pw:-} && $pw != *[\"\\\|\&]* ]] || { echo "admin '$name': missing password, or it has \" \\ | or &" >&2; exit 1; }
        if grep -q "^\"$name\"" "$USERS"; then sed -i -E "s|^(\"$name\" )\"[^\"]*\"|\\1\"$pw\"|" "$USERS"
        else printf '"%s" "%s" "%s" "a"\n' "$name" "$pw" "$ADMIN_FLAGS" >>"$USERS"; log "added admin '$name'"; fi
    done <"$ADMINS_FILE"
fi
for plugin in ${PLUGINS:-}; do grep -qx "$plugin" "$CS/addons/amxmodx/configs/plugins.ini" || echo "$plugin" >>"$CS/addons/amxmodx/configs/plugins.ini"; done

# CSX all-time stats (lan.apps.42.mk leaderboards): rank by nickname - with non-Steam clients ReUnion
# invents the IDs, so a name is the only identity players recognise. Bots stay unranked.
AMXX_CFG=$CS/addons/amxmodx/configs/amxx.cfg
setcfg "$AMXX_CFG" csstats_rank 0
setcfg "$AMXX_CFG" csstats_rankbots 0

# Map rotation and server settings
printf '%s\n' ${MAPS:-} >"$CS/mapcycle.txt"
# The AMXX map menus (amxmodmenu > Changelevel / Vote for map) list configs/maps.ini, which ships with
# the stock Valve maps only: this mode's rotation goes first, the stock maps stay after it.
MAPS_INI=$CS/addons/amxmodx/configs/maps.ini
{
    printf '%s\n' ${MAPS:-}
    grep -v -E '^[[:space:]]*(;|//|$)' "$MAPS_INI" | awk '{print $1}' | grep -vxF -f <(printf '%s\n' ${MAPS:-} x) || true
} >"$MAPS_INI.new"
mv "$MAPS_INI.new" "$MAPS_INI"
CFG=$CS/server.cfg
setcfg "$CFG" hostname "\"$HOSTNAME\""
setcfg "$CFG" sv_lan 1
# server.cfg only runs when the server starts; ReGameDLL's game.cfg runs again on every map change and
# puts its own defaults back (mp_timelimit 20, mp_randomspawn 0). Game rules therefore go in both.
setrule() { setcfg "$CFG" "$1" "$2"; setcfg "$CS/game.cfg" "$1" "$2"; }
# Minutes per map; a mode env can override. GunGame sets its own each map via gg_map_setup.
setrule mp_timelimit "${TIMELIMIT:-10}"
[ ! -f "$CS/addons/amxmodx/configs/gungame.cfg" ] || \
    sed -i -E "s/mp_timelimit [0-9]+/mp_timelimit ${TIMELIMIT:-10}/" "$CS/addons/amxmodx/configs/gungame.cfg"
# Random spawns (RANDOMSPAWN=1 in the mode env): ReGameDLL builds spawn points from maps/<map>.nav, which
# it only loads with its bot support on. bot_enable is read at startup from game_init.cfg (restart to
# apply); bot_quota 0 keeps the bots themselves away. Maps without a .nav use the normal team spawns.
if [ "${RANDOMSPAWN:-0}" = 1 ]; then
    setcfg "$CS/game_init.cfg" bot_enable 1
    setrule mp_randomspawn 1
    setrule bot_quota 0
else
    [ ! -f "$CS/game_init.cfg" ] || sed -i -E '/^[[:space:]]*bot_enable/d' "$CS/game_init.cfg"
    setrule mp_randomspawn 0
fi
# ...and in autoexec.cfg, which runs before the engine starts its Steam session: server.cfg comes too
# late, so the server came up VAC-secure, validated Steam clients' tickets with Steam and kicked them a
# minute or two in with "Unable to connect to Steam". With sv_lan 1 at startup there is no Steam logon.
setcfg "$CS/autoexec.cfg" sv_lan 1
setcfg "$CFG" mapcyclefile '"mapcycle.txt"'
# HTTP fast download (games/cs16/fastdl, mise run cs16:fastdl): clients fetch custom maps, models and
# sounds at LAN speed instead of through the game connection; files it lacks still come the slow way.
setcfg "$CFG" sv_allowdownload 1
setcfg "$CFG" sv_downloadurl "\"http://192.168.101.39:27080/$MODE/\""
if [ "${BOTS:-0}" = 1 ]; then
    setcfg "$CFG" yb_quota "$BOT_QUOTA"
    setcfg "$CFG" yb_quota_mode '"fill"'
else
    sed -i -E '/^[[:space:]]*yb_/d' "$CFG"
fi

chown -R pterodactyl:pterodactyl "$CS"
log "done: $MODE -> $SERVER_UUID (restart the server to load it)"

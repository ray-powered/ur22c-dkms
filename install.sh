#!/bin/sh
# Manage and prepare the patched snd-usb-audio DKMS module for Steinberg UR22C.
#
# User CLI:
#   sudo ./install.sh                  # auto-detect installed kernels, build, install, reload
#   sudo ./install.sh --running        # running kernel only
#   sudo ./install.sh -k <kver>        # specific kernel version
#   sudo ./install.sh --no-reload      # install without reloading snd_usb_audio / PipeWire
#   sudo ./install.sh --remove         # remove DKMS module and restore stock driver
#
# DKMS PRE_BUILD hook (invoked inside /var/lib/dkms/.../build):
#   install.sh --prepare <kernel-release>
set -eu

NAME=ur22c-snd-usb-audio
VER=1.0
SRC=/usr/src/$NAME-$VER
CACHE=${UR22C_CACHE:-/var/cache/$NAME}
GIT_URL=${UR22C_GIT_URL:-https://github.com/gregkh/linux.git}
CGIT_URL=${UR22C_CGIT_URL:-https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git}
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

kver_to_tag() {
    base=${1%%-*}
    case $base in
        *.0) printf 'v%s\n' "${base%.0}" ;;
        *)   printf 'v%s\n' "$base" ;;
    esac
}

fetch_via_git() {
    tag=$1
    dest=$2
    repo="$CACHE/clone.$$.tmp"
    trap 'rm -rf "$dest" "$repo"' EXIT INT TERM
    echo "prepare: fetching sound/usb at $tag via git ($GIT_URL)"
    git -c advice.detachedHead=false clone \
        --depth=1 --filter=blob:none --no-checkout --branch "$tag" \
        "$GIT_URL" "$repo"
    git -C "$repo" sparse-checkout set --no-cone '/sound/usb/*'
    git -C "$repo" checkout -q
    mkdir -p "$dest"
    cp "$repo"/sound/usb/*.c "$repo"/sound/usb/*.h "$dest/"
    [ -f "$repo/sound/usb/Makefile" ] && cp "$repo/sound/usb/Makefile" "$dest/"
    [ -f "$repo/sound/usb/Kconfig" ] && cp "$repo/sound/usb/Kconfig" "$dest/"
    rm -rf "$repo"
}

fetch_via_cgit() {
    tag=$1
    dest=$2
    echo "prepare: falling back to cgit curl ($CGIT_URL)"
    mkdir -p "$dest"
    list=$(curl -sSf --retry 3 --retry-delay 2 \
               "$CGIT_URL/tree/sound/usb?h=$tag" \
           | grep -oE "tree/sound/usb/[A-Za-z0-9_.-]+\?h=" \
           | sed 's|tree/sound/usb/||; s|?h=||' \
           | grep -E '\.(c|h)$|^Makefile$|^Kconfig$' | sort -u)
    [ -n "$list" ] || { echo "prepare: no files listed at $tag" >&2; return 1; }
    printf '%s\n' "$list" | xargs -P 4 -I '{}' \
        curl -sSf --retry 3 --retry-delay 2 -o "$dest/{}" \
             "$CGIT_URL/plain/sound/usb/{}?h=$tag"
}

prepare_source() {
    KVER=${1:?usage: install.sh --prepare <kernel-release>}
    if [ -d "$HERE/.git" ] || [ -d "$HERE/../.git" ]; then
        echo "prepare: refusing to run inside git source tree; run via dkms or inside a build directory" >&2
        exit 1
    fi

    tag=$(kver_to_tag "$KVER")
    echo "prepare: kernel $KVER -> source tag $tag"

    rm -rf "$CACHE"/*.tmp
    dir=$CACHE/$tag
    if [ -f "$dir/.complete" ]; then
        echo "prepare: using cached $dir"
    else
        tmp="$dir.$$.tmp"
        trap 'rm -rf "$tmp"' EXIT INT TERM
        if ! command -v git >/dev/null 2>&1 || ! fetch_via_git "$tag" "$tmp"; then
            rm -rf "$tmp"
            trap 'rm -rf "$tmp"' EXIT INT TERM
            fetch_via_cgit "$tag" "$tmp" || {
                echo "prepare: failed to fetch sound/usb for $tag" >&2
                exit 1
            }
        fi
        for must in quirks-table.h card.c stream.c usbaudio.h format.c; do
            [ -s "$tmp/$must" ] || { echo "prepare: $must missing or empty" >&2; exit 1; }
        done
        rm -rf "$dir"
        mv "$tmp" "$dir"
        : > "$dir/.complete"
        trap - EXIT INT TERM
    fi

    if [ -f "$HERE/manifest.sha256" ] && grep -q "^$tag " "$HERE/manifest.sha256"; then
        echo "prepare: verifying $tag against manifest.sha256"
        grep "^$tag " "$HERE/manifest.sha256" | while read -r _ sum name; do
            have=$(sha256sum "$dir/$name" | cut -d' ' -f1)
            [ "$have" = "$sum" ] || { echo "prepare: $name does not match manifest.sha256" >&2; exit 1; }
        done
    else
        echo "prepare: note - $tag is not in manifest.sha256 (verified via git fetch)"
    fi

    cp "$dir"/*.c "$dir"/*.h .

    if [ -f "$dir/Makefile" ]; then
        awk '
            /\// { next }
            /^obj-\$\(CONFIG_SND_USB_(UA101|USX2Y|US122L)\)/ { next }
            { sub(/^obj-\$\(CONFIG_SND_USB_AUDIO\)/, "obj-m"); print }
        ' "$dir/Makefile" > ./Makefile
    fi
    if [ ! -s ./Makefile ] || ! grep -q 'snd-usb-audio' ./Makefile; then
        cp "$HERE/Makefile.oot" ./Makefile
    fi

    has_0002=0
    has_0003=0
    if grep -q '0x0499, 0x172f' quirks-table.h; then
        echo "prepare: 0002 (UR22C quirk) is already present in upstream quirks-table.h, skipping"
        has_0002=1
    else
        echo "prepare: applying 0002-ur22c.patch"
        patch -p3 --forward < "$HERE/0002-ur22c.patch"
        grep -q '0x0499, 0x172f' quirks-table.h || {
            echo "prepare: UR22C quirk missing from quirks-table.h after patching" >&2
            exit 1
        }
    fi

    if grep -q '0x0499, 0x172f' format.c && grep -q '0xffffffff' format.c; then
        echo "prepare: 0003 (UR22C format fix) is already present in upstream format.c, skipping"
        has_0003=1
    else
        echo "prepare: applying 0003-ur22c-format.patch"
        patch -p3 --forward < "$HERE/0003-ur22c-format.patch"
        grep -q 'format = 1;' format.c || {
            echo "prepare: format fix missing from format.c after patching" >&2
            exit 1
        }
    fi

    if [ "$has_0002" -eq 1 ] && [ "$has_0003" -eq 1 ]; then
        echo "========================================================================"
        echo "prepare: NOTICE - upstream $tag already contains both UR22C patches!"
        echo "prepare: Once booted into $KVER, DKMS is no longer needed:"
        echo "prepare:   sudo $HERE/install.sh --remove"
        echo "========================================================================"
    fi
    echo "prepare: ready"
}

if [ "${1:-}" = "--prepare" ]; then
    shift
    prepare_source "${1:-}"
    exit 0
fi

detect_kernels() {
    for mf in /usr/lib/modules/*/build/Makefile; do
        [ -e "$mf" ] || continue
        d=${mf%/build/Makefile}
        printf '%s\n' "${d#/usr/lib/modules/}"
    done | sort -V
}

prune_cache() {
    [ -d "$CACHE" ] || return 0
    rm -rf "$CACHE"/*.tmp
    keep=""
    for d in /usr/lib/modules/*; do
        [ -d "$d" ] || continue
        keep="$keep $(kver_to_tag "${d#/usr/lib/modules/}")"
    done
    for c in "$CACHE"/v*; do
        [ -d "$c" ] || continue
        t=$(basename "$c")
        case " $keep " in
            *" $t "*) ;;
            *) rm -rf "$c" ;;
        esac
    done
}

find_pipewire_users() {
    for sock in /run/user/*/pipewire-0; do
        [ -S "$sock" ] || continue
        uid=${sock#/run/user/}
        uid=${uid%/pipewire-0}
        user=$(id -nu "$uid" 2>/dev/null || true)
        [ -n "$user" ] || continue
        if runuser -u "$user" -- env \
            "XDG_RUNTIME_DIR=/run/user/$uid" \
            "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus" \
            systemctl --user is-active --quiet pipewire 2>/dev/null; then
            printf '%s:%s\n' "$uid" "$user"
        fi
    done
}

find_usb_audio_devs() {
    for c in /sys/class/sound/card[0-9]*; do
        [ -e "$c" ] || continue
        drv=$(readlink -f "$c/device/driver" 2>/dev/null || true)
        case $drv in
            */snd-usb-audio)
                num=${c##*/card}
                for dev in /dev/snd/*C"$num" /dev/snd/*C"$num"[!0-9]*; do
                    [ -e "$dev" ] && printf '%s\n' "$dev"
                done
                ;;
        esac
    done
    [ -e /dev/snd/seq ] && printf '%s\n' /dev/snd/seq
}

find_non_pw_holders() {
    command -v fuser >/dev/null 2>&1 || return 0
    devs=$(find_usb_audio_devs)
    [ -n "$devs" ] || return 0
    # shellcheck disable=SC2086
    pids=$(fuser $devs 2>/dev/null | tr -s '[:space:]' '\n' | grep -E '^[0-9]+$' | sort -u || true)
    for pid in $pids; do
        comm=$(ps -o comm= -p "$pid" 2>/dev/null || true)
        case $comm in
            ""|pipewire|pipewire-pulse|wireplumber) continue ;;
        esac
        printf '%s\n' "$pid"
    done
}

PW_STOPPED=""

restart_pipewire_users() {
    [ -n "$PW_STOPPED" ] || return 0
    for entry in $PW_STOPPED; do
        uid=${entry%%:*}
        user=${entry#*:}
        echo "restarting PipeWire / WirePlumber for $user (uid $uid)..."
        runuser -u "$user" -- env \
            "XDG_RUNTIME_DIR=/run/user/$uid" \
            "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus" \
            systemctl --user start pipewire.socket pipewire-pulse.socket pipewire pipewire-pulse wireplumber 2>/dev/null || \
        runuser -u "$user" -- env \
            "XDG_RUNTIME_DIR=/run/user/$uid" \
            "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus" \
            systemctl --user start pipewire.socket pipewire wireplumber 2>/dev/null || true
    done
    PW_STOPPED=""
}

reload_audio() {
    if ! grep -q '^snd_usb_audio ' /proc/modules 2>/dev/null; then
        modprobe snd_usb_audio 2>/dev/null || true
        return 0
    fi

    holders=$(find_non_pw_holders || true)
    if [ -n "$holders" ]; then
        echo "The following process(es) are holding USB audio / MIDI devices:"
        for pid in $holders; do
            ps -o pid=,comm=,args= -p "$pid" 2>/dev/null || echo "  $pid"
        done
        if [ -t 0 ]; then
            printf 'Stop these process(es) (SIGTERM) and reload snd_usb_audio? [y/N] '
            read -r ans || ans=
            case $ans in
                y|Y|yes|YES)
                    for pid in $holders; do
                        kill -TERM "$pid" 2>/dev/null || true
                    done
                    i=0
                    while [ "$i" -lt 10 ]; do
                        still=""
                        for pid in $holders; do
                            kill -0 "$pid" 2>/dev/null && still="$still $pid"
                        done
                        [ -z "$still" ] && break
                        sleep 0.2
                        i=$((i + 1))
                    done
                    if [ -n "${still:-}" ]; then
                        echo "warning: process(es) still running ($still); skipping snd_usb_audio reload" >&2
                        return 0
                    fi
                    ;;
                *)
                    echo "skipping snd_usb_audio reload (close them later or reboot to apply)."
                    return 0
                    ;;
            esac
        else
            echo "non-interactive stdin; skipping snd_usb_audio reload (close the processes above and reload manually)." >&2
            return 0
        fi
    fi

    pw_users=$(find_pipewire_users || true)
    if [ -n "$pw_users" ]; then
        trap restart_pipewire_users EXIT INT TERM
        for entry in $pw_users; do
            uid=${entry%%:*}
            user=${entry#*:}
            echo "stopping PipeWire / WirePlumber for $user (uid $uid) before reloading snd_usb_audio..."
            runuser -u "$user" -- env \
                "XDG_RUNTIME_DIR=/run/user/$uid" \
                "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus" \
                systemctl --user stop wireplumber pipewire-pulse pipewire pipewire-pulse.socket pipewire.socket 2>/dev/null || \
            runuser -u "$user" -- env \
                "XDG_RUNTIME_DIR=/run/user/$uid" \
                "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus" \
                systemctl --user stop wireplumber pipewire pipewire.socket 2>/dev/null || true
            PW_STOPPED="$PW_STOPPED $entry"
        done
        sleep 0.3
    fi

    if command -v fuser >/dev/null 2>&1; then
        devs=$(find_usb_audio_devs)
        # shellcheck disable=SC2086
        busy=$([ -n "$devs" ] && fuser $devs 2>/dev/null || true)
        if [ -n "$busy" ]; then
            echo "warning: USB audio device is still held by PIDs ($busy); skipping modprobe -r snd_usb_audio" >&2
            restart_pipewire_users
            trap - EXIT INT TERM
            return 0
        fi
    fi

    echo "reloading snd_usb_audio..."
    if modprobe -r snd_usb_audio; then
        modprobe snd_usb_audio
    else
        echo "warning: could not unload snd_usb_audio; reboot or replug after closing audio apps" >&2
    fi

    restart_pipewire_users
    trap - EXIT INT TERM
}

[ "$(id -u)" = 0 ] || { echo "needs root" >&2; exit 1; }
command -v dkms >/dev/null || { echo "dkms is not installed" >&2; exit 1; }

mode=auto
target_kernel=
reload=1

while [ $# -gt 0 ]; do
    case $1 in
        --remove)    mode=remove ;;
        --all)       mode=auto ;;
        --running)   mode=running ;;
        --no-reload) reload=0 ;;
        -k|--kernel)
            shift
            [ -n "${1:-}" ] || { echo "missing kernel version after -k/--kernel" >&2; exit 1; }
            mode=single
            target_kernel=$1
            ;;
        -h|--help)
            sed -n '2,12p' "$0"
            exit 0
            ;;
        *)
            echo "unknown option: $1" >&2
            exit 1
            ;;
    esac
    shift
done

if [ "$mode" = "remove" ]; then
    dkms remove -m "$NAME" -v "$VER" --all || true
    rm -rf "$SRC"
    echo "removed $NAME/$VER."
    if [ "$reload" -eq 1 ]; then
        reload_audio
    else
        echo "stock module applies after: modprobe -r snd_usb_audio && modprobe snd_usb_audio"
    fi
    exit 0
fi

case $mode in
    running) kernels=$(uname -r) ;;
    single)  kernels=$target_kernel ;;
    auto)    kernels=$(detect_kernels) ;;
esac

[ -n "$kernels" ] || { echo "no kernels with headers found under /usr/lib/modules/*/build" >&2; exit 1; }
for k in $kernels; do
    [ -e "/usr/lib/modules/$k/build/Makefile" ] || {
        echo "kernel headers missing for $k (/usr/lib/modules/$k/build/Makefile)" >&2
        exit 1
    }
done

echo "detected kernel(s): $(printf '%s ' $kernels)"

dkms status -m "$NAME" -v "$VER" 2>/dev/null | grep -q . && dkms remove -m "$NAME" -v "$VER" --all || true
rm -rf "$SRC"; mkdir -p "$SRC"
for f in dkms.conf install.sh Makefile.oot 0002-ur22c.patch \
         0003-ur22c-format.patch manifest.sha256; do
    [ -f "$HERE/$f" ] || { echo "missing $f" >&2; exit 1; }
    cp "$HERE/$f" "$SRC/"
done
chmod +x "$SRC/install.sh"

dkms add -m "$NAME" -v "$VER"

running_updated=0
cur_kver=$(uname -r)
for k in $kernels; do
    echo "=== $k ==="
    dkms build   -m "$NAME" -v "$VER" -k "$k"
    dkms install -m "$NAME" -v "$VER" -k "$k" --force
    [ "$k" = "$cur_kver" ] && running_updated=1
done

prune_cache

echo
echo "installed. active snd-usb-audio module(s):"
for k in $kernels; do
    printf '  %s: %s\n' "$k" "$(modinfo -n -k "$k" snd-usb-audio 2>/dev/null || echo unavailable)"
done

if [ "$running_updated" -eq 1 ] && [ "$reload" -eq 1 ]; then
    echo
    reload_audio
fi

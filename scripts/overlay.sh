#!/bin/bash
# Shared by local builds and GitHub Actions.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PROJ="$(cd "$HERE/.." && pwd)"
WRT="${WRT:-$PROJ/build/wrt}"
OVERLAY="$PROJ/overlay"
fail() { echo "ERROR: $*" >&2; exit 1; }
[ -d "$OVERLAY" ] || fail "Missing overlay: $OVERLAY"

case "${1:-}" in
    apply)
        DEST="$WRT/target/linux/rtl9617c/base-files"
        [ -d "$WRT/package/base-files" ] || fail "Not an OpenWrt tree: $WRT"
        while IFS= read -r -d '' src; do
            rel="${src#"$OVERLAY/"}"
            mkdir -p "$DEST/$(dirname "$rel")"
            cp -a "$src" "$DEST/$rel"
            case "$rel" in usr/libexec/*.sh) chmod 755 "$DEST/$rel" ;; esac
            cmp -s "$src" "$DEST/$rel" || fail "Copy mismatch: $rel"
            echo "overlay: $rel -> $DEST/$rel"
        done < <(find "$OVERLAY" -type f -print0)
        ;;
    verify)
        # Read the rootfs embedded in the actual H10 sysupgrade FIT, rather
        # than guessing the CPU-specific build_dir or checking a package tree.
        shopt -s nullglob
        images=("$WRT"/bin/targets/rtl9617c/generic/*youhua_pt1570_h10_cu_2p5g*sysupgrade.itb)
        [ "${#images[@]}" -eq 1 ] || fail "Expected one H10 sysupgrade.itb, found ${#images[@]}"
        DUMPIMAGE="$WRT/staging_dir/host/bin/dumpimage"
        UNSQUASHFS="$WRT/staging_dir/host/bin/unsquashfs4"
        if [ ! -x "$DUMPIMAGE" ]; then
            # OpenWrt builds dumpimage under build_dir/target-*/u-boot-*/tools,
            # not build_dir/host/u-boot*/tools, and does not stage it into
            # staging_dir/host/bin. Search both locations and PATH.
            tools=(
                "$WRT"/build_dir/target-*/u-boot*/tools/dumpimage
                "$WRT"/build_dir/host/u-boot*/tools/dumpimage
            )
            DUMPIMAGE="${tools[0]:-}"
        fi
        [ -x "$DUMPIMAGE" ] || DUMPIMAGE="$(command -v dumpimage || true)"
        [ -x "$UNSQUASHFS" ] || UNSQUASHFS="$(command -v unsquashfs4 || command -v unsquashfs || true)"
        [ -n "$DUMPIMAGE" ] || fail "Need dumpimage (checked staging_dir/host/bin, build_dir/*/u-boot*/tools, PATH)"
        [ -n "$UNSQUASHFS" ] || fail "Need unsquashfs (install squashfs-tools)"
        TMP="$(mktemp -d)"
        trap 'rm -rf "$TMP"' EXIT
        "$DUMPIMAGE" -l "${images[0]}" > "$TMP/fit.txt"
        cat "$TMP/fit.txt"
        # The H10 FIT currently uses image 2 for rootfs; locate by node name
        # so a future change in image ordering does not break verification.
        INDEX="$(awk '/^[[:space:]]*Image [0-9]+ \(rootfs-1\)/ { print $2 }' "$TMP/fit.txt")"
        [ -n "$INDEX" ] || fail "FIT has no rootfs-1 image"
        "$DUMPIMAGE" -T flat_dt -p "$INDEX" -o "$TMP/root.squashfs" "${images[0]}"
        # Extract only the files under verification. A full extraction tries
        # to mknod /dev/console and fails for ordinary build users and CI.
        extract=(usr/bin/adb)
        while IFS= read -r -d '' src; do
            extract+=("${src#"$OVERLAY/"}")
        done < <(find "$OVERLAY" -type f -print0)
        "$UNSQUASHFS" -no-progress -d "$TMP/root" "$TMP/root.squashfs" "${extract[@]}"
        while IFS= read -r -d '' src; do
            rel="${src#"$OVERLAY/"}"
            cmp -s "$src" "$TMP/root/$rel" || fail "Missing or changed in firmware: $rel"
            echo "OK firmware: /$rel"
        done < <(find "$OVERLAY" -type f -print0)
        for rel in usr/libexec/honk-install.sh usr/libexec/usb-adb-helper.sh usr/bin/adb; do
            [ -x "$TMP/root/$rel" ] || fail "Missing executable in firmware: /$rel"
            echo "OK executable: /$rel"
        done
        ;;
    *) fail "Usage: bash scripts/overlay.sh apply|verify" ;;
esac

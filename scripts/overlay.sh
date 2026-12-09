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
        # ── 挑 host 架构的工具 ─────────────────────────────────────────────
        #
        # ★ CI run #8 的真实坑（退出码 126）★
        #   build_dir/target-*/u-boot-v2026.10/tools/dumpimage 是用交叉编译器
        #   编给目标板 (aarch64) 的，在 x86_64 runner 上执行会报：
        #     "cannot execute binary file: Exec format error"
        #   它存在、也有 +x，但根本跑不起来。所以绝不能在
        #   build_dir/target-* 里找可执行工具。
        #
        #   优先级：PATH（workflow 装了 u-boot-tools，x86_64 原生） →
        #           staging_dir/host/bin → build_dir/host/u-boot*/tools
        #           后两个同样是 host 产物，可以放心执行。
        DUMPIMAGE="$(command -v dumpimage || true)"
        if [ -z "$DUMPIMAGE" ]; then
            for candidate in "$WRT"/staging_dir/host/bin/dumpimage \
                             "$WRT"/build_dir/host/u-boot*/tools/dumpimage; do
                [ -x "$candidate" ] && { DUMPIMAGE="$candidate"; break; }
            done
        fi
        # unsquashfs4 是 OpenWrt 自己编的 host 工具，最懂它生成的 xz squashfs
        UNSQUASHFS="$WRT/staging_dir/host/bin/unsquashfs4"
        [ -x "$UNSQUASHFS" ] \
            || UNSQUASHFS="$(command -v unsquashfs4 || command -v unsquashfs || true)"
        [ -n "$DUMPIMAGE" ] \
            || fail "Need dumpimage: install u-boot-tools (checked PATH, staging_dir/host/bin, build_dir/host/u-boot*/tools)"
        [ -n "$UNSQUASHFS" ] \
            || fail "Need unsquashfs: install squashfs-tools"
        # 再确认一次"真能跑起来"，防止又挑到交叉编译的二进制
        "$DUMPIMAGE" -V >/dev/null 2>&1 \
            || fail "dumpimage is not runnable: $DUMPIMAGE (wrong architecture?)"
        echo "tools: dumpimage=$DUMPIMAGE"
        echo "tools: unsquashfs=$UNSQUASHFS"
        TMP="$(mktemp -d)"
        trap 'rm -rf "$TMP"' EXIT
        "$DUMPIMAGE" -l "${images[0]}" > "$TMP/fit.txt" \
            || fail "dumpimage -l failed on ${images[0]}"
        cat "$TMP/fit.txt"
        # The H10 FIT currently uses image 2 for rootfs; locate by node name
        # so a future change in image ordering does not break verification.
        INDEX="$(awk '/^[[:space:]]*Image [0-9]+ \(rootfs-1\)/ { print $2 }' "$TMP/fit.txt")"
        [ -n "$INDEX" ] || fail "FIT has no rootfs-1 image"
        "$DUMPIMAGE" -T flat_dt -p "$INDEX" -o "$TMP/root.squashfs" "${images[0]}" \
            || fail "dumpimage failed to extract rootfs-1 (index $INDEX)"
        # Extract only the files under verification. A full extraction tries
        # to mknod /dev/console and fails for ordinary build users and CI.
        extract=(usr/bin/adb)
        while IFS= read -r -d '' src; do
            extract+=("${src#"$OVERLAY/"}")
        done < <(find "$OVERLAY" -type f -print0)
        "$UNSQUASHFS" -no-progress -d "$TMP/root" "$TMP/root.squashfs" "${extract[@]}" \
            || fail "unsquashfs failed to extract overlay files"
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

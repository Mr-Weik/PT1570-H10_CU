#!/bin/bash
# =============================================================================
# prepare_feeds.sh —— 在 ./scripts/feeds update 之前把 feeds 准备好
#
# 做法
# ----
# 1. 先解析出 feed 分支（或指定 commit）当前指向的 sha
# 2. 生成 feeds.conf，把 rtl9617c 那一行从 ";main" 换成 "^<sha>"
#    —— feeds 官方支持的锁法：给了 sha，feeds 就**不会**再更新这个 feed
# 3. 清掉 submodule 里的脏改动（我们的补丁改的就是 submodule 里的文件）
# 4. 把 feed 本体 + submodule 一起钉到那个 sha
#
# ★ 为什么"跟随"也要锁一次 ★
#
#   一次构建要好几个小时。如果构建中途 feed 的 submodule 指针变了
#   （上游推了新 commit），编出来的固件就是"半个新、半个旧"的混合体 ——
#   这种固件出问题时没法复现，也没法排查。
#
#   所以：**每次构建开始时解析一次，之后整个构建过程都锁死在那个点上**。
#   下一次构建重新解析，自然就拿到上游最新的了。
#
#   这和旧仓库的"永久锁定"区别就在这里：
#     旧仓库：configs/upstream-baseline.lock 里写死一个 sha，永远不变
#     本仓库：每次构建现算一个 sha，只在**这一次构建内**有效
#
# 用法
# ----
#   WRT=/path/to/wrt FEED_REF=main FEED_REPO=<url> bash scripts/prepare_feeds.sh
#
#   FEED_REF 为空或 "main"/"master" -> 解析该分支的最新 commit
#   FEED_REF 是 40 位 sha            -> 直接用那个 sha
#
# 环境变量
# --------
#   WRT       源码树目录（默认 <项目>/build/wrt）
#   FEED_REF  feed 的 ref（分支名或 sha）
#   FEED_REPO feed 仓库 URL
# =============================================================================
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PROJ="$(cd "$HERE/.." && pwd)"

WRT="${WRT:-$PROJ/build/wrt}"
FEED_REF="${FEED_REF:-main}"
FEED_REPO="${FEED_REPO:-https://github.com/crysister/rtl9617c-packages.git}"

[ -d "$WRT" ] || { echo "ERROR: 找不到源码树 $WRT" >&2; exit 1; }
cd "$WRT"

FEED_NAME="rtl9617c"
FEED_DIR="$WRT/feeds/$FEED_NAME"

PY="$(command -v python3 || command -v python)"
[ -n "$PY" ] || { echo "ERROR: 找不到 python3 / python" >&2; exit 1; }

# =============================================================================
# 1. 解析出 feed 当前指向的 sha
# =============================================================================
#
# FEED_REF 可能是：
#   * "main" / "master" —— 分支名，要解析成当前 sha
#   * 40 位 sha          —— 直接用
#   * tag                —— 当作 sha 用（git 能理解）
#
# 解析用 ls-remote（不需要本地有仓库），最省事也最准 ——
# 不会受本地 fetch 状态的影响。
PIN_SHA="$FEED_REF"
if ! printf '%s' "$FEED_REF" | grep -qE '^[0-9a-f]{40}$'; then
    echo "  解析 $FEED_REPO $FEED_REF 的当前 commit"
    RESOLVED="$(git ls-remote "$FEED_REPO" "refs/heads/$FEED_REF" 2>/dev/null | head -1 | cut -f1)"
    if [ -z "$RESOLVED" ]; then
        # 也可能是 tag
        RESOLVED="$(git ls-remote "$FEED_REPO" "refs/tags/$FEED_REF" 2>/dev/null | head -1 | cut -f1)"
    fi
    if [ -z "$RESOLVED" ]; then
        echo "ERROR: 解析 $FEED_REPO $FEED_REF 失败 —— 分支不存在？" >&2
        exit 1
    fi
    PIN_SHA="$RESOLVED"
fi
echo "  feed 锁定到: $PIN_SHA"

# =============================================================================
# 2. 生成 feeds.conf —— 把 rtl9617c 那一行钉到 PIN_SHA
# =============================================================================
#
# feeds.conf 在 .gitignore 里，每次构建都是生成的。
#
# feeds 脚本认识 "^sha" 这个语法 —— 见它的 update_feed_via()：
#
#     my ($base_commit, $commit) = split(/\^/, $src, 2);
#     ...
#     } elsif ($m->{'init_commit'} and $commit) {
#         # in case git hash has been provided don't update the feed
#
# 也就是说：给了 sha，feeds 就**不会更新**这个 feed —— 这正是"锁线"
# 想要的效果，而且是 feeds 官方支持的机制，不需要我们自己 hack。
if [ -f "$WRT/feeds.conf" ]; then
    SRC_CONF="$WRT/feeds.conf"
    echo "  feeds.conf 已存在，基于它修改"
elif [ -f "$WRT/feeds.conf.default" ]; then
    SRC_CONF="$WRT/feeds.conf.default"
    echo "  feeds.conf 不存在，基于 feeds.conf.default 生成"
else
    echo "ERROR: 找不到 feeds.conf / feeds.conf.default" >&2
    exit 1
fi

"$PY" - "$SRC_CONF" "$WRT/feeds.conf" "$FEED_NAME" "$PIN_SHA" <<'PYEOF' || exit 1
import pathlib
import re
import sys

src_path, dst_path, feed_name, pin = sys.argv[1:5]

# scripts/feeds 里 parse_file() 用的正则
PARSE = re.compile(
    r"^src-([\w\-]+)((?:\s+--\w+(?:=\S+)?)*)\s+(\w+)(?:\s+(\S.*))?$")

lines = pathlib.Path(src_path).read_text(encoding="utf-8").split("\n")
out = []
hit = False

for line in lines:
    m = PARSE.match(line)
    if m and m.group(3) == feed_name:
        raw = (m.group(4) or "").strip()
        # 锁定模式：只留仓库 URL，后缀换成 "^<sha>"
        url = raw.split(";")[0].split("^")[0].strip()
        if not url:
            raise SystemExit("feeds.conf 里 %s 这一行没有 URL" % feed_name)
        out.append("src-%s %s %s^%s" % (m.group(1), m.group(3), url, pin))
        hit = True
    else:
        out.append(line)

if not hit:
    raise SystemExit("feeds.conf 里没有 %s 这一行 —— 无法锁定" % feed_name)

pathlib.Path(dst_path).write_text("\n".join(out), encoding="utf-8")

print("  feeds.conf 里 %s 那行现在是：" % feed_name)
for line in out:
    m = PARSE.match(line)
    if m and m.group(3) == feed_name:
        print("    " + line)
PYEOF

# =============================================================================
# 3. 清掉 submodule 里的脏改动
# =============================================================================
#
# 我们的补丁会直接改 submodule 里的文件。不清掉的话，feeds update
# 在挪动 submodule 指针时会被 git 拒绝：
#
#     error: Your local changes to the following files would be
#     overwritten by checkout:
#             src/pon-backend.c
#             src/pon-oam.c
#     fatal: Unable to checkout '...' in submodule path 'rtl9617c-pon-control'
#
# 补丁会在后面重新打，所以这里清掉是安全的。
if [ -d "$FEED_DIR/.git" ]; then
    echo "  清理 submodule 的本地改动"
    git -C "$FEED_DIR" submodule foreach --recursive \
        'git reset --hard >/dev/null 2>&1; git clean -fd >/dev/null 2>&1' \
        >/dev/null 2>&1 || true
fi

# =============================================================================
# 4. 把 feed 本体 + submodule 钉到 PIN_SHA
# =============================================================================
#
# 注意：光改 feeds.conf 是不够的 —— feeds 脚本在"feed 目录已存在 +
# 给了 sha"时会跳过更新，但它的 post_update 仍然会跑
# "git submodule update --init --recursive"，照样可能撞上脏文件。
#
# 所以这里显式地 checkout + submodule update，把整个 feed 树拉回
# 锁定的状态，然后 feeds update 的 post_update 就成了 no-op。
if [ -d "$FEED_DIR/.git" ]; then
    echo "  feed 本体 -> $PIN_SHA"
    if ! git -C "$FEED_DIR" fetch --depth 1 origin "$PIN_SHA" 2>/dev/null; then
        git -C "$FEED_DIR" fetch origin || {
            echo "ERROR: fetch feed 失败" >&2; exit 1; }
    fi
    git -C "$FEED_DIR" reset --hard "$PIN_SHA" || {
        echo "ERROR: feed reset 到 $PIN_SHA 失败" >&2; exit 1; }
    echo "  submodule -> 锁定 commit 带的指针"
    git -C "$FEED_DIR" submodule update --init --recursive || {
        echo "ERROR: submodule update 失败" >&2; exit 1; }
fi

# =============================================================================
# 5. 自检
# =============================================================================
if [ -d "$FEED_DIR/.git" ]; then
    GOT="$(git -C "$FEED_DIR" rev-parse HEAD 2>/dev/null || echo unknown)"
    if [ "$GOT" != "$PIN_SHA" ]; then
        echo "ERROR: feed commit 不对：期望 $PIN_SHA，实际 $GOT" >&2
        exit 1
    fi
    echo "  OK feed 本体 = $GOT"

    # submodule 也必须指到锁定 commit 上带的那些指针。
    #
    # git submodule status 的输出格式：
    #
    #     <前缀><sha> <路径> (<描述>)
    #
    # 前缀的含义（注意：前缀是**行首那个字符**，不是第一个字段 ——
    # 因为前缀是空格时，awk 的 $1 就是 sha 了）：
    #
    #     ' '  = 与父仓库记录的指针一致
    #     '+'  = 已 checkout 的 commit 与记录的不一致   ← 要抓的就是这种
    #     '-'  = 还没初始化
    #
    # 用 awk 的 substr($0,1,1) 取前缀。
    git -C "$FEED_DIR" submodule status --recursive > "$WRT/.substat.tmp" 2>/dev/null
    BAD="$(awk 'substr($0,1,1) != " " {
                printf "  %s (%s -> %s)\n", $2, substr($0,1,1), substr($2,1,7)
             }' "$WRT/.substat.tmp")"
    rm -f "$WRT/.substat.tmp"
    if [ -n "$BAD" ]; then
        echo "ERROR: submodule 指针不对：" >&2
        echo "$BAD" >&2
        exit 1
    fi
    echo "  OK 所有 submodule 指针都匹配锁定值"
fi

echo "  feeds 准备完毕（本次构建锁定在 $PIN_SHA）"

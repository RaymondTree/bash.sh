#!/usr/bin/env bash
# =============================================================================
#  bash.sh —— 模拟终端  v2.1
#
#  提示符：用户名@主机名(绿) :(白) 路径(蓝) $(白)   例：example@Ubuntu:~/Desktop$
#
#  标签页（默认开启，最多 9 个）：
#      tabs-config     打开标签页页面（列出数量、各标签页标题、是否在跑程序）
#      tabs-1 … tabs-9 切换到第 N 个标签页；不存在则新建
#      打完即跳，不用回车；跳转后原来那行 tabs-* 会被擦掉。
#
#  v2.0 起每个标签页是一个常驻 bash，跑在自己的 pty 上：
#      · 每个标签页有自己的画面，切回来时原样重放（之前的输出不会丢）
#      · 后台标签页继续运行（切走时 ping 照样在 ping）
#      · 前台程序运行时也能切标签（控制器统一收发键盘并嗅探 tabs-*，
#        识别不依赖打字速度：快打走攒键，慢打走"最近输入"后缀匹配；
#        另外直接读子进程 tty 的 icanon 判断"是否真有程序在前台"）
#
#  用法：
#      ./bash.sh                进入
#      ./bash.sh --single       不要标签页（单会话）
#      ./bash.sh --no-sniff     不在前台程序运行期间嗅探 tabs-*（省掉 300ms 攒键）
#      ./bash.sh --hold-ms 150  嗅探攒键时长（默认 300，越小越跟手但越难命中）
#      ./bash.sh --no-instant   标签页命令要按回车才生效
#      ./bash.sh --doctor       自检
#      ./bash.sh --plain / --no-title / --flush / --raw-term
# =============================================================================

set -o pipefail

VERSION="2.1"
QUIET=0
DOCTOR=0
BASHSH_PLAIN=0
BASHSH_TITLE=1
BASHSH_FLUSH=0
RAW_TERM=0
TABS_ENABLED=1
BASHSH_INSTANT=1
BASHSH_SNIFF=1
BASHSH_HOLD="0.30"
MAX_TABS=9

usage() {
    cat <<'EOF'
bash.sh —— 模拟终端启动器 v2.1

用法: ./bash.sh [选项]

  -q, --quiet      不打印欢迎语，直接给出提示符
      --single     不启用标签页（单会话）
      --no-sniff   有程序在前台跑时，不嗅探 tabs-*（切标签只能先回到提示符）
      --debug      把复用器的关键事件写到 /tmp/bash.sh.debug.log（排查用）
      --hold-ms N  攒键时长（毫秒，默认 300；只是"尽量不把 tabs-* 送给前台程序"的优化，
                   识别本身不依赖它，打字再慢也能切）
      --no-instant 标签页命令要按回车才生效（默认打完即跳）
      --doctor     自检模式：打印终端环境信息 + 刷屏测试，不进入终端
      --plain      关闭所有颜色
      --no-title   不发送窗口标题(OSC)序列
      --flush      攒行链路兼容模式（串口 / 网页控制台 / IPMI SOL）
      --raw-term   不自动修正空或 dumb 的 TERM
  -h, --help       显示本帮助
  -v, --version    显示版本

标签页（默认启用，最多 9 个）:
  tabs-config      打开标签页页面：数量 / 各标签页标题 / 是否在跑程序
  tabs-1 … tabs-9  切换到第 N 个标签页；不存在则新建
  q                在页面里返回当前标签页（打完即返回）
  关掉标签页：在该标签页里 exit 或 Ctrl+D（关掉最后一个才退出整个终端）

每个标签页是独立常驻的 shell：各自的目录/变量/历史，各自一块画面，
后台标签页里的程序会继续运行。
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        -q|--quiet)     QUIET=1 ;;
        --single)       TABS_ENABLED=0 ;;
        --doctor)       DOCTOR=1 ;;
        --plain)        BASHSH_PLAIN=1 ;;
        --no-title)     BASHSH_TITLE=0 ;;
        --flush)        BASHSH_FLUSH=1 ;;
        --raw-term)     RAW_TERM=1 ;;
        --no-instant)   BASHSH_INSTANT=0 ;;
        --no-sniff)     BASHSH_SNIFF=0 ;;
        --debug)        BASHSH_DEBUG="/tmp/bash.sh.debug.log" ;;
        --hold-ms)      shift; BASHSH_HOLD="$(awk -v m="${1:-300}" 'BEGIN{printf "%.3f", m/1000}')" ;;
        --hold-ms=*)    BASHSH_HOLD="$(awk -v m="${1#*=}" 'BEGIN{printf "%.3f", m/1000}')" ;;
        -h|--help)      usage; exit 0 ;;
        -v|--version)   echo "bash.sh $VERSION"; exit 0 ;;
        *) echo "bash.sh: 未知参数: $1（试试 ./bash.sh -h）" >&2; exit 2 ;;
    esac
    shift
done

BASH_BIN="$(command -v bash 2>/dev/null)"
[ -z "$BASH_BIN" ] && { echo "bash.sh: 找不到 bash，无法启动" >&2; exit 1; }

PYTHON_BIN="$(command -v python3 2>/dev/null)"

if [ ! -t 0 ] || [ ! -t 1 ]; then
    if [ "$DOCTOR" -eq 0 ]; then
        echo "bash.sh: 提示 —— 标准输入/输出不是终端，交互式 shell 收不到键盘输入（会立即退出）。" >&2
        echo "bash.sh:        若是从 start.py 里调用，请改用:  python3 start.py --stdin" >&2
    fi
fi

normalize_term() {
    [ "$RAW_TERM" -eq 1 ] && return 0
    if [ -z "${TERM:-}" ] || [ "$TERM" = "dumb" ]; then
        export TERM=xterm-256color
        echo "bash.sh: 提示 —— TERM 为空或为 dumb，已临时改用 xterm-256color。" >&2
        echo "bash.sh:        不想自动改就加 --raw-term。" >&2
    elif command -v infocmp >/dev/null 2>&1 && ! infocmp "$TERM" >/dev/null 2>&1; then
        echo "bash.sh: 提示 —— 本机缺少 TERM=$TERM 的 terminfo，readline 可能退化。" >&2
        echo "bash.sh:        可以试:  TERM=xterm-256color ./bash.sh" >&2
    fi
}

normalize_tty() {
    [ -t 0 ] || return 0
    stty sane 2>/dev/null || true
    stty icrnl opost onlcr icanon echo isig 2>/dev/null || true
    local size rows cols
    size=$(stty size 2>/dev/null)
    rows=${size% *}; cols=${size#* }
    if [ -z "$size" ] || [ -z "$rows" ] || [ "$rows" -le 0 ] 2>/dev/null \
       || [ -z "$cols" ] || [ "$cols" -le 0 ] 2>/dev/null; then
        stty rows 24 columns 80 2>/dev/null || true
        export LINES=24 COLUMNS=80
        echo "bash.sh: 提示 —— 终端没有报告窗口大小，已兜底为 80x24。" >&2
    fi
}

# =============================================================================
#  被拉起的交互式 bash 的启动脚本
# =============================================================================
RC_FILE="$(mktemp "${TMPDIR:-/tmp}/bash.sh.rc.XXXXXX")" || {
    echo "bash.sh: 无法创建临时文件" >&2; exit 1; }
MUX_PY=""
TABS_DIR=""
cleanup() {
    [ -n "$TABS_DIR" ] && rm -rf "$TABS_DIR"
    [ -n "$MUX_PY" ] && rm -f "$MUX_PY"
    rm -f "$RC_FILE"
}
trap cleanup EXIT HUP TERM

cat >"$RC_FILE" <<'RC_EOF'
# ---------- 基本行为 ----------
shopt -s checkwinsize 2>/dev/null
shopt -s histappend   2>/dev/null
shopt -s cdspell      2>/dev/null
shopt -s dirspell     2>/dev/null

HISTSIZE=10000
HISTFILESIZE=20000
HISTCONTROL=ignoreboth:erasedups
HISTTIMEFORMAT=''

# ---------- 配色 ----------
if [ "${BASHSH_PLAIN:-0}" = "1" ]; then
    __c_green=''; __c_white=''; __c_white_nb=''; __c_blue=''; __c_reset=''
else
    __c_reset='\[\e[0m\]'
    __c_green='\[\e[1;32m\]'
    __c_white='\[\e[1;37m\]'
    __c_white_nb='\[\e[0;37m\]'
    __c_blue='\[\e[1;34m\]'
fi

__tabs_dir="${BASHSH_TABS_DIR:-}"
__tabs_id="${BASHSH_TAB_ID:-1}"
__tabs_ctl="${BASHSH_CTL:-}"

# ---------- 提示符 ----------
if [ "${BASHSH_TITLE:-1}" = "1" ] && [ -n "${TERM:-}" ] && [ "$TERM" != "dumb" ] \
   && [ "$TERM" != "linux" ]; then
    if [ -n "$__tabs_ctl" ]; then
        __title='\[\e]0;['"$__tabs_id"'] \u@\h: \w\a\]'
    else
        __title='\[\e]0;\u@\h: \w\a\]'
    fi
else
    __title=''
fi

# 攒行链路：有复用器时由它在输出侧补一次"保存光标/换行/恢复"来强刷，
# 只有单会话模式才需要把这个技巧塞进 PS1（塞进 PS1 会干扰 readline 重绘）。
if [ "${BASHSH_FLUSH:-0}" = "1" ] && [ "${BASHSH_MUX:-0}" != "1" ]; then
    __flush='\[\e7\]\n\[\e8\]'
else
    __flush=''
fi

PS1="${__title}${__c_green}\u@\h${__c_white}:${__c_blue}\w${__c_white_nb}\$${__c_reset}${__flush} "
PS2="${__c_blue}>${__c_reset} "
PS4='+ '

# ---------- 彩色 ls / grep ----------
if [ "${BASHSH_PLAIN:-0}" != "1" ]; then
    command -v dircolors >/dev/null 2>&1 && eval "$(dircolors -b)"
    if ls --color=auto -d / >/dev/null 2>&1; then
        alias ls='ls --color=auto'
        alias ll='ls -AlhF --color=auto'
        alias la='ls -Ah --color=auto'
        alias l='ls -CFh --color=auto'
        if grep --color=auto -q '' /dev/null 2>/dev/null; then
            alias grep='grep --color=auto'
            alias egrep='grep -E --color=auto'
            alias fgrep='grep -F --color=auto'
        fi
        diff --color=auto -u /dev/null /dev/null >/dev/null 2>&1 && alias diff='diff --color=auto'
        command -v ip >/dev/null 2>&1 && alias ip='ip -color=auto'
    elif [ "$(uname -s)" = "Darwin" ]; then
        export CLICOLOR=1
        export LSCOLORS=ExGxFxdxCxDxDxhbadExEx
        alias ls='ls -G'; alias ll='ls -lAhG'; alias la='ls -AhG'; alias l='ls -CFG'
        alias grep='grep --color=auto'
    fi
fi

# ---------- Tab 补全 ----------
if [ -z "${BASH_COMPLETION_VERSINFO:-}" ]; then
    for __f in \
        /usr/share/bash-completion/bash_completion \
        /etc/bash_completion \
        /usr/local/etc/bash_completion \
        /opt/homebrew/etc/profile.d/bash_completion.sh \
        /usr/local/etc/profile.d/bash_completion.sh \
        /etc/profile.d/bash_completion.sh
    do
        if [ -r "$__f" ]; then . "$__f"; break; fi
    done
    unset __f
fi

# ---------- readline 手感 ----------
bind 'set completion-ignore-case on'     2>/dev/null
bind 'set show-all-if-ambiguous on'      2>/dev/null
bind 'set colored-stats on'              2>/dev/null
bind 'set colored-completion-prefix on'  2>/dev/null
bind 'set mark-directories on'           2>/dev/null
bind 'set mark-symlinked-directories on' 2>/dev/null
bind 'set bell-style none'               2>/dev/null
bind 'set page-completions on'           2>/dev/null

# ---------- 别名 ----------
alias ..='cd ..'
alias ...='cd ../..'
alias ....='cd ../../..'
alias c='clear'
alias h='history'
alias j='jobs -l'
alias df='df -h'
command -v free >/dev/null 2>&1 && alias free='free -h'
alias path='echo -e "${PATH//:/\\n}"'
alias now='date "+%Y-%m-%d %H:%M:%S"'

export EDITOR="${EDITOR:-vim}"
export PAGER="${PAGER:-less}"
export LESS="-R -F -X"

# ===========================================================================
#  标签页：本 shell 常驻不动，切换由外面的复用器负责
#    · PROMPT_COMMAND 把当前目录和"已回到提示符"告诉复用器
#    · tabs-* 只向复用器发一个请求，自己不退出，状态也就不丢
# ===========================================================================
if [ -n "$__tabs_ctl" ]; then
    __tabs_cwdfile="$__tabs_dir/tab$__tabs_id.cwd"
    __tabs_instant=0

    __tabs_update() {
        printf '%s' "$PWD" > "$__tabs_cwdfile" 2>/dev/null
        printf 'prompt:%s\n' "$__tabs_id" > "$__tabs_ctl" 2>/dev/null
    }
    PROMPT_COMMAND='__tabs_update'

    __tabs_redraw() {                    # 用展开后的 PS1 把当前行重画一遍
        if (( ${BASH_VERSINFO[0]:-0} > 4 || (${BASH_VERSINFO[0]:-0} == 4 && ${BASH_VERSINFO[1]:-0} >= 4) )); then
            printf '%s' "${PS1@P}" 2>/dev/null
        else
            printf '%s@%s:%s$ ' "${USER:-user}" "$(hostname 2>/dev/null)" "$PWD"
        fi
    }

    __tabs_request() {                   # $1 = config 或 目标编号
        printf '%s\n' "$1" > "$__tabs_ctl" 2>/dev/null
        if [ "${__tabs_instant:-0}" = "1" ]; then
            READLINE_LINE=""; READLINE_POINT=0   # 让 readline 把这一行重画成空
        else
            printf '\r\033[K'                    # 回车/粘贴触发：擦掉本行再重画提示符
            __tabs_redraw
        fi
        __tabs_instant=0
    }

    __tabs_key() {                       # 免回车：每敲一个字符就检查
        local __c="$1"
        READLINE_LINE="${READLINE_LINE:0:READLINE_POINT}${__c}${READLINE_LINE:READLINE_POINT}"
        READLINE_POINT=$((READLINE_POINT + 1))
        case "$READLINE_LINE" in
            tabs-config) __tabs_instant=1; __tabs_request tabs-config ;;
            tabs-[1-9])  __tabs_instant=1; __tabs_request "${READLINE_LINE#tabs-}" ;;
        esac
    }

    tabs-config() { __tabs_request tabs-config; }
    tabs-1() { __tabs_request 1; }
    tabs-2() { __tabs_request 2; }
    tabs-3() { __tabs_request 3; }
    tabs-4() { __tabs_request 4; }
    tabs-5() { __tabs_request 5; }
    tabs-6() { __tabs_request 6; }
    tabs-7() { __tabs_request 7; }
    tabs-8() { __tabs_request 8; }
    tabs-9() { __tabs_request 9; }

    command_not_found_handle() {
        case "$1" in
            tabs-*)
                printf 'bash.sh: 标签页编号只有 tabs-1 … tabs-%s（最多 %s 个）\n' \
                    "${BASHSH_MAX_TABS:-9}" "${BASHSH_MAX_TABS:-9}" >&2
                return 127 ;;
            *)
                printf 'bash: %s: command not found\n' "$1" >&2
                return 127 ;;
        esac
    }

    if [ "${BASHSH_INSTANT:-1}" = "1" ]; then
        for __ch in t a b s - c o n f i g 1 2 3 4 5 6 7 8 9; do
            bind -x "\"${__ch}\":__tabs_key '${__ch}'" 2>/dev/null
        done
        unset __ch
    fi
fi
RC_EOF

# =============================================================================
#  标签页运行时：多 pty 复用器
# =============================================================================
write_mux() {
    MUX_PY="$(mktemp "${TMPDIR:-/tmp}/bash.sh.mux.XXXXXX.py")" || return 1
    cat >"$MUX_PY" <<'MUX_EOF'
import fcntl, os, pty, select, signal, struct, sys, termios, time, tty

MAX_TABS = int(os.environ.get("BASHSH_MAX_TABS", "9"))
RC_FILE = os.environ["BASHSH_RC"]
TABS_DIR = os.environ["BASHSH_TABS_DIR"]
CTL_FIFO = os.path.join(TABS_DIR, "ctl")
BASH_BIN = os.environ.get("BASHSH_BASH", "/bin/bash")
HOLD = float(os.environ.get("BASHSH_HOLD", "0.30"))
SNIFF = os.environ.get("BASHSH_SNIFF", "1") == "1"
BUFCAP = 64 * 1024
FLUSH = os.environ.get("BASHSH_FLUSH", "0") == "1"
DEBUG_LOG = os.environ.get("BASHSH_DEBUG", "")


def dbg(msg):
    if not DEBUG_LOG:
        return
    try:
        with open(DEBUG_LOG, "a", encoding="utf-8") as f:
            f.write("%.3f %s\n" % (time.time(), msg))
    except OSError:
        pass
FLUSH_SEQ = b"\x1b7\r\n\x1b8"
CLEAR = b"\x1b[0m\x1b[2J\x1b[H"
PATTERNS = ["tabs-config"] + ["tabs-%d" % i for i in range(1, MAX_TABS + 1)]
PAT_SET = set(PATTERNS)
MAXPLEN = max(len(p) for p in PATTERNS)


def tty_size():
    try:
        r, c, _, _ = struct.unpack("HHHH", fcntl.ioctl(0, termios.TIOCGWINSZ, b"\0" * 8))
        return r or 24, c or 80
    except OSError:
        return 24, 80


class Tab:
    def __init__(self, idx, rows, cols):
        self.idx = idx
        self.mode = "prompt"
        self.buf = bytearray()
        self.recent_in = bytearray()     # 最近真正发给子进程的按键（慢速输入时靠它兜底）
        self.recent_out = bytearray()    # 最近输出（判断子进程有没有回显我们打的字）
        self.swallow = bytearray()       # 还没来得及回显的按键（到了直接吞掉，不上屏）
        self.alive = True
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            env = os.environ.copy()
            env["BASHSH_TAB_ID"] = str(idx)
            env["BASHSH_CTL"] = CTL_FIFO
            try:
                os.execve(BASH_BIN, [BASH_BIN, "--noprofile", "--rcfile", RC_FILE, "-i"], env)
            finally:
                os._exit(127)
        self.resize(rows, cols)

    def resize(self, rows, cols):
        try:
            fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
        except OSError:
            pass

    def foreground_busy(self):
        """子进程的 tty 是否处于规范模式：ping/sleep 这类程序跑着时 icanon 是开的，
        而 bash 的 readline 在提示符处会关掉它 —— 比"提示符通知"更可靠"""
        try:
            return bool(termios.tcgetattr(self.fd)[3] & termios.ICANON)
        except (OSError, termios.error):
            return False

    def write(self, data):
        if self.alive and data:
            try:
                os.write(self.fd, data)
            except OSError:
                pass

    def append(self, data):
        self.buf += data
        if len(self.buf) > BUFCAP:
            cut = len(self.buf) - BUFCAP
            nl = self.buf.find(b"\r\n", cut)
            cut = nl + 2 if nl != -1 else cut
            self.buf = bytearray(self.buf[cut:])

    def title(self):
        try:
            with open(os.path.join(TABS_DIR, "tab%d.cwd" % self.idx), "rb") as f:
                d = f.read().decode("utf-8", "replace")
        except OSError:
            d = ""
        home = os.environ.get("HOME") or ""
        if not d:
            d = home or "~"
        if home and d == home:
            return "~"
        if home and d.startswith(home + "/"):
            return "~" + d[len(home):]
        return d


class Mux:
    def __init__(self):
        self.rows, self.cols = tty_size()
        self.tabs = {}
        self.active = None
        self.page = False
        self.cand = b""
        self.hold_until = None
        self.page_line = ""
        self.page_msg = ""
        self.quit = False
        if not os.path.exists(CTL_FIFO):
            os.mkfifo(CTL_FIFO, 0o600)
        self.ctl = os.open(CTL_FIFO, os.O_RDWR | os.O_NONBLOCK)

    def ensure(self, idx):
        t = self.tabs.get(idx)
        if t is None or not t.alive:
            t = Tab(idx, self.rows, self.cols)
            self.tabs[idx] = t
        return t

    def live(self):
        return [t for t in self.tabs.values() if t.alive]

    def switch(self, idx, replay=True):
        self.cand = b""
        self.hold_until = None
        tab = self.ensure(idx)
        self.active = tab
        if replay:
            self.emit(CLEAR + bytes(tab.buf))

    def close(self, tab):
        tab.alive = False
        try:
            os.close(tab.fd)
        except OSError:
            pass
        self.tabs.pop(tab.idx, None)
        if self.active is tab:
            others = self.live()
            if not others:
                self.quit = True
                return
            self.switch(min(t.idx for t in others))

    def emit(self, data):
        """写屏幕；--flush 下若这一段不含换行，就补一次强刷让网页控制台立刻显示"""
        if not data:
            return
        try:
            os.write(1, data)
        except OSError:
            return
        if FLUSH and b"\n" not in data and 32 <= data[-1] <= 126:
            try:
                os.write(1, FLUSH_SEQ)
            except OSError:
                pass

    def on_output(self, tab):
        try:
            data = os.read(tab.fd, 65536)
        except OSError:
            data = b""
        if not data:
            self.close(tab)
            return
        if tab.swallow:
            i = 0
            while i < len(data) and tab.swallow and data[i] == tab.swallow[0]:
                tab.swallow = tab.swallow[1:]
                i += 1
            if i:
                data = data[i:]
                dbg("  swallowed %d byte(s)" % i)
            if not data:
                return
        tab.append(data)
        tab.recent_out = bytearray((bytes(tab.recent_out) + data)[-64:])
        if tab is self.active and not self.page:
            self.emit(data)

    # ---------- 页面 ----------
    def page_render(self):
        pad = " " * 12
        cur = "当前: #%d" % (self.active.idx if self.active else 0)
        out = ["══════════════════════════════════════════════════════════",
               "\x1b[1;37m  标签页 (tabs)\x1b[0m\x1b[2m%s%s\x1b[0m" % (pad, cur),
               "══════════════════════════════════════════════════════════",
               "   #   标题（该标签页的当前目录）"]
        for i in sorted(self.tabs):
            t = self.tabs[i]
            if not t.alive:
                continue
            mark = "*" if t is self.active else " "
            run = "   \x1b[2m[程序运行中]\x1b[0m" if t.mode == "running" else ""
            out.append("\x1b[1;32m %s %d\x1b[0m   %s%s" % (mark, i, t.title(), run))
        out.append("──────────────────────────────────────────────────────────")
        out.append("\x1b[2m  共 %d 个标签页（最多 %d 个）\x1b[0m" % (len(self.live()), MAX_TABS))
        out.append("  输入 \x1b[1;32mtabs-1\x1b[0m … \x1b[1;32mtabs-%d\x1b[0m 切换（打完即跳，不用回车）" % MAX_TABS)
        out.append("  \x1b[1;32mq\x1b[0m 返回当前标签页")
        if self.page_msg:
            out.append("")
            out.append("  \x1b[1;37m%s\x1b[0m" % self.page_msg)
        body = "\r\n".join(out) + "\r\n\r\n> " + self.page_line
        self.emit(CLEAR + body.encode("utf-8"))

    def page_open(self):
        self.page = True
        self.page_line = ""
        self.page_msg = ""
        self.page_render()

    def page_close(self):
        self.page = False
        self.page_msg = ""
        if self.active:
            self.switch(self.active.idx)

    def page_act(self, line):
        line = line.strip()
        if line in ("", "q", "Q"):
            self.page_close()
            return
        if line in PATTERNS[1:]:
            self.switch(int(line[5:]))
            self.page_close()
            return
        if len(line) == 1 and line.isdigit() and 1 <= int(line) <= MAX_TABS:
            self.switch(int(line))
            self.page_close()
            return
        self.page_msg = "输入无效：请输入 tabs-1 … tabs-%d，或 q 返回" % MAX_TABS
        self.page_line = ""
        self.page_render()

    def page_input(self, data):
        for b in data:
            if b == 3:
                self.page_close()
                return
            if b in (10, 13):
                line = self.page_line
                os.write(1, b"\r\n")
                self.page_line = ""
                self.page_act(line)
                return
            if b in (127, 8):
                if self.page_line:
                    self.page_line = self.page_line[:-1]
                    os.write(1, b"\b \b")
                continue
            if b < 32 or b == 27:
                continue
            ch = chr(b)
            self.page_line += ch
            os.write(1, ch.encode("utf-8"))
            if self.page_line in PATTERNS or self.page_line in ("q", "Q"):
                os.write(1, b"\r\x1b[K")
                self.page_act(self.page_line)
                return

    # ---------- 键盘 ----------
    def accept_pattern(self, s):
        if s == "tabs-config":
            self.page_open()
        else:
            self.switch(int(s[5:]))

    def send_bytes(self, tab, data):
        """真正把按键送给子进程，并记下"最近输入"用于慢速输入的兜底识别"""
        tab.write(data)
        tab.recent_in = bytearray((bytes(tab.recent_in) + data)[-32:])
        if DEBUG_LOG:
            dbg("  -> tab%d %r" % (tab.idx, bytes(data)))

    def ring_hit(self, tab):
        """看最近发出去的按键末尾是否正好凑成 tabs-*（不依赖打字速度）"""
        n = min(len(tab.recent_in), MAXPLEN)
        for L in range(1, n + 1):
            tail = bytes(tab.recent_in[-L:]).decode("latin-1")
            if tail in PAT_SET:
                tab.recent_in.clear()
                self.intercept(tab, tail, residue=True)
                return True
        return False

    def erase_echo(self, tab, pat):
        """擦掉子进程回显的 tabs-*；还没回显到的部分标记为 swallow，到了直接吞掉"""
        pb = pat.encode()
        shown = bytes(tab.recent_out)
        k = 0
        for i in range(len(pb), 0, -1):          # 已经回显了几位（最长后缀匹配）
            if shown.endswith(pb[:i]):
                k = i
                break
        if k == 0:
            return                                # 子进程没回显（比如 vim 这种 no-echo）
        seq = b"\b" * k + b" " * k + b"\b" * k
        if len(tab.buf) >= k and bytes(tab.buf).endswith(pb[:k]):
            del tab.buf[-k:]
        tab.recent_out = bytearray(shown[:-k])
        tab.buf += seq
        if tab is self.active and not self.page:
            self.emit(seq)
        if k < len(pb):
            tab.swallow = bytearray(pb[k:])       # 其余几位回显到达后吞掉
            dbg("  swallow %r" % bytes(tab.swallow))

    def intercept(self, tab, s, residue):
        dbg("intercept %r residue=%s mode=%s tab=%d" % (s, residue, tab.mode, tab.idx))
        if residue:
            self.erase_echo(tab, s)
        self.cand = b""
        self.hold_until = None
        self.accept_pattern(s)

    def on_input(self):
        try:
            data = os.read(0, 4096)
        except OSError:
            return
        if not data:
            self.quit = True
            return
        if self.page:
            self.page_input(data)
            return
        tab = self.active
        if tab is None:
            return
        busy = tab.mode == "running" or tab.foreground_busy()
        dbg("input %r mode=%s busy=%s" % (data, tab.mode, busy))
        for b in data:
            if SNIFF and busy:
                ch = chr(b)
                # 攒键：能继续构成 tabs-* 前缀就先不送给子进程（快打时最干净）
                if self.cand or any(p.startswith(ch) for p in PATTERNS):
                    self.cand += bytes([b])
                    s = self.cand.decode("latin-1")
                    if any(p.startswith(s) for p in PATTERNS):
                        if s in PAT_SET:
                            self.intercept(tab, s, residue=False)
                            return
                        self.hold_until = time.time() + HOLD
                        continue
                    self.send_bytes(tab, self.cand)      # 走不通了，整段送给子进程
                    self.cand = b""
                    self.hold_until = None
                    if self.ring_hit(tab):
                        return
                    continue
                self.send_bytes(tab, bytes([b]))
                if self.ring_hit(tab):
                    return
            else:
                self.send_bytes(tab, bytes([b]))
                if b in (10, 13):
                    tab.mode = "running"
                    dbg("  tab%d -> running" % tab.idx)

    def flush_cand(self):
        if self.cand and self.active is not None:
            self.send_bytes(self.active, self.cand)
            if self.ring_hit(self.active):
                return
        self.cand = b""
        self.hold_until = None

    def on_ctl(self):
        try:
            data = os.read(self.ctl, 8192)
        except OSError:
            return
        for line in data.decode("utf-8", "replace").splitlines():
            line = line.strip()
            if not line:
                continue
            if line.startswith("prompt:"):
                try:
                    idx = int(line.split(":", 1)[1])
                except ValueError:
                    continue
                t = self.tabs.get(idx)
                if t:
                    t.mode = "prompt"
                    dbg("  tab%d -> prompt" % idx)
            elif line in PATTERNS or line == "config":
                if line == "config":
                    line = "tabs-config"
                if self.page:
                    self.page_close()
                self.accept_pattern(line)
            elif line.isdigit():
                self.switch(int(line))

    # ---------- 主循环 ----------
    def run(self):
        self.switch(1, replay=False)
        while not self.quit:
            fds = [0, self.ctl] + [t.fd for t in self.live()]
            timeout = None
            if self.hold_until is not None:
                timeout = max(0.0, self.hold_until - time.time())
            try:
                r, _, _ = select.select(fds, [], [], timeout)
            except InterruptedError:
                r = []
            except OSError:
                r = []
            if self.hold_until is not None and time.time() >= self.hold_until:
                self.flush_cand()
            for fd in r:                       # ① 控制通道（提示符通知 / 切换请求）
                if fd == self.ctl:
                    self.on_ctl()
            for fd in r:                       # ② 子进程输出
                if fd not in (0, self.ctl):
                    for t in self.live():
                        if t.fd == fd:
                            self.on_output(t)
                            break
            for fd in r:                       # ③ 键盘最后处理，避免被旧通知覆盖状态
                if fd == 0:
                    self.on_input()
            if self.quit:
                break

    def resize_all(self):
        self.rows, self.cols = tty_size()
        for t in self.live():
            t.resize(self.rows, self.cols)
        if self.page:
            self.page_render()


def main():
    mux = Mux()
    orig = termios.tcgetattr(0)

    def on_winch(_s, _f):
        mux.resize_all()

    try:
        signal.signal(signal.SIGWINCH, on_winch)
    except (ValueError, OSError):
        pass
    for s in (signal.SIGTERM, signal.SIGHUP):
        try:
            signal.signal(s, lambda _s, _f: (_ for _ in ()).throw(SystemExit))
        except (ValueError, OSError):
            pass
    try:
        tty.setraw(0, termios.TCSANOW)
        mux.run()
    finally:
        try:
            termios.tcsetattr(0, termios.TCSANOW, orig)
        except Exception:
            pass
        for t in mux.live():
            try:
                os.kill(t.pid, signal.SIGHUP)
            except OSError:
                pass
        try:
            os.write(1, b"\x1b[0m")
        except OSError:
            pass
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (KeyboardInterrupt, SystemExit):
        sys.exit(0)
MUX_EOF
    return 0
}

# =============================================================================
#  自检
# =============================================================================
doctor() {
    local ps1
    echo "════════ bash.sh --doctor ════════"
    echo "bash.sh 版本 : $VERSION"
    echo "bash 版本    : $("$BASH_BIN" --version 2>/dev/null | head -1)"
    echo "python3      : ${PYTHON_BIN:-<未找到：标签页将不可用>}"
    echo
    echo "── 文件描述符 ──"
    printf '  stdin  : %s\n' "$( [ -t 0 ] && echo "是终端" || echo "不是终端（管道/重定向/无 tty）" )"
    printf '  stdout : %s\n' "$( [ -t 1 ] && echo "是终端" || echo "不是终端（被重定向）" )"
    printf '  stderr : %s\n' "$( [ -t 2 ] && echo "是终端" || echo "不是终端（被重定向）" )"
    printf '  控制终端: %s\n' "$(tty 2>/dev/null || echo '无（没有 controlling tty）')"
    echo
    echo "── 终端类型 ──"
    printf '  TERM    : %s\n' "${TERM:-<未设置>}"
    if command -v infocmp >/dev/null 2>&1; then
        if [ -n "${TERM:-}" ] && infocmp "$TERM" >/dev/null 2>&1; then
            printf '  terminfo: 存在\n'
        else
            printf '  terminfo: 缺失（readline 会退化）\n'
        fi
    else
        printf '  terminfo: 本机没有 infocmp，无法检测\n'
    fi
    printf '  locale  : LANG=%s  LC_ALL=%s\n' "${LANG:-<未设置>}" "${LC_ALL:-<未设置>}"
    echo
    echo "── 窗口尺寸 ──"
    printf '  stty size: %s\n' "$(stty size 2>/dev/null || echo '取不到')"
    printf '  COLUMNS/LINES: %s / %s\n' "${COLUMNS:-<未设置>}" "${LINES:-<未设置>}"
    echo
    echo "── 终端模式 (stty -a 关键项) ──"
    printf '  '
    stty -a 2>/dev/null | tr ';' '\n' \
        | grep -Eo '(^| )-?(icanon|echo|echoe|echok|isig|icrnl|onlcr|opost|ixon|iutf8)( |$)' \
        | tr -d ' ' | grep . | sort -u | tr '\n' ' '
    echo; echo
    echo "── 提示符 PS1（原始序列）──"
    ps1=$(PS1='' ; . "$RC_FILE" >/dev/null 2>&1; printf '%s' "$PS1")
    printf '  %s\n' "${ps1:-<空>}"
    echo
    echo "── 刷屏测试（关键）──"
    echo "  下面三行各隔 1 秒写出。每行写出时就能看到 → 链路正常；"
    echo "  三行一起蹦出来 → 终端/串口/远程控制在攒行，加 --flush。"
    echo
    printf '  ① 立即写出\n'; sleep 1
    printf '  ② 1 秒后写出\n'; sleep 1
    printf '  ③ 又过 1 秒写出\n'
    sleep 1
    echo
    echo "── 标签页 ──"
    printf '  状态: %s（最多 %s 个，免回车: %s，前台程序嗅探: %s，攒键 %sms）\n' \
        "$( [ "$TABS_ENABLED" -eq 1 ] && echo 已启用 || echo 已用 --single 关闭 )" \
        "$MAX_TABS" \
        "$( [ "$BASHSH_INSTANT" -eq 1 ] && echo 开 || echo 关 )" \
        "$( [ "$BASHSH_SNIFF" -eq 1 ] && echo 开 || echo 关 )" \
        "$(awk -v h="$BASHSH_HOLD" 'BEGIN{printf "%d", h*1000}')"
    printf '  运行时: %s\n' "$( [ -n "$PYTHON_BIN" ] && echo "多 pty 复用器（python3）" || echo "缺少 python3" )"
    echo
    echo "── 结论建议 ──"
    [ ! -t 0 ] && echo "  · stdin 不是终端：交互式 shell 无法工作，请在有 tty 的终端里运行。"
    if [ -z "${TERM:-}" ] || [ "${TERM:-}" = dumb ]; then
        echo "  · TERM 为空/dumb：试试 TERM=xterm-256color ./bash.sh"
    fi
    if [ "$(stty size 2>/dev/null | awk '{print $2}')" = "0" ] 2>/dev/null; then
        echo "  · 窗口宽度为 0：readline 位置计算会乱，试试 stty rows 24 columns 80"
    fi
    echo "  · 提示符不刷新：先试 ./bash.sh --plain / --no-title，再试 ./bash.sh --flush"
    echo "═══════════════════════════════════"
}

if [ "$DOCTOR" -eq 1 ]; then doctor; exit 0; fi

normalize_term
normalize_tty

export BASHSH_PLAIN BASHSH_TITLE BASHSH_FLUSH BASHSH_INSTANT BASHSH_MAX_TABS="$MAX_TABS"

# ---- 欢迎语 ----------------------------------------------------------------
if [ "$QUIET" -eq 0 ]; then
    if [ "$BASHSH_PLAIN" = "1" ]; then
        printf '  bash.sh · 模拟终端\n'
        [ "$TABS_ENABLED" -eq 1 ] && printf '  标签页: tabs-config 查看 / tabs-N 切换（打完即跳）\n'
        printf '\n'
    else
        printf '\033[1;37m  bash.sh · 模拟终端\033[0m\033[2m   （每个标签页是独立常驻的 shell）\033[0m\n'
        if [ "$TABS_ENABLED" -eq 1 ]; then
            printf '\033[2m  标签页: \033[0m\033[1;32mtabs-config\033[0m\033[2m 列表 · \033[0m\033[1;32mtabs-N\033[0m\033[2m 切换（打完即跳，前台程序运行时也可）\033[0m\n'
        fi
        printf '\033[2m  退出: exit 或 Ctrl+D（关掉最后一个标签页才退出）\033[0m\n\n'
    fi
fi

# ---- 启动 ------------------------------------------------------------------
if [ "$TABS_ENABLED" -eq 1 ] && [ ! -t 0 ]; then
    TABS_ENABLED=0
fi

if [ "$TABS_ENABLED" -eq 1 ]; then
    if [ -z "$PYTHON_BIN" ]; then
        echo "bash.sh: 提示 —— 没找到 python3，标签页功能回退成单会话。" >&2
        TABS_ENABLED=0
    fi
fi

if [ "$TABS_ENABLED" -eq 1 ]; then
    sweep_stale() {
        local d p
        for d in "${TMPDIR:-/tmp}"/bash.sh.tabs.*; do
            [ -d "$d" ] || continue
            p=${d##*/bash.sh.tabs.}; p=${p%%.*}
            case "$p" in ''|*[!0-9]*) continue ;; esac
            kill -0 "$p" 2>/dev/null || rm -rf "$d" 2>/dev/null
        done
    }
    sweep_stale
    TABS_DIR="$(mktemp -d "${TMPDIR:-/tmp}/bash.sh.tabs.$$.XXXXXX")" || {
        echo "bash.sh: 无法创建标签页目录，回退单会话" >&2; TABS_ENABLED=0; }
fi

if [ "$TABS_ENABLED" -eq 1 ] && write_mux; then
    export BASHSH_RC="$RC_FILE" BASHSH_TABS_DIR="$TABS_DIR" BASHSH_BASH="$BASH_BIN"
    export BASHSH_HOLD BASHSH_SNIFF="$BASHSH_SNIFF" BASHSH_MUX=1
    if [ -n "${BASHSH_DEBUG:-}" ]; then
        : > "$BASHSH_DEBUG" 2>/dev/null
        export BASHSH_DEBUG
        echo "bash.sh: 调试日志 -> $BASHSH_DEBUG" >&2
    fi
    "$PYTHON_BIN" "$MUX_PY"
    __status=$?
    if [ "$__status" -ne 0 ]; then
        echo "bash.sh: 提示 —— 标签页复用器异常退出（状态 $__status），可用 ./bash.sh --single 单会话运行。" >&2
    fi
else
    "$BASH_BIN" --noprofile --rcfile "$RC_FILE" -i
    __status=$?
fi

printf '\033[0m\033[?25h\033[?2004l' 2>/dev/null
stty sane 2>/dev/null || true
exit "$__status"

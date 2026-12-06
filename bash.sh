#!/usr/bin/env bash
# =============================================================================
#  bash.sh —— 模拟终端  v2.6
#
#  提示符：用户名@主机名(绿) :(白) 路径(蓝) $(白)   例：example@Ubuntu:~/Desktop$
#
#  标签页（默认开启，最多 9 个）：
#      tabs-config     打开标签页页面（列出数量、各标签页标题、是否在跑程序）
#      tabs-1 … tabs-9 切换到第 N 个标签页；不存在则新建
#      tabs-clear      清空当前标签页上面已有的文字（连重放缓冲一起清）
#      tabs-kill       停掉当前标签页里正在运行的程序（先等价 Ctrl+C，再 SIGTERM/SIGKILL）
#      tabs-exit       直接退出当前标签页（提示符处干净退出；有程序在跑就像关窗口一样关掉）
#      tabs-tab        给当前标签页送一个 Tab（网页控制台里 Tab 常被浏览器拿去切焦点）
#      tabs-enter      给当前标签页送一个回车
#      打完即跳，不用回车；跳转后原来那行 tabs-* 会被擦掉。
#      识别的是"行尾这个词"，所以写了一半的命令后面也能接：
#          cd /ho 然后打 tabs-tab  → 补全成 cd /home/（行里其它内容保留）
#          echo hi 然后打 tabs-enter → 直接执行这行
#      在 tabs-config 页面里：直接打数字（1-9）立刻跳转，也可以打 tabs-N，q 返回。
#
#  v2.0 起每个标签页是一个常驻 bash，跑在自己的 pty 上：
#      · 每个标签页有自己的画面，切回来时原样重放（之前的输出不会丢）
#      · 后台标签页继续运行（切走时 ping 照样在 ping）
#      · 前台程序运行时也能切标签（控制器统一收发键盘并嗅探 tabs-*，
#        识别不依赖打字速度：快打走攒键，慢打走"最近输入"后缀匹配；
#        另外直接读子进程 tty 的 icanon 判断"是否真有程序在前台"）
#      · 前台程序运行时，候选串（tabs-* 的开头几位）由我们接管上屏、子进程的回显一律丢弃，
#        所以即使输出插在回显中间（比如 ping 正常 IP 每秒回一行，把 tabs- 和 config 隔开），
#        屏幕和缓冲里都不会留下 tabs-* 的痕迹；候选串闲置 0.9 秒还没凑成模式就自动补上屏，
#        保证在 cat/REPL 里打字看得见（BASHSH_REVEAL=秒数 可调）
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

VERSION="2.6"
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
bash.sh —— 模拟终端启动器 v2.6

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
                   强刷只做"保存/恢复光标"，不会滚屏；BASHSH_FLUSH_NL=1 换回旧行为
      --raw-term   不自动修正空或 dumb 的 TERM
  -h, --help       显示本帮助
  -v, --version    显示版本

标签页（默认启用，最多 9 个）:
  tabs-config      打开标签页页面：数量 / 各标签页标题 / 是否在跑程序
  tabs-1 … tabs-9  切换到第 N 个标签页；不存在则新建
  tabs-clear       清空当前标签页上面的文字（重放缓冲一起清）
  tabs-kill        结束当前标签页里正在运行的程序（前台进程组）
  tabs-exit        直接退出当前标签页；关掉最后一个才退出整个终端
  tabs-tab         给当前标签页送一个 Tab 键（网页控制台里 Tab 常被浏览器抢走）
  tabs-enter       给当前标签页送一个回车键
  q                在页面里返回当前标签页（打完即返回）
  这些命令打完即生效，不用回车；在 tabs-config 页面里也可以直接用。
  页面里还可以直接打数字（2 就是 tabs-2）。
  传统方式同样可用：在该标签页里 exit 或 Ctrl+D。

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

    __tabs_trim_word() {                 # $1 = 行尾要吃掉的那个词
        local n=${#1}
        if [ "${#READLINE_LINE}" -ge "$n" ]; then
            READLINE_LINE="${READLINE_LINE:0:$((${#READLINE_LINE}-n))}"
            READLINE_POINT=${#READLINE_LINE}
        fi
    }

    __tabs_send_keep() {                 # 送请求，但保留行里其它内容（tabs-tab / tabs-enter）
        printf '%s\n' "$1" > "$__tabs_ctl" 2>/dev/null
        __tabs_instant=0
    }

    __tabs_key() {                       # 免回车：每敲一个字符就检查
        local __c="$1" __l
        READLINE_LINE="${READLINE_LINE:0:READLINE_POINT}${__c}${READLINE_LINE:READLINE_POINT}"
        READLINE_POINT=$((READLINE_POINT + 1))
        __l="$READLINE_LINE"
        # 认的是"行尾这个词"，所以 cd /ho 后面接 tabs-tab 也能起作用
        case "$__l" in
            *tabs-tab)    __tabs_trim_word tabs-tab;   __tabs_send_keep tabs-tab ;;
            *tabs-enter)  __tabs_trim_word tabs-enter; __tabs_send_keep tabs-enter ;;
            *tabs-kill)   __tabs_instant=1; __tabs_kill_local ;;
            *tabs-config) __tabs_instant=1; __tabs_request tabs-config ;;
            *tabs-exit)   __tabs_instant=1; __tabs_request tabs-exit ;;
            *tabs-clear)  __tabs_instant=1; __tabs_request tabs-clear ;;
            *tabs-[1-9])  __tabs_instant=1; __tabs_request "${__l##*tabs-}" ;;
        esac
    }

    __tabs_kill_local() {                # 在提示符处没有前台程序可结束
        READLINE_LINE=""; READLINE_POINT=0
        printf '\r\033[K'
        printf 'bash.sh: tabs-kill —— 当前标签页没有正在运行的程序（要离开这个标签页请用 tabs-exit）\n'
    }

    tabs-config() { __tabs_request tabs-config; }
    tabs-exit()   { __tabs_request tabs-exit; }
    tabs-clear()  { __tabs_request tabs-clear; }
    tabs-enter()  { __tabs_request tabs-enter; }   # 给当前标签页送一个回车
    tabs-tab()    { __tabs_request tabs-tab; }     # 给当前标签页送一个 Tab
    tabs-kill()   { __tabs_kill_local; }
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
        # 注意：命令里出现过的字符都要绑上，漏一个字母免回车就整条不触发
        #   tabs-config / tabs-exit / tabs-kill / tabs-clear + 数字
        for __ch in t a b s - c o n f i g e x i k l r 1 2 3 4 5 6 7 8 9; do
            bind -x "\"${__ch}\":__tabs_key '${__ch}'" 2>/dev/null
        done
        unset __ch
    fi
else
    # 单会话模式（--single 或没有 python3）：给出同名命令的等价行为
    tabs-exit()  { exit; }
    tabs-clear() { printf '\033[0m\033[2J\033[H'; }
    tabs-kill()  { printf 'bash.sh: 当前没有正在运行的程序（要退出用 tabs-exit）\n'; }
    tabs-config() { printf 'bash.sh: 单会话模式（--single），没有标签页\n'; }
    tabs-enter()  { printf 'bash.sh: 单会话模式，直接按回车即可\n'; }
    tabs-tab()    { printf 'bash.sh: 单会话模式，直接按 Tab 即可\n'; }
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
REVEAL_IDLE = float(os.environ.get("BASHSH_REVEAL", "0.9"))   # 隐藏按键闲置多久后补上屏
DEBUG_LOG = os.environ.get("BASHSH_DEBUG", "")


def dbg(msg):
    if not DEBUG_LOG:
        return
    try:
        with open(DEBUG_LOG, "a", encoding="utf-8") as f:
            f.write("%.3f %s\n" % (time.time(), msg))
    except OSError:
        pass
# 强刷：只做"保存/恢复光标"，绝不让屏幕滚行（旧版是 \e7\r\n\e8，
# 光标在最后一行时那个 \r\n 会真的滚屏，表现为提示符一路往上跑、压住上面的输出）。
# 个别控制台如果这样还刷不出来，用 BASHSH_FLUSH_NL=1 换回旧的行内换行版本。
if os.environ.get("BASHSH_FLUSH_NL", "0") == "1":
    FLUSH_SEQ = b"\x1b7\r\n\x1b8"
else:
    FLUSH_SEQ = b"\x1b7\x1b8"
CLEAR = b"\x1b[0m\x1b[2J\x1b[H"
NUM_PATS = ["tabs-%d" % i for i in range(1, MAX_TABS + 1)]
ACTIONS = ["tabs-config", "tabs-exit", "tabs-kill", "tabs-clear", "tabs-enter", "tabs-tab"]
PATTERNS = ACTIONS + NUM_PATS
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
        self.echoq = bytearray()         # 已送给子进程、其回显应当丢弃的按键（由我们负责上屏）
        self.echoq_since = 0.0           # 队列里最早一条的时间（超时作废，避免卡住）
        self.hidden = bytearray()        # 当前 tabs-* 候选串中"藏着还没上屏"的按键
        self.swallow = bytearray()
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
        self.pgrp = self.pid            # 自己的进程组（= 自己的 pid）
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

    def echoes(self):
        """子进程的 tty 会不会把按键回显出来（icanon+echo）：ping/cat 会，vim 不会"""
        try:
            lf = termios.tcgetattr(self.fd)[3]
        except (OSError, termios.error):
            return False
        return bool(lf & termios.ICANON) and bool(lf & termios.ECHO)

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
        self.hidden_idle = 0.0
        self.last_flush = 0.0
        self.enter_guard = 0.0
        self.exit_pending = None        # (标签页编号, 截止时间)：兜底强制关闭
        self.kill_pending = None        # (标签页编号, 进程组, 截止时间)：兜底 SIGKILL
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
        for t in self.tabs.values():
            t.hidden = bytearray()
            t.echoq = bytearray()
            t.swallow = bytearray()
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
        """写屏幕；--flush 下若这一段不含换行，就补一次强刷让网页控制台立刻显示。
        强刷有去抖：60ms 内的连续片段只补一次，免得 python3 的 ">>> " 这种没有换行的
        连续输出把屏幕刷得到处跳。"""
        if not data:
            return
        try:
            os.write(1, data)
        except OSError:
            return
        now = time.time()
        if (FLUSH and b"\n" not in data and 32 <= data[-1] <= 126
                and now - self.last_flush >= 0.06):
            self.last_flush = now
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
        if tab.echoq or tab.swallow:
            data = self.strip_echo(tab, data)
            if not data:
                return
        tab.append(data)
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
        out.append("  输入 \x1b[1;32mtabs-1\x1b[0m … \x1b[1;32mtabs-%d\x1b[0m 或直接打数字切换（打完即跳，不用回车）" % MAX_TABS)
        out.append("  \x1b[1;32mq\x1b[0m 返回当前标签页")
        out.append("  \x1b[2m任何时候可用：\x1b[0m\x1b[1;32mtabs-clear\x1b[0m\x1b[2m 清屏 · \x1b[0m"
                   "\x1b[1;32mtabs-kill\x1b[0m\x1b[2m 结束程序 · \x1b[0m"
                   "\x1b[1;32mtabs-exit\x1b[0m\x1b[2m 退出本标签页\x1b[0m")
        out.append("  \x1b[2m替按键：\x1b[0m\x1b[1;32mtabs-tab\x1b[0m\x1b[2m 送一个 Tab · \x1b[0m"
                   "\x1b[1;32mtabs-enter\x1b[0m\x1b[2m 送一个回车\x1b[0m")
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
        if line in ACTIONS:
            self.page_close()
            self.accept_pattern(line)
            return
        if line in NUM_PATS:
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
            if ch.isdigit():                   # 直接打数字即跳（免回车），不存在则新建
                n = int(ch)
                if n == 0:
                    self.page_msg = "没有 0 号标签页：请输入 1 … %d" % MAX_TABS
                    self.page_line = ""
                    self.page_render()
                    return
                self.page_line = ""
                self.switch(n)
                self.page_close()
                return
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
        elif s == "tabs-exit":
            self.tab_exit()
        elif s == "tabs-kill":
            self.tab_kill()
        elif s == "tabs-clear":
            self.tab_clear()
        elif s == "tabs-enter":
            self.send_key(b"\r")
        elif s == "tabs-tab":
            self.send_key(b"\t")
        else:
            self.switch(int(s[5:]))

    # ---------- tabs-enter / tabs-tab ----------
    def send_key(self, data):
        """把一个按键送给当前标签页（网页控制台里 Tab 常被浏览器拿去切焦点，
        回车也不一定送得到，就用这两条命令代替）"""
        tab = self.active
        if tab is None or not tab.alive:
            return
        if self.page:
            self.page_close()
        self.cand = b""
        self.hold_until = None
        tab.write(data)
        if data == b"\r":
            self.enter_guard = time.time()
        dbg("send_key tab%d %r" % (tab.idx, data))

    # ---------- tabs-exit / tabs-kill / tabs-clear ----------
    def show_msg(self, tab, text):
        data = text.encode("utf-8")
        tab.append(data)
        if tab is self.active and not self.page:
            self.emit(data)

    def fg_pgrp(self, tab):
        try:
            return os.tcgetpgrp(tab.fd)
        except OSError:
            return None

    def tab_clear(self):
        """tabs-clear：清空当前标签页的画面（屏幕 + 重放缓冲都清）"""
        tab = self.active
        if tab is None:
            return
        if self.page:
            self.page_close()
        tab.buf = bytearray(CLEAR)
        tab.hidden = bytearray()
        tab.echoq = bytearray()
        tab.swallow = bytearray()
        self.cand = b""
        self.hold_until = None
        dbg("tab_clear %d" % tab.idx)
        if self.fg_pgrp(tab) == tab.pgrp:
            # 在提示符处：交给 readline 的 clear-screen（Ctrl+L），它会清屏并重画提示符
            tab.write(b"\x0c")
        else:
            # 有程序在前台：直接清屏，程序之后的输出照常追加
            self.emit(CLEAR)

    def tab_kill(self):
        """tabs-kill：停掉当前标签页里正在运行的程序
        第一步等价于 Ctrl+C（SIGINT 送到前台进程组，循环/复合命令也能停），
        0.6 秒还没回到提示符就 SIGTERM，再 0.7 秒还不退就 SIGKILL。"""
        tab = self.active
        if tab is None or not tab.alive:
            return
        fg = self.fg_pgrp(tab)
        if not fg or fg == tab.pgrp:
            self.show_msg(tab, "\r\nbash.sh: 当前标签页没有正在运行的程序（要离开这个标签页请用 tabs-exit）\r\n")
            return
        tab.write(b"\x03")                  # 和 Ctrl+C 完全一样：由 tty 驱动送给前台进程组
        self.kill_pending = [tab.idx, time.time() + 0.6, 1]
        dbg("tab_kill tab%d fg=%d (SIGINT via 0x03)" % (tab.idx, fg))

    def tab_exit(self):
        """tabs-exit：直接退出当前标签页（提示符处干净退出；有程序在跑就像关窗口一样关掉）"""
        tab = self.active
        if tab is None or not tab.alive:
            return
        if self.page:
            self.page_close()
        self.cand = b""
        self.hold_until = None
        fg = self.fg_pgrp(tab)
        if fg == tab.pgrp:                       # 在提示符处：走 exit，历史照常落盘
            tab.write(b"exit\n")
            self.exit_pending = (tab.idx, time.time() + 1.0)
            dbg("tab_exit (clean) tab%d" % tab.idx)
        else:                                    # 有程序在跑：直接关，子进程收到 SIGHUP
            dbg("tab_exit (force) tab%d" % tab.idx)
            self.close(tab)

    def check_pending(self):
        now = time.time()
        if self.exit_pending and now >= self.exit_pending[1]:
            idx = self.exit_pending[0]
            self.exit_pending = None
            t = self.tabs.get(idx)
            if t is not None and t.alive:
                dbg("exit fallback: 强制关闭 tab%d" % idx)
                self.close(t)
        if self.kill_pending and now >= self.kill_pending[1]:
            idx, _, stage = self.kill_pending
            self.kill_pending = None
            t = self.tabs.get(idx)
            if t is not None and t.alive:
                fg = self.fg_pgrp(t)
                if fg and fg != t.pgrp:          # 还在跑 → 升级
                    sig = signal.SIGTERM if stage == 1 else signal.SIGKILL
                    try:
                        os.killpg(fg, sig)
                        dbg("tab_kill escalate stage=%d sig=%d pgrp=%d" % (stage, sig, fg))
                    except OSError:
                        pass
                    if stage == 1:
                        self.kill_pending = [idx, now + 0.7, 2]

    def send_bytes(self, tab, data, hide=False):
        """把按键送给子进程。hide=True：这一段可能是 tabs-* 的开头，先不在屏幕上显示，
        并记进 echoq 丢弃子进程的回显 —— 这样输出插进回显中间时也不会留下痕迹"""
        tab.write(data)
        tab.recent_in = bytearray((bytes(tab.recent_in) + data)[-32:])
        printable = all(32 <= b <= 126 for b in data)
        if hide and printable and tab.echoes():
            if not tab.echoq:
                tab.echoq_since = time.time()
            tab.echoq += data
            tab.hidden += data
            self.hidden_idle = time.time()
        dbg("  -> tab%d %r hide=%s hidden=%r" % (tab.idx, bytes(data), hide, bytes(tab.hidden)))

    # ---------- 回显的丢弃与补上屏 ----------
    ECHO_TTL = 1.5

    def strip_echo(self, tab, data):
        """从子进程输出里摘掉它对按键的回显（块首逐字节；块中要求连续 >=3 位）"""
        q = tab.echoq
        if q and time.time() - tab.echoq_since > self.ECHO_TTL:
            dbg("  echoq 超时作废 %r" % bytes(q))
            q.clear()
        if tab.swallow:
            i = 0
            while i < len(data) and tab.swallow and data[i] == tab.swallow[0]:
                tab.swallow = tab.swallow[1:]
                i += 1
            data = data[i:]
            if not data:
                return data
        if not q:
            return data
        i = 0
        while i < len(data) and q and data[i] == q[0]:
            del q[:1]
            i += 1
        out = bytearray(data[i:])
        if q and len(out) > 3:                    # 输出插在回显中间的情况
            res = bytearray()
            j = 0
            while j < len(out):
                run = 0
                while run < len(q) and j + run < len(out) and out[j + run] == q[run]:
                    run += 1
                if run >= 3:
                    del q[:run]
                    j += run
                else:
                    res.append(out[j])
                    j += 1
            out = res
        if not q:
            tab.echoq_since = 0.0
        return bytes(out)

    def check_idle_reveal(self):
        """藏着的按键闲置太久（显然不是 tabs-*）就补上屏，免得在 cat/REPL 里打字看不见"""
        tab = self.active
        if tab is None or self.page or not tab.hidden:
            return
        if self.hidden_idle and time.time() - self.hidden_idle >= REVEAL_IDLE:
            self.hidden_idle = 0.0
            self.force_reveal(tab)
            self.cand = b""
            self.hold_until = None

    def force_reveal(self, tab):
        h = bytes(tab.hidden)
        if not h:
            return
        tab.hidden = bytearray()
        tab.append(h)
        if tab is self.active and not self.page:
            self.emit(h)
        dbg("  force reveal %r" % h)

    def reveal_if_broken(self, tab):
        """候选串断了：把藏着没上屏的按键补上屏（它们早已送进程序）"""
        h = bytes(tab.hidden)
        if not h:
            return
        keep = 0
        for L in range(min(len(h), MAXPLEN), 0, -1):
            if any(p.startswith(h[-L:].decode("latin-1")) for p in PATTERNS):
                keep = L
                break
        if keep == len(h):
            return
        show = h[:len(h) - keep] if keep else h
        tab.hidden = bytearray(h[len(h) - keep:]) if keep else bytearray()
        tab.append(show)
        if tab is self.active and not self.page:
            self.emit(show)
        dbg("  reveal %r (keep %d)" % (show, keep))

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

    def drop_hidden(self, tab, pat):
        """识别成功：把候选串相关的隐藏按键彻底丢弃；夹在里面的无关按键补上屏"""
        pb = pat.encode()
        h = bytes(tab.hidden)
        if h:
            rest = h[:-len(pb)] if h.endswith(pb) else h
            if rest:
                tab.append(rest)
                if tab is self.active and not self.page:
                    self.emit(rest)
        tab.hidden = bytearray()
        tab.echoq = bytearray()
        tab.echoq_since = 0.0
        tab.swallow = bytearray()
        dbg("  drop hidden, echoq=%r" % bytes(tab.echoq))

    def intercept(self, tab, s, residue=True):
        dbg("intercept %r residue=%s mode=%s tab=%d" % (s, residue, tab.mode, tab.idx))
        self.drop_hidden(tab, s)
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
        # 有些控制台（翼龙/Pterodactyl 面板等）回车发的是 CRLF，pty 会当成两次回车
        #（一次执行 + 一次空行）。这里归一成单个 CR。
        if b"\r\n" in data:
            data = data.replace(b"\r\n", b"\r")
        if self.page:
            self.page_input(data)
            return
        # 刚由 tabs-enter 注入过回车：紧跟着的重复回车吞掉，免得"按一次跳好几行"
        if self.enter_guard:
            if data[:1] in (b"\r", b"\n") and time.time() - self.enter_guard <= 0.35:
                data = data[1:]
                self.enter_guard = 0.0
                dbg("  swallowed duplicate enter")
                if not data:
                    return
            elif data[:1] and 32 <= data[0] <= 126:
                self.enter_guard = 0.0
        tab = self.active
        if tab is None:
            return
        busy = tab.mode == "running" or tab.foreground_busy()
        # 「攒键」只在真的切到前台程序时做（mode 由 PROMPT_COMMAND 精确维护）。
        # 只靠 icanon 判断出来的"忙"常常是 bash 两行命令之间的瞬间窗口，
        # 这时攒键会把行尾字符扣住，赶上回车就丢字（就是面板上"结尾的 t 没了"）。
        hold_ok = tab.mode == "running"
        dbg("input %r mode=%s busy=%s hold=%s" % (data, tab.mode, busy, hold_ok))
        for b in data:
            if SNIFF and busy:
                if self.busy_key(tab, b, hold_ok):
                    return
            else:
                self.send_bytes(tab, bytes([b]))
                if b in (10, 13):
                    tab.mode = "running"
                    tab.recent_in.clear()
                    dbg("  tab%d -> running" % tab.idx)

    def busy_key(self, tab, b, hold_ok=True):
        """有程序在前台时的一个按键：攒键 → 送程序 → 决定上不上屏。返回 True 表示已切走"""
        if not (32 <= b <= 126):        # 回车、Tab、Ctrl+C、退格：先把攒着的前缀送出去
            if self.cand:
                self.send_bytes(tab, self.cand, hide=True)   # 关键：不能丢（以前直接扔了）
                self.cand = b""
            self.hold_until = None
            self.force_reveal(tab)
            self.send_bytes(tab, bytes([b]))
            if b in (10, 13):
                tab.recent_in.clear()
            return False
        if not hold_ok:                 # 不是真前台程序：立刻送出去，只保留后缀识别
            self.send_bytes(tab, bytes([b]))
            return self.ring_hit(tab)
        ch = chr(b)
        if self.cand or any(p.startswith(ch) for p in PATTERNS):
            self.cand += bytes([b])
            s = self.cand.decode("latin-1")
            if any(p.startswith(s) for p in PATTERNS):
                if s in PAT_SET:
                    self.cand = b""
                    self.hold_until = None
                    self.intercept(tab, s, residue=False)   # 这些字节从未送给程序，不会回显
                    return True
                self.hold_until = time.time() + HOLD
                return False
            cand, self.cand = self.cand, b""
            self.hold_until = None
            self.send_bytes(tab, cand, hide=True)            # 前缀断了：整段送出去
            self.reveal_if_broken(tab)
            return self.ring_hit(tab)
        self.send_bytes(tab, bytes([b]), hide=True)
        self.reveal_if_broken(tab)
        return self.ring_hit(tab)

    def flush_cand(self):
        if self.cand and self.active is not None:
            self.send_bytes(self.active, self.cand, hide=True)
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
            if self.hidden_idle:                     # 藏着的按键要等"闲置补上屏"的定时器
                left = max(0.0, REVEAL_IDLE - (time.time() - self.hidden_idle))
                timeout = left if timeout is None else min(timeout, left)
            for pend in (self.exit_pending, self.kill_pending):
                if pend:
                    left = max(0.0, pend[-1] - time.time())
                    timeout = left if timeout is None else min(timeout, left)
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
            self.check_idle_reveal()
            self.check_pending()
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
            printf '\033[2m          \033[0m\033[1;32mtabs-clear\033[0m\033[2m 清屏 · \033[0m\033[1;32mtabs-kill\033[0m\033[2m 结束程序 · \033[0m\033[1;32mtabs-exit\033[0m\033[2m 退出本标签页\033[0m\n'
            printf '\033[2m          \033[0m\033[1;32mtabs-tab\033[0m\033[2m 送 Tab · \033[0m\033[1;32mtabs-enter\033[0m\033[2m 送回车\033[0m\n'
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

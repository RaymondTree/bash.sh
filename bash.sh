#!/usr/bin/env bash
# =============================================================================
#  bash.sh —— 模拟终端  v1.4（标签页：tabs-config / tabs-N，打完即跳，无需回车）
#
#  提示符：用户名@主机名(绿) :(白) 路径(蓝) $(白)   例：example@Ubuntu:~/Desktop$
#
#  标签页（默认开启）：
#      tabs-config    进入"标签页"页面：列出所有标签页数量与标题(当前目录)
#      tabs-1 … tabs-9 切换到第 N 个标签页；不存在则新建
#                      ★ 打完最后一个字符就立刻跳，不用按回车；
#                        跳转后原来那行 tabs-* 会被擦掉；
#                        页面里同样免回车（q 也是打完即返回）。
#                      想改回"回车确认"：./bash.sh --no-instant
#
#  用法：
#      ./bash.sh               进入模拟终端（带标签页）
#      ./bash.sh --single      不开标签页，单会话（旧行为）
#      ./bash.sh --doctor      自检
#      ./bash.sh --plain       无颜色
#      ./bash.sh --no-title    不发窗口标题序列
#      ./bash.sh --flush       攒行链路（串口/网页控制台）兼容
#      ./bash.sh -q            不打印欢迎语
# =============================================================================

set -o pipefail

VERSION="1.4"
QUIET=0
DOCTOR=0
BASHSH_PLAIN=0
BASHSH_TITLE=1
BASHSH_FLUSH=0
RAW_TERM=0
TABS_ENABLED=1
BASHSH_INSTANT=1
MAX_TABS=9

usage() {
    cat <<'EOF'
bash.sh —— 模拟终端启动器 v1.3

用法: ./bash.sh [选项]

  -q, --quiet      不打印欢迎语，直接给出提示符
      --single     不启用标签页（单会话，v1.2 行为）
      --no-instant 标签页命令要按回车才生效（默认是打完 tabs-* 立即跳转）
      --doctor     自检模式：打印终端环境信息 + 刷屏测试，不进入终端
      --plain      关闭所有颜色
      --no-title   不发送窗口标题(OSC)序列
      --flush      攒行链路兼容模式（串口 / 网页控制台 / IPMI SOL）
      --raw-term   不自动修正空或 dumb 的 TERM
  -h, --help       显示本帮助
  -v, --version    显示版本

标签页（默认启用，最多 9 个）:
  tabs-config      打开标签页页面：看数量和各标签页标题(当前目录)
  tabs-1 … tabs-9  切换到第 N 个标签页；不存在则新建
                   （打完就跳，不用回车；加 --no-instant 可改回回车确认）
  q                在页面里返回当前标签页
  退出某个标签页：在该标签页里 exit 或 Ctrl+D（关掉最后一个才退出整个终端）

提示符: 用户名@主机名(绿) :(白) 路径(蓝) $(白)
EOF
}

for arg in "$@"; do
    case "$arg" in
        -q|--quiet)   QUIET=1 ;;
        --single)     TABS_ENABLED=0 ;;
        --no-instant) BASHSH_INSTANT=0 ;;
        --doctor)     DOCTOR=1 ;;
        --plain)      BASHSH_PLAIN=1 ;;
        --no-title)   BASHSH_TITLE=0 ;;
        --flush)      BASHSH_FLUSH=1 ;;
        --raw-term)   RAW_TERM=1 ;;
        -h|--help)    usage; exit 0 ;;
        -v|--version) echo "bash.sh $VERSION"; exit 0 ;;
        *) echo "bash.sh: 未知参数: $arg（试试 ./bash.sh -h）" >&2; exit 2 ;;
    esac
done

BASH_BIN="$(command -v bash 2>/dev/null)"
if [ -z "$BASH_BIN" ]; then
    echo "bash.sh: 找不到 bash，无法启动" >&2
    exit 1
fi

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
        echo "bash.sh: 提示 —— TERM 为空或为 dumb，已临时改用 xterm-256color（否则方向键/补全/颜色都会退化）。" >&2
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
        echo "bash.sh: 提示 —— 终端没有报告窗口大小（串口/容器里很常见），已兜底为 80x24。" >&2
    fi
}

# =============================================================================
#  被拉起的交互式 bash 的启动脚本
# =============================================================================
RC_FILE="$(mktemp "${TMPDIR:-/tmp}/bash.sh.rc.XXXXXX")" || {
    echo "bash.sh: 无法创建临时文件" >&2
    exit 1
}
TABS_DIR=""
cleanup() { [ -n "$TABS_DIR" ] && rm -rf "$TABS_DIR"; rm -f "$RC_FILE"; }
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

# ---------- 标签页环境 ----------
__tabs_dir="${BASHSH_TABS_DIR:-}"
__tabs_id="${BASHSH_TAB_ID:-1}"

# ---------- 提示符 ----------
if [ "${BASHSH_TITLE:-1}" = "1" ] && [ -n "${TERM:-}" ] && [ "$TERM" != "dumb" ] \
   && [ "$TERM" != "linux" ]; then
    if [ -n "$__tabs_dir" ]; then
        __title='\[\e]0;['"$__tabs_id"'] \u@\h: \w\a\]'   # 标签页编号进窗口标题
    else
        __title='\[\e]0;\u@\h: \w\a\]'
    fi
else
    __title=''
fi

if [ "${BASHSH_FLUSH:-0}" = "1" ]; then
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
#  标签页：状态快照 + 让出控制权
#  切换时把本标签页的 shell 状态（目录 / 变量 / 函数 / 别名）落盘后退出，
#  控制器再按快照把目标标签页拉起来 —— 每个标签页因此互不干扰。
# ===========================================================================
if [ -n "$__tabs_dir" ]; then
    __tabs_cwdfile="$__tabs_dir/tab$__tabs_id.cwd"
    __tabs_statefile="$__tabs_dir/tab$__tabs_id.state"
    __tabs_fnbase="$__tabs_dir/tab$__tabs_id.fnbase"

    # 提示符每次出现时把当前目录写给控制器（标签页标题 = 当前目录）
    __tabs_update() { printf '%s' "$PWD" > "$__tabs_cwdfile" 2>/dev/null; }

    __tabs_save() {
        __tabs_update
        {
            printf 'cd %q\n' "$PWD"
            # 只保存"用户自己的"变量：过滤掉 bash 内置/易变变量和本脚本的 __ 前缀变量
            declare -p 2>/dev/null | grep -Ev \
              '^declare -[a-zA-Z-]+ (BASH[^=]*|EUID|UID|PPID|SHELLOPTS|FUNCNAME|GROUPS|RANDOM|SRANDOM|SECONDS|LINENO|EPOCH[^=]*|OPTIND|OPTERR|HISTCMD|HISTFILE|COMP_[^=]*|DIRSTACK|PIPESTATUS|_|PWD|OLDPWD|SHLVL|PS1|PS2|PS4|PROMPT_COMMAND|COLUMNS|LINES|IFS|MACHTYPE|HOSTTYPE|OSTYPE|TERM|EDITOR|PAGER|LESS|BASHSH_[^=]*|__[^=]*)='
            # 只导出用户后来自己定义的函数（启动时就有的，比如 bash-completion，跳过）
            if [ -r "$__tabs_fnbase" ]; then
                while IFS= read -r __fn; do
                    declare -f -- "$__fn" 2>/dev/null
                done < <(comm -13 <(sort "$__tabs_fnbase") <(compgen -A function | sort))
            fi
            alias -p 2>/dev/null
        } > "$__tabs_statefile" 2>/dev/null
    }

    __tabs_leave() {          # $1 = config 或 目标标签页编号
        __tabs_save
        printf '%s' "$1" > "$__tabs_dir/request" 2>/dev/null
        # 把刚输入的 tabs-* 从屏幕上擦掉：
        #   即时触发 → 光标还在命令行上，清当前行即可
        #   回车/Paste 触发 → 光标已到下一行，先上移一行再清
        if [ "${__tabs_instant:-0}" = "1" ]; then
            printf '\r\033[K'
        else
            printf '\033[1A\r\033[K'
        fi
        exec 1>/dev/null 2>/dev/null    # 吞掉交互式 bash 退出时那行 "exit"
        exit 0
    }

    # 免回车：把可能"打完 tabs-*"的按键逐个接管，收齐就立刻跳转
    __tabs_instant=0
    __tabs_key() {            # $1 = 刚按下的字符
        local __c="$1"
        READLINE_LINE="${READLINE_LINE:0:READLINE_POINT}${__c}${READLINE_LINE:READLINE_POINT}"
        READLINE_POINT=$((READLINE_POINT + 1))
        case "$READLINE_LINE" in
            tabs-config) __tabs_instant=1; __tabs_leave config ;;
            tabs-[1-9])  __tabs_instant=1; __tabs_leave "${READLINE_LINE#tabs-}" ;;
        esac
    }

    tabs-config() { __tabs_leave config; }
    # 只接管"组成 tabs-config / tabs-N 所需的字符"，其他按键行为完全不变
    if [ "${BASHSH_INSTANT:-1}" = "1" ]; then
        for __ch in t a b s - c o n f i g 1 2 3 4 5 6 7 8 9; do
            bind -x "\"${__ch}\":__tabs_key '${__ch}'" 2>/dev/null
        done
        unset __ch
    fi
    tabs-1() { __tabs_leave 1; }
    tabs-2() { __tabs_leave 2; }
    tabs-3() { __tabs_leave 3; }
    tabs-4() { __tabs_leave 4; }
    tabs-5() { __tabs_leave 5; }
    tabs-6() { __tabs_leave 6; }
    tabs-7() { __tabs_leave 7; }
    tabs-8() { __tabs_leave 8; }
    tabs-9() { __tabs_leave 9; }

    command_not_found_handle() {
        case "$1" in
            tabs-*)
                printf 'bash.sh: 标签页编号只有 tabs-1 … tabs-%s（最多 %s 个）\n' "${BASHSH_MAX_TABS:-9}" "${BASHSH_MAX_TABS:-9}" >&2
                return 127 ;;
            *)
                printf 'bash: %s: command not found\n' "$1" >&2
                return 127 ;;
        esac
    }

    PROMPT_COMMAND='__tabs_update'

    # 启动时的函数清单作为基线（恢复状态前记录）
    compgen -A function 2>/dev/null | sort > "$__tabs_fnbase" 2>/dev/null

    # 恢复本标签页上次的状态
    if [ -r "$__tabs_statefile" ]; then
        . "$__tabs_statefile" >/dev/null 2>&1 || true
    fi
fi
RC_EOF

# =============================================================================
#  自检
# =============================================================================
doctor() {
    local ps1
    echo "════════ bash.sh --doctor ════════"
    echo "bash.sh 版本 : $VERSION"
    echo "bash 版本    : $("$BASH_BIN" --version 2>/dev/null | head -1)"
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
            printf '  terminfo: 缺失（readline 会退化 → 无方向键/无补全）\n'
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
    printf '  状态: %s（最多 %s 个，免回车跳转: %s）\n' \
        "$( [ "$TABS_ENABLED" -eq 1 ] && echo 已启用 || echo 已用 --single 关闭 )" "$MAX_TABS" \
        "$( [ "$BASHSH_INSTANT" -eq 1 ] && echo 开 || echo '关(--no-instant)' )"
    printf '  命令: tabs-config / tabs-1 … tabs-%s\n' "$MAX_TABS"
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

if [ "$DOCTOR" -eq 1 ]; then
    doctor
    exit 0
fi

normalize_term
normalize_tty

export BASHSH_PLAIN BASHSH_TITLE BASHSH_FLUSH BASHSH_INSTANT BASHSH_MAX_TABS="$MAX_TABS"

# =============================================================================
#  标签页控制器
# =============================================================================
TAB_EXISTS=()
CURRENT=1
NEXT=""

tab_create() {                     # $1 = 编号
    local i="$1"
    [ -n "${TAB_EXISTS[$i]:-}" ] && return 0
    TAB_EXISTS[$i]=1
    printf '%s' "${HOME:-~}" > "$TABS_DIR/tab$i.cwd"
}

tab_close() {                      # $1 = 编号
    TAB_EXISTS[$1]=""
    rm -f "$TABS_DIR/tab$1.cwd" "$TABS_DIR/tab$1.state" \
          "$TABS_DIR/tab$1.hist" 2>/dev/null
}

tab_count() {
    local n=0 i
    for i in $(seq 1 "$MAX_TABS"); do [ -n "${TAB_EXISTS[$i]:-}" ] && n=$((n+1)); done
    printf '%s' "$n"
}

tab_first() {                      # 编号最小的现存标签页
    local i
    for i in $(seq 1 "$MAX_TABS"); do
        [ -n "${TAB_EXISTS[$i]:-}" ] && { printf '%s' "$i"; return 0; }
    done
    printf '%s' ""
}

tab_title() {                      # $1 = 编号 → 标题（当前目录，家目录缩成 ~）
    local d
    d=$(cat "$TABS_DIR/tab$1.cwd" 2>/dev/null)
    [ -z "$d" ] && d="${HOME:-~}"
    case "$d" in
        "$HOME")      printf '~' ;;
        "$HOME"/*)    printf '~%s' "${d#"$HOME"}" ;;
        *)            printf '%s' "$d" ;;
    esac
}

flush_typeahead() {                # 丢掉切换瞬间还堆在终端缓冲区里的按键
    local __x
    while IFS= read -rsn1 -t 0.02 __x 2>/dev/null; do :; done
}

run_tab() {                        # $1 = 编号；前台运行，直到它退出
    flush_typeahead
    BASHSH_TABS_DIR="$TABS_DIR" \
    BASHSH_TAB_ID="$1" \
    HISTFILE="$TABS_DIR/tab$1.hist" \
        "$BASH_BIN" --noprofile --rcfile "$RC_FILE" -i
}

clear_screen() {
    [ "$BASHSH_PLAIN" = "1" ] || printf '\033[H\033[2J'
}

render_page() {                    # $1 = 提示信息
    local i mark c1 c2 c3 cr
    if [ "$BASHSH_PLAIN" = "1" ]; then
        c1=''; c2=''; c3=''; cr=''
    else
        c1='\033[1;37m'; c2='\033[1;32m'; c3='\033[2m'; cr='\033[0m'
    fi
    clear_screen
    printf "${c1}══════════════════════════════════════════════════════════${cr}\n"
    printf "${c1}  标签页 (tabs)${cr}${c3}                               当前: #%s${cr}\n" "$CURRENT"
    printf "${c1}══════════════════════════════════════════════════════════${cr}\n"
    printf "   #   标题（该标签页的当前目录）\n"
    for i in $(seq 1 "$MAX_TABS"); do
        [ -n "${TAB_EXISTS[$i]:-}" ] || continue
        mark=' '
        [ "$i" = "$CURRENT" ] && mark='*'
        printf "${c2} %s %s${cr}   %s\n" "$mark" "$i" "$(tab_title "$i")"
    done
    printf "${c1}──────────────────────────────────────────────────────────${cr}\n"
    printf "${c3}  共 %s 个标签页（最多 %s 个）${cr}\n" "$(tab_count)" "$MAX_TABS"
    printf "  输入 ${c2}tabs-1${cr} … ${c2}tabs-%s${cr} 切换到对应标签页（不存在会新建）\n" "$MAX_TABS"
    printf "  ${c2}q${cr} 返回当前标签页\n"
    if [ -n "${1:-}" ]; then
        printf "\n  ${c1}%s${cr}\n" "$1"
    fi
    printf '\n> '
    # 攒行链路（--flush）下，页面里的 "> " 也要强制刷出来，否则要等你按回车才可见
    [ "${BASHSH_FLUSH:-0}" = "1" ] && printf '\0337\r\n\0338'
}

page_read() {                      # 逐字符读入；凑够 tabs-config / tabs-N / q 立即返回
    local buf="" ch st
    ANSWER=""
    while :; do
        IFS= read -rsn1 ch; st=$?
        if [ "$st" -gt 128 ]; then               # Ctrl+C 打断 → 当作返回
            printf '^C\r\n'; ANSWER="q"; return 0
        fi
        if [ "$st" -ne 0 ]; then                 # Ctrl+D / EOF → 返回
            printf '\r\n'; ANSWER=""; return 2
        fi
        case "$ch" in
            $'\r'|$'\n'|'')                     # 回车：按普通输入处理
                printf '\r\n'; ANSWER="$buf"; return 0 ;;
            $'\x7f'|$'\b')                      # 退格
                if [ -n "$buf" ]; then buf="${buf%?}"; printf '\b \b'; fi ;;
            *)
                buf+="$ch"; printf '%s' "$ch"
                case "$buf" in
                    tabs-config|tabs-[1-9]|q|Q)  # 打完即触发，无需回车
                        printf '\r\033[K'; ANSWER="$buf"; return 0 ;;
                esac ;;
        esac
    done
}

show_page() {                      # 标签页页面：静态列表 + 免回车输入
    local ans msg=""
    NEXT=""
    flush_typeahead                # 别让触发跳转时多按的那下回车把页面关掉
    while :; do
        render_page "$msg"; msg=""
        page_read; ans=$ANSWER
        case "$ans" in
            ''|q|Q)            NEXT=$CURRENT; break ;;
            tabs-[1-9])        NEXT=${ans#tabs-} ;;
            tabs-[0-9]*)
                msg="输入无效：标签页编号只有 1 ~ $MAX_TABS"
                continue ;;
            [1-9])             NEXT=$ans ;;
            *)
                msg="输入无效：请输入 tabs-1 … tabs-$MAX_TABS，或 q 返回"
                continue ;;
        esac
        [ -n "$NEXT" ] && break
    done
    clear_screen          # 离开页面时擦掉，回到干净的空屏
}

main_loop() {
    tab_create 1
    CURRENT=1
    local req
    while :; do
        run_tab "$CURRENT"

        req=$(cat "$TABS_DIR/request" 2>/dev/null)
        rm -f "$TABS_DIR/request" 2>/dev/null

        case "$req" in
            config)
                NEXT=""
                show_page
                [ -n "$NEXT" ] && tab_create "$NEXT"
                ;;
            [1-9])
                NEXT=$req
                tab_create "$NEXT"
                ;;
            ""|*)
                # 没有请求 = 用户在这个标签页里 exit / Ctrl+D → 关掉该标签页
                tab_close "$CURRENT"
                if [ "$(tab_count)" -eq 0 ]; then
                    printf '\n所有标签页都已关闭，退出模拟终端。\n'
                    return 0
                fi
                NEXT=$(tab_first)
                ;;
        esac

        CURRENT=${NEXT:-$CURRENT}
        NEXT=""
    done
}

if [ "$QUIET" -eq 0 ]; then
    if [ "$BASHSH_PLAIN" = "1" ]; then
        printf '  bash.sh · 模拟终端\n'
        [ "$TABS_ENABLED" -eq 1 ] && printf '  标签页: tabs-config 查看 / tabs-N 切换   |   exit 或 Ctrl+D 退出\n'
        printf '\n'
    else
        printf '\033[1;37m  bash.sh · 模拟终端\033[0m\033[2m   （本质是干净的 bash 子进程，命令全部可用）\033[0m\n'
        if [ "$TABS_ENABLED" -eq 1 ]; then
            printf '\033[2m  标签页: \033[0m\033[1;32mtabs-config\033[0m\033[2m 查看列表 · \033[0m\033[1;32mtabs-N\033[0m\033[2m 切换    |    exit 或 Ctrl+D 退出\033[0m\n'
        else
            printf '\033[2m  提示符 = 用户@主机(绿) :(白) 路径(蓝) $(白)   |   exit 或 Ctrl+D 退出\033[0m\n'
        fi
        printf '\n'
    fi
fi

sweep_stale_tabs() {                # 清掉被 kill -9 之类打断、没来得及清理的旧目录
    local d p
    for d in "${TMPDIR:-/tmp}"/bash.sh.tabs.*; do
        [ -d "$d" ] || continue
        p=${d##*/bash.sh.tabs.}; p=${p%%.*}
        case "$p" in ''|*[!0-9]*) continue ;; esac
        kill -0 "$p" 2>/dev/null || rm -rf "$d" 2>/dev/null
    done
}

if [ "$TABS_ENABLED" -eq 1 ]; then
    sweep_stale_tabs
    TABS_DIR="$(mktemp -d "${TMPDIR:-/tmp}/bash.sh.tabs.$$.XXXXXX")" || {
        echo "bash.sh: 无法创建标签页临时目录，回退到单会话" >&2
        TABS_ENABLED=0
    }
fi

if [ "$TABS_ENABLED" -eq 1 ]; then
    # 页面里的 Ctrl+C 只当作"取消当前输入"，不要杀掉控制器；
    # 用 trap 处理而不是 ignore，子进程 exec 后会恢复默认行为。
    trap ':' INT
    main_loop
    __status=$?
else
    "$BASH_BIN" --noprofile --rcfile "$RC_FILE" -i
    __status=$?
fi

printf '\033[0m\033[?25h\033[?2004l' 2>/dev/null
stty sane 2>/dev/null || true
exit "$__status"

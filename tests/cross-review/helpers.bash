# 교차 리뷰 테스트가 함께 쓰는 함수. 각 .bats 파일의 setup에서 load helpers로 불러 common_setup을 부른다.
# 테스트는 Codex를 호출하지 않는다. codex · git · date · awk · timeout이 필요한 테스트는 fakes/의 가짜 명령을 PATH 앞에 둔다.

bats_require_minimum_version 1.5.0

REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
PLUGIN_DIR="$REPO_ROOT/plugins/cross-review"
SCRIPTS="$PLUGIN_DIR/skills/review/scripts"

# Git Bash에서는 경로를 D:/a/b 형식으로 바꾼다. 스크립트가 세션 기록과 출력에 쓰는 형식이다.
mixed() {
    if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s\n' "$1"; fi
}

# 저장소 루트를 스크립트가 보는 형식으로 출력한다.
# Windows 러너의 임시 폴더에는 짧은 이름(RUNNER~1)이 섞일 수 있어, 테스트가 만든 경로 대신 git이 내는 경로를 쓴다.
top() {
    mixed "$(git -C "$1" rev-parse --show-toplevel)"
}

common_setup() {
    # PC마다 다른 git 설정(core.autocrlf 등)이 결과를 바꾸지 않도록 테스트용 설정만 쓴다.
    export GIT_CONFIG_NOSYSTEM=1
    # Windows에서는 프로세스를 띄울 때마다 시간이 걸리므로 git config 대신 파일을 직접 쓴다.
    export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
    printf '[user]\n\tname = test\n\temail = test@example.com\n[init]\n\tdefaultBranch = main\n[core]\n\tautocrlf = false\n' \
        > "$GIT_CONFIG_GLOBAL"
    export CLAUDE_PLUGIN_DATA="$BATS_TEST_TMPDIR/plugin-data"
    unset CLAUDE_PROJECT_DIR CROSS_REVIEW_DRY_RUN CROSS_REVIEW_BUDGET CROSS_REVIEW_MIN_RUN FAKE_CODEX FAKE_GIT_FAIL FAKE_AWK_FAIL
    export REAL_GIT REAL_DATE REAL_AWK FAKE_LOG
    REAL_GIT="$(command -v git)"
    REAL_DATE="$(command -v date)"
    REAL_AWK="$(command -v awk)"
    FAKE_LOG="$BATS_TEST_TMPDIR/fake-log"
    FAKE_BIN="$BATS_TEST_TMPDIR/bin"
    mkdir -p "$FAKE_LOG" "$FAKE_BIN"
    # PATH에 C:/… 형식을 넣으면 콜론에서 잘리므로 Git Bash 형식으로 넣는다.
    if command -v cygpath >/dev/null 2>&1; then FAKE_BIN="$(cygpath -u "$FAKE_BIN")"; fi
    PATH="$FAKE_BIN:$PATH"
}

# fakes/의 가짜 명령을 PATH 앞에 둔다. 인자: codex | git | date | awk | timeout
use_fake() {
    cp "$BATS_TEST_DIRNAME/fakes/$1" "$FAKE_BIN/$1"
    chmod +x "$FAKE_BIN/$1"
}

# 가짜 codex가 실행된 횟수
codex_calls() {
    cat "$FAKE_LOG/codex-calls" 2>/dev/null || echo 0
}

# 명령을 PATH에서 숨긴다. 그 명령이 있는 폴더를 PATH에서 빼고, 같은 폴더에 있던 기본 명령은
# 원래 경로로 넘기는 스크립트를 FAKE_BIN에 둔다. Linux에서는 jq와 기본 명령이 모두 /usr/bin에 있다.
# rm · chmod도 그 폴더에 있을 수 있으므로 PATH는 마지막에 바꾼다.
# true는 bash 내장 명령이지만 timeout이 실행하는 것은 PATH의 true다(lib.sh의 timeout_works). 그래서 경로는
# 내장 명령을 건너뛰는 type -P로 찾는다.
hide_cmd() {
    local cmd="$1" c p d new="" gone=":" dirs=()
    rm -f "$FAKE_BIN/$cmd"
    IFS=: read -ra dirs <<< "$PATH"
    for d in "${dirs[@]}"; do
        if [ "$d" != "$FAKE_BIN" ] && { [ -e "$d/$cmd" ] || [ -e "$d/$cmd.exe" ] || [ -e "$d/$cmd.cmd" ]; }; then
            gone="$gone$d:"
            continue
        fi
        new="${new:+$new:}$d"
    done
    for c in bash cat tr dirname basename cygpath git jq awk sed grep sort cut head tail wc \
             mktemp find touch rm mkdir cp mv ls date env sha1sum sha256sum timeout sleep true; do
        [ "$c" = "$cmd" ] && continue
        p="$(type -P "$c")" || continue
        [[ "$p" == /* && "$gone" == *":${p%/*}:"* ]] || continue
        printf '#!/bin/sh\nexec "%s" "$@"\n' "$p" > "$FAKE_BIN/$c"
        chmod +x "$FAKE_BIN/$c"
    done
    PATH="$new"
}

# 커밋 하나(app.js)가 있는 저장소를 만든다. 둘째 인자는 config.json 내용이고, 생략하면 {}다.
# none이면 설정 파일을 만들지 않는다.
make_repo() {
    local dir="$1" config="${2:-}"
    mkdir -p "$dir"
    git -C "$dir" init -q
    printf 'a\n' > "$dir/app.js"
    git -C "$dir" add app.js
    git -C "$dir" commit -qm init
    [ "$config" = none ] && return 0
    [ -n "$config" ] || config='{}'
    mkdir -p "$dir/.claude/cross-review"
    printf '%s\n' "$config" > "$dir/.claude/cross-review/config.json"
}

# REPO의 설정 파일 내용을 바꾼다.
set_config() {
    printf '%s\n' "$1" > "$REPO/.claude/cross-review/config.json"
}

# REPO 안에서 review.sh를 실행한다. 인자는 review.sh에 그대로 넘긴다.
review() {
    (cd "$REPO" && bash "$SCRIPTS/review.sh" "$@")
}

# --only에 넘길 목록 파일을 만들고 경로를 출력한다. 인자 하나가 한 줄이다.
only() {
    printf '%s\n' "$@" > "$BATS_TEST_TMPDIR/only.txt"
    printf '%s\n' "$BATS_TEST_TMPDIR/only.txt"
}

# 세션 기록(JSONL)을 새로 만든다. 인자로 받은 절대 경로를 이 세션이 Edit 도구로 고친 파일로 적는다.
write_transcript() {
    local f
    : > "$TRANSCRIPT"
    for f in "$@"; do
        jq -cn --arg p "$f" \
            '{type: "assistant", message: {content: [{type: "tool_use", name: "Edit", input: {file_path: $p}}]}}' >> "$TRANSCRIPT"
    done
}

# Claude의 응답 문단을 세션 기록에 더한다. 판정 표 행을 넣을 때 쓴다. 둘째 인자로 시각(timestamp)을 줄 수 있다.
add_reply() {
    jq -cn --arg t "$1" --arg ts "${2:-}" \
        '{type: "assistant", message: {content: [{type: "text", text: $t}]}} + (if $ts == "" then {} else {timestamp: $ts} end)' >> "$TRANSCRIPT"
}

# hook 입력 JSON. EXTRA_INPUT(JSON 객체)이 있으면 더한다.
hook_input() {
    local extra="${EXTRA_INPUT:-}"
    [ -n "$extra" ] || extra='{}'
    jq -cn --arg s "${SESSION:-s1}" --arg t "$(mixed "$TRANSCRIPT")" --arg c "$(mixed "$PROJECT")" --argjson x "$extra" \
        '{session_id: $s, transcript_path: $t, cwd: $c} + $x'
}

# hook을 실행한다. 인자: stop-hook | session-start. 둘째 인자로 입력 JSON을 줄 수 있다.
hook() {
    local input="${2:-}"
    [ -n "$input" ] || input="$(hook_input)"
    CLAUDE_PROJECT_DIR="$(mixed "$PROJECT")" bash "$SCRIPTS/$1.sh" <<< "$input"
}

# jq -r로 hook 출력(output)의 값을 꺼낸다. Windows의 jq는 줄바꿈을 CRLF로 내므로 CR을 지운다.
field() {
    jq -r "$1" <<< "$output" | tr -d '\r'
}

# hook 출력의 systemMessage
message() {
    field '.systemMessage // empty'
}

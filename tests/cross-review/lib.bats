#!/usr/bin/env bats
# lib.sh의 함수: jq 없이 만드는 알림 JSON, 세션 기록 읽기, 고친 파일을 저장소별로 나누기,
# 지난 판정 고르기, 설정 파일과 리뷰할 저장소 찾기.

setup() {
    load helpers
    common_setup
    . "$SCRIPTS/lib.sh"
}

# 세션 기록 한 줄: 도구 호출 하나
tool_line() {
    jq -cn --arg n "$1" --arg k "$2" --arg p "$3" \
        '{type: "assistant", message: {content: [{type: "tool_use", name: $n, input: {($k): $p}}]}}'
}

@test "system_message_raw는 jq 없이도 따옴표 · 역슬래시 · 줄바꿈을 이스케이프한 JSON을 낸다" {
    run -0 system_message_raw $'따옴표 " 역슬래시 \\ 줄\r\n바꿈'
    [ "$(field .systemMessage)" = $'따옴표 " 역슬래시 \\ 줄\n바꿈' ]
}

@test "missing_cmds는 PATH에서 찾지 못한 명령만 한 줄로 낸다" {
    run -0 missing_cmds bash no-such-cmd-1 git no-such-cmd-2
    [ "$output" = "no-such-cmd-1 · no-such-cmd-2" ]
    run -0 missing_cmds bash git
    [ -z "$output" ]
}

@test "missing_cmds는 timeout을 실행해 보고, 이름만 같은 다른 명령이면 없는 것으로 낸다" {
    run -0 missing_cmds timeout
    [ -z "$output" ]
    # Windows의 System32\timeout.exe처럼 PATH에서 먼저 잡혀도 "timeout <초> <명령>"으로 쓸 수 없는 경우
    use_fake timeout
    command -v timeout
    run -0 missing_cmds jq timeout no-such-cmd
    [ "$output" = "coreutils의 timeout · no-such-cmd" ]
}

@test "edited_paths는 편집 도구로 고친 파일만, 서브에이전트 기록까지 읽는다" {
    local t="$BATS_TEST_TMPDIR/session.jsonl"
    mkdir -p "$BATS_TEST_TMPDIR/session/subagents"
    {
        tool_line Edit file_path D:/w/a.js
        tool_line Read file_path D:/w/read.js
        tool_line Write file_path 'D:\w\b.js'
        tool_line NotebookEdit notebook_path D:/w/c.ipynb
        jq -cn '{type: "user", message: {content: [{type: "tool_use", name: "Edit", input: {file_path: "D:/w/user.js"}}]}}'
    } > "$t"
    tool_line Edit file_path D:/w/sub.js > "$BATS_TEST_TMPDIR/session/subagents/agent-1.jsonl"
    run -0 edited_paths "$t"
    [ "$output" = $'D:/w/a.js\nD:/w/b.js\nD:/w/c.ipynb\nD:/w/sub.js' ]
}

@test "map_to_repos는 경로를 가장 깊은 저장소로 나누고 대소문자를 가리지 않는다" {
    run -0 map_to_repos $'D:/w/a\nD:/w/a/nested' <<< $'d:/W/A/x.js\nD:/w/a/nested/y.js\nD:/w/b/z.js\nD:/w/ab/q.js\nD:/w/a/x.js'
    [ "$output" = $'D:/w/a\tx.js\nD:/w/a/nested\ty.js' ]
}

@test "prior_verdicts는 [반박] · [보류] 표 행만 오래된 순으로 고르고, 같은 행은 마지막 것만 남긴다" {
    TRANSCRIPT="$BATS_TEST_TMPDIR/session.jsonl"
    : > "$TRANSCRIPT"
    add_reply $'| 1 | a | [반박] 이유 |\n| 2 | b | [수용] 고친다 |'
    add_reply '| 3 | c | [보류] 나중에 |'
    add_reply '  | 1 | a | [반박] 이유 |  '
    add_reply '본문에 [반박]이라는 말만 있는 줄'
    jq -cn '{type: "user", message: {content: [{type: "text", text: "| 9 | z | [반박] 사용자 행 |"}]}}' >> "$TRANSCRIPT"
    run -0 prior_verdicts "$TRANSCRIPT"
    [ "$output" = $'| 3 | c | [보류] 나중에 |\n| 1 | a | [반박] 이유 |' ]
}

@test "prior_verdicts는 행 수 · 전체 바이트 · 행 길이 한도를 넘는 행을 뺀다" {
    TRANSCRIPT="$BATS_TEST_TMPDIR/session.jsonl"
    : > "$TRANSCRIPT"
    local long="| 3 | [반박] $(printf 'x%.0s' {1..60}) |"
    add_reply $'| 1 | [반박] a |\n| 2 | [반박] b |\n'"$long"
    PRIOR_MAX_ROW_BYTES=40 run -0 prior_verdicts "$TRANSCRIPT"
    [ "$output" = $'| 1 | [반박] a |\n| 2 | [반박] b |' ]
    PRIOR_MAX_ROW_BYTES=40 PRIOR_MAX_ROWS=1 run -0 prior_verdicts "$TRANSCRIPT"
    [ "$output" = '| 2 | [반박] b |' ]
    PRIOR_MAX_ROW_BYTES=40 PRIOR_MAX_BYTES=25 run -0 prior_verdicts "$TRANSCRIPT"
    [ "$output" = '| 2 | [반박] b |' ]
}

@test "session_transcript는 projects 아래 폴더에서 세션 기록을 찾고, 여럿이면 최근 것을 고른다" {
    export CLAUDE_CONFIG_DIR="$BATS_TEST_TMPDIR/claude"
    local p="$CLAUDE_CONFIG_DIR/projects"
    mkdir -p "$p/a" "$p/b/s-1/subagents"
    : > "$p/a/s-1.jsonl"
    : > "$p/b/s-1.jsonl"
    : > "$p/b/s-1/subagents/s-2.jsonl"
    touch -t 202601010000 "$p/a/s-1.jsonl"
    run -0 session_transcript s-1
    [ "$output" = "$p/b/s-1.jsonl" ]
    # 서브에이전트 기록, 빈 값, 경로를 벗어나려는 값은 찾지 않는다.
    run -1 session_transcript s-2
    run -1 session_transcript ''
    run -1 session_transcript '../a/s-1'
    # Windows 형식(역슬래시) 설정 폴더도 찾는다.
    if command -v cygpath >/dev/null 2>&1; then
        CLAUDE_CONFIG_DIR="$(cygpath -w "$CLAUDE_CONFIG_DIR")" run -0 session_transcript s-1
        [[ "$output" == */projects/b/s-1.jsonl ]]
    fi
    # CLAUDE_CONFIG_DIR이 없으면 ~/.claude 아래를 본다.
    mkdir -p "$BATS_TEST_TMPDIR/home/.claude/projects/c"
    : > "$BATS_TEST_TMPDIR/home/.claude/projects/c/s-3.jsonl"
    unset CLAUDE_CONFIG_DIR
    HOME="$BATS_TEST_TMPDIR/home" run -0 session_transcript s-3
    [ "$output" = "$BATS_TEST_TMPDIR/home/.claude/projects/c/s-3.jsonl" ]
}

@test "find_config는 하위 폴더에서 위로 올라가며 설정을 찾는다" {
    REPO="$BATS_TEST_TMPDIR/repo"
    make_repo "$REPO"
    mkdir -p "$REPO/src/deep"
    run -0 find_config "$REPO/src/deep"
    [[ "$output" == */repo/.claude/cross-review/config.json ]]
    rm -rf "$REPO/.claude"
    run -1 find_config "$REPO/src/deep"
}

@test "find_config는 worktree에 설정이 없으면 본 작업 트리에서, 있으면 worktree에서 찾는다" {
    REPO="$BATS_TEST_TMPDIR/repo"
    make_repo "$REPO"
    printf '.claude/\n' > "$REPO/.gitignore"
    git -C "$REPO" add .gitignore
    git -C "$REPO" commit -qm ignore
    git -C "$REPO" worktree add -q "$BATS_TEST_TMPDIR/wt" -b feature
    run -0 find_config "$BATS_TEST_TMPDIR/wt"
    [[ "$output" == */repo/.claude/cross-review/config.json ]]
    mkdir -p "$BATS_TEST_TMPDIR/wt/.claude/cross-review"
    printf '{}\n' > "$BATS_TEST_TMPDIR/wt/.claude/cross-review/config.json"
    run -0 find_config "$BATS_TEST_TMPDIR/wt"
    [[ "$output" == */wt/.claude/cross-review/config.json ]]
}

@test "candidate_repos는 세션 폴더가 저장소면 그 저장소, 아니면 바로 아래 저장소(repos가 있으면 그 목록)를 고른다" {
    local w="$BATS_TEST_TMPDIR/workspace"
    make_repo "$w/a" none
    make_repo "$w/b" none
    mkdir -p "$w/plain"
    CONFIG="$BATS_TEST_TMPDIR/config.json"
    printf '{}\n' > "$CONFIG"
    run -0 candidate_repos "$(mixed "$w")"
    [ "$output" = "$(mixed "$w")/a"$'\n'"$(mixed "$w")/b" ]
    printf '{"repos": ["b", "missing"]}\n' > "$CONFIG"
    run -0 candidate_repos "$(mixed "$w")"
    [ "$output" = "$(mixed "$w")/b" ]
    run -0 candidate_repos "$(mixed "$w/a")"
    [ "$output" = "$(top "$w/a")" ]
}

@test "repo_label은 세션 폴더 아래 저장소면 상대 경로, 아니면 폴더 이름이다" {
    [ "$(repo_label D:/w/apps/api D:/W)" = "apps/api" ]
    [ "$(repo_label D:/other/api D:/w)" = "api" ]
}

@test "repo_key는 폴더 이름의 특수 문자를 바꾸고 경로 해시를 붙인다" {
    [[ "$(repo_key 'D:/work/my app!')" =~ ^my_app_-[0-9a-f]{8}$ ]]
    [ "$(repo_key D:/a/api)" != "$(repo_key D:/b/api)" ]
}

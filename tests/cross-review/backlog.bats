#!/usr/bin/env bats
# /cross-review:backlog의 backlog.sh: [보류] 백로그 행 고르기, 정리한 범위 기록, 설정 · 세션 오류.

setup() {
    load helpers
    common_setup
    REPO="$BATS_TEST_TMPDIR/repo"
    make_repo "$REPO" '{"backlog": "docs/BACKLOG.md"}'
    export CLAUDE_CONFIG_DIR="$BATS_TEST_TMPDIR/claude"
    mkdir -p "$CLAUDE_CONFIG_DIR/projects/D--work"
    TRANSCRIPT="$CLAUDE_CONFIG_DIR/projects/D--work/s-1.jsonl"
    : > "$TRANSCRIPT"
}

# REPO 안에서 backlog.sh를 실행한다. 인자는 그대로 넘긴다.
backlog() {
    (cd "$REPO" && bash "$PLUGIN_DIR/skills/backlog/scripts/backlog.sh" "$@")
}

@test "칸이 [보류] 백로그로 시작하는 응답의 표 행만 고르고, 같은 행은 마지막 것만 남긴다" {
    add_reply $'| 1 | a | [보류] 백로그 이번 범위 밖 |\n| 2 | b | [보류] 일어날 가능성이 낮음 |\n| 3 | c | [반박] 백로그에 이미 있음 |\n| 4 | d | [보류] 효과가 작음. 백로그 후보 |\n[보류] 백로그 표 밖의 문장' \
        2026-12-10T01:00:00.000Z
    add_reply $'| 5 | e | [보류]백로그(결정 필요) |\n  | 1 | a | [보류] 백로그 이번 범위 밖 |  ' 2026-12-10T02:00:00.000Z
    jq -cn '{type: "user", timestamp: "2026-12-10T03:00:00.000Z",
             message: {content: [{type: "text", text: "| 9 | z | [보류] 백로그 사용자 행 |"}]}}' >> "$TRANSCRIPT"
    printf '{"type":"mode"}\n' >> "$TRANSCRIPT"
    run -0 backlog --session s-1
    [[ "${lines[0]}" == "BACKLOG "*/repo/docs/BACKLOG.md ]]
    [ "${lines[1]}" = "EXISTS no" ]
    # 시각이 없는 줄이 끝에 있어도 가장 늦은 시각을 고른다.
    [ "${lines[2]}" = "UNTIL 2026-12-10T03:00:00.000Z" ]
    [ "${lines[3]}" = "ROWS 2" ]
    [ "${lines[4]}" = "| 5 | e | [보류]백로그(결정 필요) |" ]
    [ "${lines[5]}" = "| 1 | a | [보류] 백로그 이번 범위 밖 |" ]
    [ "${#lines[@]}" -eq 6 ]
}

@test "--done으로 기록한 시각까지의 행은 다음 목록에 나오지 않고, 기록은 앞으로만 간다" {
    add_reply '| 1 | a | [보류] 백로그 이유 |' 2026-12-10T01:00:00.000Z
    run -0 backlog --session s-1
    [ "${lines[3]}" = "ROWS 1" ]
    run -0 backlog --session s-1 --done 2026-12-10T01:00:00.000Z
    [ "$output" = "DONE 2026-12-10T01:00:00.000Z" ]
    run -0 backlog --session s-1
    [ "${lines[3]}" = "ROWS 0" ]
    add_reply '| 2 | b | [보류] 백로그 새 이유 |' 2026-12-10T02:00:00.000Z
    run -0 backlog --session s-1
    [ "${lines[3]}" = "ROWS 1" ]
    [ "${lines[4]}" = "| 2 | b | [보류] 백로그 새 이유 |" ]
    run -0 backlog --session s-1 --done 2026-12-10T00:00:00Z
    [ "$output" = "DONE 2026-12-10T01:00:00.000Z" ]
}

@test "정리 기록은 결과 폴더의 .backlog에 남기고, 결과 폴더가 저장소 안이면 git이 무시하게 한다" {
    run -0 backlog --session s-1 --done 2026-12-10T01:00:00.000Z
    [ "$(cat "$REPO/.claude/cross-reviews/.backlog/s-1")" = "2026-12-10T01:00:00.000Z" ]
    [ "$(cat "$REPO/.claude/cross-reviews/.gitignore")" = "*" ]
    run -0 git -C "$REPO" status --porcelain --untracked-files=all
    [[ "$output" != *cross-reviews* ]]
}

@test "backlog 경로가 절대 경로면 그대로 쓰고, 파일이 있으면 EXISTS yes를 낸다" {
    local f
    f="$(mixed "$BATS_TEST_TMPDIR")/shared/BACKLOG.md"
    mkdir -p "${f%/*}"
    printf '# 백로그\n' > "$f"
    set_config "{\"backlog\": \"$f\"}"
    run -0 backlog --session s-1
    [ "${lines[0]}" = "BACKLOG $f" ]
    [ "${lines[1]}" = "EXISTS yes" ]
    [ "${lines[3]}" = "ROWS 0" ]
}

@test "backlog 키가 없으면 세션 기록을 읽지 않고 NO_BACKLOG_KEY만 낸다" {
    set_config '{}'
    run -0 backlog --session none
    [ "$output" = "NO_BACKLOG_KEY" ]
}

@test "세션 ID, --done 시각, 세션 기록, 설정 파일에 문제가 있으면 이유를 적고 2로 끝난다" {
    run -2 backlog --session ''
    [ "$output" = "세션 ID가 비었거나 형식이 맞지 않는다: (빈 값)" ]
    run -2 backlog --session '../D--work/s-1'
    [[ "$output" == "세션 ID가 비었거나 형식이 맞지 않는다: "* ]]
    run -2 backlog --session s-1 --done yesterday
    [ "$output" = "--done 시각의 형식이 맞지 않는다: yesterday" ]
    run -2 backlog --session none
    [ "$output" = "세션 기록을 찾지 못했다(세션 ID: none)" ]
    set_config '{"backlog": ""}'
    run -2 backlog --session s-1
    [[ "$output" == "설정 파일의 값이 잘못됐다("* ]]
    rm "$REPO/.claude/cross-review/config.json"
    run -2 backlog --session s-1
    [ "$output" = "설정 파일이 없다: .claude/cross-review/config.json" ]
}

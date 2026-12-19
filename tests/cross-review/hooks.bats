#!/usr/bin/env bats
# Stop hook과 SessionStart hook. 알림 형식, 같은 변경분 건너뛰기, 지난 성공 리뷰 뒤에 바뀐 부분만 보내기, 실패 재시도, 시간 부족 미루기,
# 세션 기록으로 고친 파일 거르기, 지난 판정 전달, base=session, worktree 설정 탐색을 확인한다.
# codex는 fakes/codex로 바꿔 실행한다.

setup() {
    load helpers
    common_setup
    use_fake codex
    REPO="$BATS_TEST_TMPDIR/repo"
    PROJECT="$REPO"
    TRANSCRIPT="$BATS_TEST_TMPDIR/transcript.jsonl"
    SESSION=s1
    make_repo "$REPO"
    printf 'b\n' >> "$REPO/app.js"
    write_transcript "$(top "$REPO")/app.js"
}

# 이 세션에 기록한 code scope 상태(변경분 해시). 없으면 빈 값이다.
code_state() {
    cat "$CLAUDE_PLUGIN_DATA/state/$SESSION"/*.code 2>/dev/null
}

@test "설정이 없는 프로젝트에서는 아무것도 출력하지 않는다" {
    rm -rf "$REPO/.claude"
    run -0 --separate-stderr hook stop-hook
    [ -z "$output" ]
    run -0 --separate-stderr hook session-start
    [ -z "$output" ]
    [ "$(codex_calls)" -eq 0 ]
}

@test "결과를 분류하느라 이어진 턴(stop_hook_active)이면 다시 점검하지 않는다" {
    EXTRA_INPUT='{"stop_hook_active": true}'
    run -0 --separate-stderr hook stop-hook
    [ -z "$output" ]
    [ "$(codex_calls)" -eq 0 ]
}

@test "지적이 없으면 턴을 잇지 않고 알림 첫 줄에 결과를 쓴다" {
    export FAKE_CODEX=none
    run -0 --separate-stderr hook stop-hook
    [ "$(message)" = "교차 리뷰: 지적 없음(repo code)" ]
    jq -e 'has("decision") | not' <<< "$output"
}

@test "지적이 있으면 결과 파일을 Claude에 넘긴다" {
    run -0 --separate-stderr hook stop-hook
    [ "$(field .decision)" = block ]
    jq -e 'has("systemMessage") | not' <<< "$output"
    local path
    path="$(field .reason | sed -n 's/^- repo code: //p')"
    [[ "$path" == *.md ]]
    [ "$(cat "$path")" = "| 1 | app.js:1 | 테스트 지적 |" ]
}

@test "같은 변경분은 다시 리뷰하지 않고, 변경분이 바뀌면 다시 리뷰한다" {
    run -0 --separate-stderr hook stop-hook
    run -0 --separate-stderr hook stop-hook
    [ -z "$output" ]
    [ "$(codex_calls)" -eq 1 ]
    printf 'c\n' >> "$REPO/app.js"
    run -0 --separate-stderr hook stop-hook
    [ "$(field .decision)" = block ]
    [ "$(codex_calls)" -eq 2 ]
}

@test "두 번째 리뷰부터는 지난 성공 리뷰 뒤에 바뀐 부분만 보낸다" {
    export FAKE_CODEX=none
    printf 'x\n' > "$REPO/새 파일.js"
    write_transcript "$(top "$REPO")/app.js" "$(top "$REPO")/새 파일.js"
    run -0 --separate-stderr hook stop-hook
    grep -qx '+b' "$FAKE_LOG/codex-stdin"
    grep -qx '+x' "$FAKE_LOG/codex-stdin"
    run -1 grep -qx '## 이번 diff의 범위' "$FAKE_LOG/codex-stdin"

    # 지적이 없어 주석만 고친 응답: 고친 파일의 고친 줄만 보낸다.
    printf '// c\n' >> "$REPO/새 파일.js"
    run -0 --separate-stderr hook stop-hook
    [ "$(message)" = "교차 리뷰: 지적 없음(repo code)" ]
    [ "$(codex_calls)" -eq 2 ]
    grep -qx '## 이번 diff의 범위' "$FAKE_LOG/codex-stdin"
    grep -qx '+// c' "$FAKE_LOG/codex-stdin"
    run -1 grep -E '^\+(b|x)$|app\.js' "$FAKE_LOG/codex-stdin"
}

@test "리뷰가 실패하면 기준을 그대로 두어, 다음 리뷰가 지난 성공 리뷰 뒤의 변경을 모두 보낸다" {
    export FAKE_CODEX=none
    run -0 --separate-stderr hook stop-hook
    printf 'c\n' >> "$REPO/app.js"
    export FAKE_CODEX=fail
    run -0 --separate-stderr hook stop-hook
    run -0 --separate-stderr hook stop-hook
    [[ "$(message)" == *"- repo code: 리뷰가 다시 실패했다("* ]]

    printf 'd\n' >> "$REPO/app.js"
    export FAKE_CODEX=none
    run -0 --separate-stderr hook stop-hook
    [ "$(codex_calls)" -eq 4 ]
    grep -qx '+c' "$FAKE_LOG/codex-stdin"
    grep -qx '+d' "$FAKE_LOG/codex-stdin"
    run -1 grep -qx '+b' "$FAKE_LOG/codex-stdin"
}

@test "리뷰한 내용을 커밋만 했으면 다시 리뷰하지 않는다" {
    export FAKE_CODEX=none
    printf 'x\n' > "$REPO/lib.js"
    write_transcript "$(top "$REPO")/app.js" "$(top "$REPO")/lib.js"
    run -0 --separate-stderr hook stop-hook
    # 리뷰한 두 파일 가운데 하나만 커밋하면 base 대비 diff의 해시는 바뀌지만, 리뷰하지 않은 내용은 없다.
    git -C "$REPO" commit -qm app app.js
    run -0 --separate-stderr hook stop-hook
    [ -z "$output" ]
    [ "$(codex_calls)" -eq 1 ]

    printf 'y\n' >> "$REPO/lib.js"
    run -0 --separate-stderr hook stop-hook
    [ "$(codex_calls)" -eq 2 ]
    grep -qx '+y' "$FAKE_LOG/codex-stdin"
    run -1 grep -E '^\+(b|x)$' "$FAKE_LOG/codex-stdin"
}

@test "지난 리뷰 뒤에 기준 커밋에서 내용이 바뀐 파일은 남은 diff 전체를 다시 리뷰한다" {
    export FAKE_CODEX=none
    printf 'c\n' >> "$REPO/app.js"
    run -0 --separate-stderr hook stop-hook
    # 리뷰한 변경 가운데 b만 커밋한다. 그때 리뷰한 내용을 지금 base에 맞출 수 없으므로 남은 c를 다시 보낸다.
    cp "$REPO/app.js" "$BATS_TEST_TMPDIR/app.js"
    printf 'a\nb\n' > "$REPO/app.js"
    git -C "$REPO" commit -qam part
    cp "$BATS_TEST_TMPDIR/app.js" "$REPO/app.js"
    run -0 --separate-stderr hook stop-hook
    [ "$(codex_calls)" -eq 2 ]
    grep -qx '+c' "$FAKE_LOG/codex-stdin"
    run -1 grep -qx '+b' "$FAKE_LOG/codex-stdin"
}

@test "지난 리뷰 기록을 읽지 못하면 diff 전체를 보낸다" {
    export FAKE_CODEX=none
    run -0 --separate-stderr hook stop-hook
    rm -rf "$CLAUDE_PLUGIN_DATA/state/$SESSION"/*.code.snap/objects
    printf 'c\n' >> "$REPO/app.js"
    run -0 --separate-stderr hook stop-hook
    [ "$(codex_calls)" -eq 2 ]
    grep -qx '+b' "$FAKE_LOG/codex-stdin"
    grep -qx '+c' "$FAKE_LOG/codex-stdin"
    run -1 grep -qx '## 이번 diff의 범위' "$FAKE_LOG/codex-stdin"
}

@test "worktree에서도 지난 성공 리뷰 뒤에 바뀐 부분만 보낸다" {
    export FAKE_CODEX=none
    git -C "$REPO" worktree add -q "$BATS_TEST_TMPDIR/wt" -b feature
    PROJECT="$BATS_TEST_TMPDIR/wt"
    printf 'w\n' >> "$PROJECT/app.js"
    write_transcript "$(top "$PROJECT")/app.js"
    run -0 --separate-stderr hook stop-hook
    printf 'v\n' >> "$PROJECT/app.js"
    run -0 --separate-stderr hook stop-hook
    [ "$(codex_calls)" -eq 2 ]
    grep -qx '+v' "$FAKE_LOG/codex-stdin"
    run -1 grep -qx '+w' "$FAKE_LOG/codex-stdin"
}

@test "수동 리뷰는 자동 리뷰의 기준과 상관없이 diff 전체를 보낸다" {
    export FAKE_CODEX=none
    run -0 --separate-stderr hook stop-hook
    printf 'c\n' >> "$REPO/app.js"
    run -0 review
    grep -qx '+b' "$FAKE_LOG/codex-stdin"
    grep -qx '+c' "$FAKE_LOG/codex-stdin"
    run -1 grep -qx '## 이번 diff의 범위' "$FAKE_LOG/codex-stdin"

    # 수동 리뷰는 자동 리뷰의 기준을 바꾸지 않는다.
    run -0 --separate-stderr hook stop-hook
    grep -qx '+c' "$FAKE_LOG/codex-stdin"
    run -1 grep -qx '+b' "$FAKE_LOG/codex-stdin"
}

@test "자동 리뷰는 사용자의 index와 저장소의 object를 바꾸지 않는다" {
    export FAKE_CODEX=none
    printf 'n\n' > "$REPO/new.js"
    write_transcript "$(top "$REPO")/app.js" "$(top "$REPO")/new.js"
    git -C "$REPO" add app.js
    printf 'c\n' >> "$REPO/app.js"
    local index objects
    index="$(git -C "$REPO" ls-files -s)"
    objects="$(cd "$REPO/.git/objects" && find . -type f | LC_ALL=C sort)"
    run -0 --separate-stderr hook stop-hook
    printf 'd\n' >> "$REPO/new.js"
    run -0 --separate-stderr hook stop-hook
    [ "$(codex_calls)" -eq 2 ]
    grep -qx '+d' "$FAKE_LOG/codex-stdin"
    [ "$(git -C "$REPO" ls-files -s)" = "$index" ]
    [ "$(cd "$REPO/.git/objects" && find . -type f | LC_ALL=C sort)" = "$objects" ]
}

@test "docs scope도 지난 성공 검사 뒤에 추가된 줄만 검사한다" {
    set_config '{"stopScopes": ["docs"], "forbidden": [{"label": "내부 주소", "pattern": "internal[.]example"}]}'
    printf 'host internal.example\n' > "$REPO/README.md"
    write_transcript "$(top "$REPO")/README.md"
    run -0 --separate-stderr hook stop-hook
    [ "$(field .decision)" = block ]

    printf 'more\n' >> "$REPO/README.md"
    run -0 --separate-stderr hook stop-hook
    [ "$(message)" = "교차 리뷰: 지적 없음(repo docs)" ]
}

@test "리뷰가 실패하면 다음 Stop에서 한 번 더 시도하고, 또 실패하면 알린 뒤 멈춘다" {
    export FAKE_CODEX=fail
    run -0 --separate-stderr hook stop-hook
    [ "$(message | head -n 1)" = "교차 리뷰: 실패 1" ]
    [[ "$(message)" == *"- repo code: 리뷰가 실패해 다음 응답이 끝날 때 한 번 더 시도한다(같은 이름의 .err 참고: "* ]]
    run -0 --separate-stderr hook stop-hook
    [[ "$(message)" == *"- repo code: 리뷰가 다시 실패했다("* ]]
    run -0 --separate-stderr hook stop-hook
    [ -z "$output" ]
    [ "$(codex_calls)" -eq 2 ]
}

@test "변경분을 계산하지 못하면 알리고 해시를 기록하지 않아 다음 Stop에서 리뷰한다" {
    use_fake git
    export FAKE_GIT_FAIL=diff
    run -0 --separate-stderr hook stop-hook
    [ "$(message)" = "교차 리뷰: 실패 1
- repo code: 변경분을 계산하지 못해 리뷰하지 않았다(변경된 파일 목록을 만들지 못했다: fatal: simulated diff failure)" ]
    [ -z "$(code_state)" ]
    [ "$(codex_calls)" -eq 0 ]

    unset FAKE_GIT_FAIL
    run -0 --separate-stderr hook stop-hook
    [ "$(field .decision)" = block ]
}

@test "scope가 여럿이면 한 scope의 변경분을 계산하지 못해도 나머지 scope는 점검한다" {
    set_config '{"stopScopes": ["code", "docs"]}'
    printf '# r\n' > "$REPO/README.md"
    git -C "$REPO" add README.md
    git -C "$REPO" commit -qm readme
    printf '# r2\n' >> "$REPO/README.md"
    printf 'n\n' > "$REPO/new.js"
    write_transcript "$(top "$REPO")/app.js" "$(top "$REPO")/new.js" "$(top "$REPO")/README.md"
    use_fake git
    # 새 파일(new.js)이 있는 code scope만 실패한다.
    export FAKE_GIT_FAIL=no-index
    run -0 --separate-stderr hook stop-hook
    [ "$(message)" = "교차 리뷰: 실패 1 · 지적 없음 1
- repo code: 변경분을 계산하지 못해 리뷰하지 않았다(새 파일의 diff를 만들지 못했다(new.js): error: Could not access 'new.js')
- repo docs: 지적 없음" ]
    [ -z "$(code_state)" ]
    [ "$(codex_calls)" -eq 0 ]
}

@test "codex가 PATH에 없으면 알리고, 설치한 뒤 다음 Stop에서 리뷰한다" {
    hide_cmd codex
    run -0 --separate-stderr hook stop-hook
    [[ "$(message)" == *"- repo code: 필요한 도구가 PATH에 없어 리뷰하지 않았다(codex). 설치한 뒤 "* ]]
    [ -z "$(code_state)" ]

    use_fake codex
    run -0 --separate-stderr hook stop-hook
    [ "$(field .decision)" = block ]
}

@test "timeout을 쓸 수 없으면 리뷰하지 않고 알리고, 고친 뒤 다음 Stop에서 리뷰한다" {
    # Windows의 System32\timeout.exe처럼 이름만 같은 명령이 PATH에서 먼저 잡힌 경우
    use_fake timeout
    run -0 --separate-stderr hook session-start
    [[ "$(message)" == "교차 리뷰: 필요한 도구가 PATH에 없다(coreutils의 timeout). 설치한 뒤 "* ]]
    run -0 --separate-stderr hook stop-hook
    [[ "$(message)" == *"- repo code: 필요한 도구가 PATH에 없어 리뷰하지 않았다(coreutils의 timeout). 설치한 뒤 "* ]]
    [ -z "$(code_state)" ]
    [ "$(codex_calls)" -eq 0 ]

    rm "$FAKE_BIN/timeout"
    run -0 --separate-stderr hook stop-hook
    [ "$(field .decision)" = block ]
}

@test "docs scope만 리뷰할 때는 timeout과 codex가 없어도 검사한다" {
    set_config '{"stopScopes": ["docs"]}'
    printf 'note\n' > "$REPO/README.md"
    write_transcript "$(top "$REPO")/README.md"
    use_fake timeout
    hide_cmd codex
    run -0 --separate-stderr hook stop-hook
    [ "$(message)" = "교차 리뷰: 지적 없음(repo docs)" ]
}

@test "남은 시간이 부족하면 다음 Stop으로 미룬다" {
    export CROSS_REVIEW_BUDGET=0
    run -0 --separate-stderr hook stop-hook
    [ "$(message)" = "교차 리뷰: 미룸 1
- repo code: 시간이 부족해 다음 응답이 끝날 때 리뷰한다" ]
    [ "$(codex_calls)" -eq 0 ]

    unset CROSS_REVIEW_BUDGET
    run -0 --separate-stderr hook stop-hook
    [ "$(field .decision)" = block ]
}

@test "이 세션이 편집 도구로 고치지 않은 파일은 리뷰하지 않는다" {
    printf 'o\n' > "$REPO/other.js"
    git -C "$REPO" add other.js
    git -C "$REPO" commit -qm other
    printf 'o2\n' >> "$REPO/other.js"
    printf 'n\n' > "$REPO/new.js"
    # Read는 file_path를 받아도 고친 파일이 아니다.
    jq -cn --arg p "$(top "$REPO")/other.js" \
        '{type: "assistant", message: {content: [{type: "tool_use", name: "Read", input: {file_path: $p}}]}}' >> "$TRANSCRIPT"
    run -0 --separate-stderr hook stop-hook
    grep -q '^+++ b/app.js' "$FAKE_LOG/codex-stdin"
    run -1 grep -E 'other\.js|new\.js' "$FAKE_LOG/codex-stdin"
}

@test "이 세션에서 [반박] · [보류]로 판정한 지적을 리뷰 프롬프트에 붙인다" {
    add_reply $'판정 결과\n| 1 | app.js:1 | [반박] 의도한 동작이다 |\n| 2 | app.js:2 | [수용] 고친다 |'
    run -0 --separate-stderr hook stop-hook
    grep -qx '## 이 세션에서 이미 판정한 지적' "$FAKE_LOG/codex-stdin"
    grep -qxF '| 1 | app.js:1 | [반박] 의도한 동작이다 |' "$FAKE_LOG/codex-stdin"
    run -1 grep -F '[수용]' "$FAKE_LOG/codex-stdin"
}

@test "필요한 도구가 PATH에 없으면 실행하지 않고 알린다" {
    local input
    input="$(hook_input)"
    export CLAUDE_PROJECT_DIR
    CLAUDE_PROJECT_DIR="$(mixed "$PROJECT")"
    hide_cmd jq
    # jq가 없으므로 출력을 문자열로 확인한다.
    run -0 --separate-stderr bash "$SCRIPTS/stop-hook.sh" <<< "$input"
    [[ "$output" == '{"systemMessage":"교차 리뷰: 필요한 도구가 PATH에 없어 실행하지 않았다(jq). '* ]]
    run -0 --separate-stderr bash "$SCRIPTS/session-start.sh" <<< "$input"
    [[ "$output" == '{"systemMessage":"교차 리뷰: 필요한 도구가 PATH에 없다(jq). '* ]]
}

@test "설정 파일이 잘못됐으면 리뷰하지 않고 키와 지금 값을 알린다" {
    set_config '{"base": "sesion"}'
    run -0 --separate-stderr hook stop-hook
    [ "${#lines[@]}" -eq 1 ]
    [ "$(message | sed -n 1p)" = "교차 리뷰: 설정 파일 문제로 리뷰하지 않았다" ]
    [[ "$(message | sed -n 2p)" == "설정 파일의 값이 잘못됐다("*"/.claude/cross-review/config.json)" ]]
    [ "$(message | sed -n 3p)" = '- base: "head"나 "session"이어야 한다(지금 값: "sesion")' ]
    [ "$(codex_calls)" -eq 0 ]

    run -0 --separate-stderr hook session-start
    [ "$(message | sed -n 1p)" = "교차 리뷰: 설정 파일 문제로 고칠 때까지 리뷰하지 않는다" ]
}

@test "SessionStart는 알릴 것이 둘이어도 JSON 한 줄만 낸다" {
    set_config '{"base": "sesion"}'
    hide_cmd codex
    run -0 --separate-stderr hook session-start
    [ "${#lines[@]}" -eq 1 ]
    [[ "$(message | sed -n 1p)" == "교차 리뷰: 필요한 도구가 PATH에 없다(codex). "* ]]
    [ "$(message | sed -n 2p)" = "교차 리뷰: 설정 파일 문제로 고칠 때까지 리뷰하지 않는다" ]
}

@test "base가 session이면 세션을 시작한 커밋과 비교해 세션 중 커밋도 리뷰한다" {
    set_config '{"base": "session"}'
    local start
    start="$(git -C "$REPO" rev-parse HEAD)"
    run -0 --separate-stderr hook session-start
    [ -z "$output" ]
    git -C "$REPO" commit -qam "세션 중 커밋"
    # 이어 하기 · 압축으로 다시 실행돼도 처음 기록을 유지한다.
    run -0 --separate-stderr hook session-start

    export CROSS_REVIEW_DRY_RUN=1
    run -0 --separate-stderr hook stop-hook
    [ "${lines[1]}" = "[repo] base=$start" ]
    [[ "${lines[3]}" =~ ^\ \ code\ [0-9a-f]{64}$ ]]

    # 브랜치를 바꿔 시작 커밋이 조상이 아니면 HEAD와 비교한다.
    git -C "$REPO" checkout -q --orphan other
    git -C "$REPO" commit -qm orphan
    run -0 --separate-stderr hook stop-hook
    [ "${lines[1]}" = "[repo] base=HEAD" ]
}

@test "첫 커밋 전 저장소에서 스테이징한 파일도 리뷰 대상에 넣는다" {
    REPO="$BATS_TEST_TMPDIR/unborn"
    PROJECT="$REPO"
    mkdir -p "$REPO/.claude/cross-review"
    git -C "$REPO" init -q
    printf '{}\n' > "$REPO/.claude/cross-review/config.json"
    printf 's\n' > "$REPO/staged.js"
    git -C "$REPO" add staged.js
    write_transcript "$(top "$REPO")/staged.js"
    export CROSS_REVIEW_DRY_RUN=1
    run -0 --separate-stderr hook stop-hook
    [ "${lines[2]}" = "  file staged.js" ]
    [[ "${lines[3]}" =~ ^\ \ code\ [0-9a-f]{64}$ ]]
}

@test "세션 폴더가 저장소 밖이면 바로 아래 저장소 가운데 repos에 적은 것만 리뷰한다" {
    PROJECT="$BATS_TEST_TMPDIR/workspace"
    mkdir -p "$PROJECT/.claude/cross-review"
    printf '{"repos": ["a", "c"]}\n' > "$PROJECT/.claude/cross-review/config.json"
    local r
    for r in a b c; do
        make_repo "$PROJECT/$r" none
        printf 'b\n' >> "$PROJECT/$r/app.js"
    done
    # 세션 폴더가 저장소 밖이면 hook은 세션 폴더 경로에 저장소 이름을 붙여 고친 파일을 나눈다.
    write_transcript "$(mixed "$PROJECT")/a/app.js" "$(mixed "$PROJECT")/b/app.js"
    export CROSS_REVIEW_DRY_RUN=1
    run -0 --separate-stderr hook stop-hook
    [ "${lines[1]}" = "[a] base=HEAD" ]
    [[ "$output" != *"[b]"* ]]
    [[ "$output" != *"[c]"* ]]
}

@test "worktree에서는 .gitignore로 빠진 설정을 본 작업 트리에서 찾는다" {
    printf '.claude/\n' > "$REPO/.gitignore"
    git -C "$REPO" add .gitignore
    git -C "$REPO" commit -qm ignore
    git -C "$REPO" worktree add -q "$BATS_TEST_TMPDIR/wt" -b feature
    PROJECT="$BATS_TEST_TMPDIR/wt"
    [ ! -e "$PROJECT/.claude" ]
    printf 'w\n' >> "$PROJECT/app.js"
    write_transcript "$(top "$PROJECT")/app.js"
    export CROSS_REVIEW_DRY_RUN=1
    run -0 --separate-stderr hook stop-hook
    [ "${lines[1]}" = "[wt] base=HEAD" ]
    [ "${lines[2]}" = "  file app.js" ]
    [[ "${lines[3]}" =~ ^\ \ code\ [0-9a-f]{64}$ ]]
}

@test "2주 넘게 갱신되지 않은 세션 상태는 지우고, 이어 하는 세션의 상태는 남긴다" {
    local state="$CLAUDE_PLUGIN_DATA/state"
    mkdir -p "$state/old" "$state/$SESSION"
    # 2주보다 오래된 시각으로 바꾼다. touch -d는 GNU에만 있어 macOS에서도 받는 -t 형식을 쓴다.
    touch -t 202001010000 "$state/old" "$state/$SESSION"
    export FAKE_CODEX=none
    run -0 --separate-stderr hook stop-hook
    [ ! -e "$state/old" ]
    [ -d "$state/$SESSION" ]
}

@test "확인용 실행(CROSS_REVIEW_DRY_RUN)은 Codex를 부르지 않고 상태를 남기지 않는다" {
    add_reply '| 1 | app.js:1 | [보류] 다음 PR에서 고친다 |'
    export CROSS_REVIEW_DRY_RUN=1
    run -0 --separate-stderr hook stop-hook
    [ "${lines[0]}" = "지난 판정 1행" ]
    [ "${lines[1]}" = "[repo] base=HEAD" ]
    [ "${lines[2]}" = "  file app.js" ]
    [[ "${lines[3]}" =~ ^\ \ code\ [0-9a-f]{64}$ ]]
    [ "$(codex_calls)" -eq 0 ]
    [ ! -e "$CLAUDE_PLUGIN_DATA/state/$SESSION" ]
}

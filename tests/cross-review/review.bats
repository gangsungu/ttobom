#!/usr/bin/env bats
# review.sh의 리뷰 실행: Codex 호출 인자, 실패 · 시간 초과 처리, 결과 파일, 프롬프트 조립, docs scope 검사.
# codex는 fakes/codex로 바꿔 실행한다.

setup() {
    load helpers
    common_setup
    use_fake codex
    REPO="$BATS_TEST_TMPDIR/repo"
    make_repo "$REPO"
    CFG_DIR="$REPO/.claude/cross-review"
    printf 'b\n' >> "$REPO/app.js"
}

# 마지막 출력 줄에서 결과 파일 경로를 꺼낸다(FAILED 접두어는 뗀다).
result_path() {
    local last="${lines[${#lines[@]}-1]}"
    printf '%s\n' "${last#FAILED }"
}

@test "읽기 전용 샌드박스와 승인 정책 never로 codex를 실행하고, 리뷰 근거 diff를 남긴다" {
    set_config '{"codexArgs": ["-m", "test-model"]}'
    run -0 review
    local out
    out="$(result_path)"
    [[ "$out" == */.claude/cross-reviews/*/*/*.md ]]
    [ "$(cat "$out")" = "| 1 | app.js:1 | 테스트 지적 |" ]
    grep -qx '+b' "${out%.md}.diff"
    [ "$(cat "$FAKE_LOG/codex-args")" = "$(printf '%s\n' exec -s read-only -c 'approval_policy="never"' -m test-model -)" ]
    grep -qx -- '--- DIFF ---' "$FAKE_LOG/codex-stdin"
}

@test "결과 폴더가 작업 트리 안에 있으면 git이 무시하게 한다" {
    run -0 review
    [ "$(cat "$REPO/.claude/cross-reviews/.gitignore")" = "*" ]
    git -C "$REPO" check-ignore -q "$(result_path)"
}

@test "codex가 실패하거나 결과가 비면 FAILED와 결과 파일 경로를 낸다" {
    export FAKE_CODEX=fail
    run -0 review
    [[ "${lines[${#lines[@]}-1]}" == "FAILED "*.md ]]
    local out
    out="$(result_path)"
    grep -q 'simulated codex failure' "${out%.md}.err"

    export FAKE_CODEX=empty
    run -0 review
    [[ "${lines[${#lines[@]}-1]}" == "FAILED "*.md ]]
}

@test "codex나 timeout을 쓸 수 없으면 codex를 실행하지 않고 FAILED와 이유를 낸다" {
    local out
    use_fake timeout
    run -0 review
    [[ "${lines[${#lines[@]}-1]}" == "FAILED "*.md ]]
    out="$(result_path)"
    grep -q '^필요한 도구가 PATH에 없어 실행하지 않았다(coreutils의 timeout)\. ' "${out%.md}.err"
    [ "$(codex_calls)" -eq 0 ]

    rm "$FAKE_BIN/timeout"
    hide_cmd codex
    run -0 review
    out="$(result_path)"
    grep -q '^필요한 도구가 PATH에 없어 실행하지 않았다(codex)\. ' "${out%.md}.err"
}

@test "시간 제한을 넘기면 codex를 중단하고 FAILED를 낸다" {
    export FAKE_CODEX=sleep
    SECONDS=0
    run -0 review --timeout 1
    [ "$SECONDS" -lt 8 ]
    [[ "${lines[${#lines[@]}-1]}" == "FAILED "* ]]
    local out
    out="$(result_path)"
    grep -q 'codex exec가 1초 안에 끝나지 않아 중단했다' "${out%.md}.err"
}

@test "샌드박스나 승인 정책을 바꾸는 codexArgs가 있으면 codex를 실행하지 않는다" {
    local a out
    for a in '"-s", "workspace-write"' '"-sworkspace-write"' '"--sandbox=danger-full-access"' '"--full-auto"' \
             '"--yolo"' '"--dangerously-bypass-approvals-and-sandbox"' '"--approve-for-me"'; do
        set_config "{\"codexArgs\": [$a]}"
        run -0 review
        [[ "${lines[${#lines[@]}-1]}" == "FAILED "* ]]
        out="$(result_path)"
        grep -q '샌드박스를 바꾸는 인자' "${out%.md}.err"
    done
    set_config '{"codexArgs": ["-c", "approval_policy=\"on-request\""]}'
    run -0 review
    out="$(result_path)"
    grep -q '승인 정책을 바꾸는 인자' "${out%.md}.err"
    [ "$(codex_calls)" -eq 0 ]
}

@test "같은 초에 시작한 리뷰는 결과를 덮어쓰지 않고, scope를 이름에 붙인다" {
    use_fake date
    run -0 review
    local first
    first="$(result_path)"
    [[ "$first" == */2026-12/08/120000.md ]]
    run -0 review
    [[ "$(result_path)" == */2026-12/08/120000-2.md ]]
    [ -f "$(dirname "$first")/120000-2.diff" ]
    [ "$(cat "$first")" = "| 1 | app.js:1 | 테스트 지적 |" ]

    mkdir -p "$REPO/docs/design"
    printf '# d\n' > "$REPO/docs/design/api.md"
    run -0 review --scope design
    [[ "$(result_path)" == */2026-12/08/120000-design.md ]]
}

@test "기본 프롬프트의 {{PROJECT_CONTEXT}} 줄을 context.md와 context-<scope>.md로 채운다" {
    printf '공통 규칙 A\n' > "$CFG_DIR/context.md"
    printf '코드 규칙 B\n' > "$CFG_DIR/context-code.md"
    run -0 review --print-prompt
    [[ "$output" == *"공통 규칙 A"*"코드 규칙 B"* ]]
    [[ "$output" != *"{{PROJECT_CONTEXT}}"* ]]
}

@test "기본 프롬프트 파일이 CRLF여도 context.md를 넣는다" {
    local copy="$BATS_TEST_TMPDIR/plugin"
    mkdir -p "$copy"
    cp -R "$PLUGIN_DIR/skills" "$copy/"
    # sed -i는 GNU와 macOS(BSD)의 문법이 달라 awk로 CRLF 파일을 만든다.
    local prompt="$copy/skills/review/prompts/code.md"
    awk '{ printf "%s\r\n", $0 }' "$prompt" > "$prompt.crlf" && mv "$prompt.crlf" "$prompt"
    # Git Bash의 grep은 줄 끝의 CR을 떼고 비교하므로 CR 바이트 수로 확인한다.
    [ "$(tr -cd '\r' < "$prompt" | wc -c)" -gt 0 ]
    printf '공통 규칙 A\n' > "$CFG_DIR/context.md"
    run -0 bash -c 'cd "$1" && bash "$2" --print-prompt' _ "$REPO" "$copy/skills/review/scripts/review.sh"
    [[ "$output" == *"공통 규칙 A"* ]]
    [[ "$output" != *"{{PROJECT_CONTEXT}}"* ]]
}

@test "prompt-<scope>.md가 있으면 그대로 쓰고, 지난 판정을 뒤에 붙인다" {
    printf '프로젝트 프롬프트\n' > "$CFG_DIR/prompt-code.md"
    printf '| 1 | app.js | [반박] 의도한 동작이다 |\n' > "$BATS_TEST_TMPDIR/verdicts.md"
    run -0 review --print-prompt --verdicts "$BATS_TEST_TMPDIR/verdicts.md"
    [ "${lines[0]}" = "프로젝트 프롬프트" ]
    [[ "$output" == *"## 이 세션에서 이미 판정한 지적"* ]]
    [ "${lines[${#lines[@]}-1]}" = "| 1 | app.js | [반박] 의도한 동작이다 |" ]
}

# 테스트용 Claude 설정 폴더에 세션 기록을 만든다. 인자: 세션 ID
make_session() {
    export CLAUDE_CONFIG_DIR="$BATS_TEST_TMPDIR/claude"
    mkdir -p "$CLAUDE_CONFIG_DIR/projects/D--work"
    TRANSCRIPT="$CLAUDE_CONFIG_DIR/projects/D--work/$1.jsonl"
    : > "$TRANSCRIPT"
}

@test "--session이면 세션 기록에서 [반박] · [보류] 행을 찾아 Codex 프롬프트에 붙인다(한계 29)" {
    make_session s-1
    add_reply $'| 1 | app.js | [반박] 의도한 동작이다 |\n| 2 | app.js | [수용] 고친다 |\n| 3 | app.js | [보류] 다음 PR |'
    run -0 --separate-stderr review --session s-1
    [ -z "$stderr" ]
    local stdin
    stdin="$(cat "$FAKE_LOG/codex-stdin")"
    [[ "$stdin" == *"## 이 세션에서 이미 판정한 지적"* ]]
    [[ "$stdin" == *$'\n'"| 1 | app.js | [반박] 의도한 동작이다 |"$'\n'"| 3 | app.js | [보류] 다음 PR |"$'\n\n\n'"--- DIFF ---"* ]]
    [[ "$stdin" != *"[수용]"* ]]
}

@test "--session으로 세션 기록을 찾지 못하면 경고하고 지난 판정 없이 리뷰한다" {
    make_session s-1
    add_reply '| 1 | app.js | [반박] 의도한 동작이다 |'
    local id
    # 없는 세션, 스킬이 치환하지 못한 빈 값, 경로를 벗어나려는 값
    for id in none "" "../D--work/s-1"; do
        run -0 --separate-stderr review --session "$id"
        [[ "$stderr" == "경고: 지난 판정 없이 리뷰한다."* ]]
        [[ "${lines[${#lines[@]}-1]}" == */.claude/cross-reviews/*.md ]]
        [[ "$(cat "$FAKE_LOG/codex-stdin")" != *"이미 판정한 지적"* ]]
    done
    [ "$(codex_calls)" -eq 3 ]
}

@test "--verdicts와 --session을 함께 주면 리뷰하지 않고 2로 끝난다" {
    printf '| 1 | app.js | [반박] 의도한 동작이다 |\n' > "$BATS_TEST_TMPDIR/verdicts.md"
    run -2 review --verdicts "$BATS_TEST_TMPDIR/verdicts.md" --session s-1
    [ "$output" = "--verdicts와 --session은 함께 쓸 수 없다" ]
    [ "$(codex_calls)" -eq 0 ]
}

@test "docs scope는 Codex 없이 추가된 줄에서 금지 패턴과 실제 이메일 주소를 찾는다" {
    set_config '{"forbidden": [{"label": "AWS 키", "pattern": "AKIA[0-9A-Z]+"}]}'
    printf '키 AKIAABCDEFGHIJKLMNOP\n연락처 employee@company.org\n예시 user@example.com\n' > "$REPO/guide.md"
    run -0 review --scope docs
    [ "$(cat "$(result_path)")" = "$(printf 'guide.md: [AWS 키] 키 AKIAABCDEFGHIJKLMNOP\nguide.md: [email] 연락처 employee@company.org')" ]
    [ "$(codex_calls)" -eq 0 ]
}

@test "docs scope는 걸린 것이 없거나 emailCheck가 false면 CLEAN을 낸다" {
    printf '예시 user@example.com\n' > "$REPO/guide.md"
    run -0 review --scope docs
    [ "$output" = CLEAN ]
    set_config '{"emailCheck": false}'
    printf '연락처 employee@company.org\n' >> "$REPO/guide.md"
    run -0 review --scope docs
    [ "$output" = CLEAN ]
}

@test "docs scope는 예시 주소와 같은 줄에 있는 실제 주소도 찾는다(보완 사항 22)" {
    printf '%s\n' '예시 user@example.com, 실제 employee@company.org' '형식 a@b.com 또는 boss@company.org' \
        '사내 x@b.company.org' '예시만 user@example.com, a@b.com, x@example.co.kr' > "$REPO/guide.md"
    run -0 review --scope docs
    [ "$(cat "$(result_path)")" = "$(printf '%s\n' 'guide.md: [email] 예시 user@example.com, 실제 employee@company.org' \
        'guide.md: [email] 형식 a@b.com 또는 boss@company.org' 'guide.md: [email] 사내 x@b.company.org')" ]
}

@test "docs scope는 금지 항목 검사가 중간에 멈추면 CLEAN을 내지 않는다(보완 사항 21)" {
    use_fake awk
    export FAKE_AWK_FAIL=docs
    set_config '{"forbidden": [{"label": "AWS 키", "pattern": "AKIA[0-9A-Z]+"}]}'
    printf '키 AKIAABCDEFGHIJKLMNOP\n' > "$REPO/guide.md"
    run -2 --separate-stderr review --scope docs
    [ -z "$output" ]
    [ "${stderr_lines[0]}" = "문서 검사를 끝내지 못했다: awk: fatal: simulated regexp failure" ]
}

#!/usr/bin/env bats
# review.sh가 리뷰할 변경분을 고르는 규칙과 git 오류 처리. --fingerprint로 확인해 Codex를 부르지 않는다.
# 해시 값은 git 버전에 따라 달라질 수 있어, 값 대신 같은지 · 다른지와 EMPTY_DIFF 여부를 본다.

setup() {
    load helpers
    common_setup
    REPO="$BATS_TEST_TMPDIR/repo"
    make_repo "$REPO"
}

is_hash() {
    [[ "$1" =~ ^[0-9a-f]{64}$ ]] || { echo "해시가 아니다: $1"; return 1; }
}

@test "변경이 없으면 EMPTY_DIFF를 낸다. 설정 폴더의 파일은 변경분이 아니다" {
    run -0 review --fingerprint
    [ "$output" = EMPTY_DIFF ]
}

@test "추적 중인 파일의 변경과 추적하지 않는 새 파일을 모두 넣는다" {
    printf 'b\n' >> "$REPO/app.js"
    run -0 review --fingerprint
    is_hash "$output"
    local tracked="$output"
    printf 'n\n' > "$REPO/new.js"
    run -0 review --fingerprint
    is_hash "$output"
    [ "$output" != "$tracked" ]
    run -0 review --fingerprint --only "$(only new.js)"
    is_hash "$output"
}

@test "지운 파일도 변경분에 넣는다" {
    rm "$REPO/app.js"
    run -0 review --fingerprint --only "$(only app.js)"
    is_hash "$output"
}

@test "--only 목록은 대소문자를 가리지 않고 한글 · 공백 경로와 CRLF 목록도 받는다" {
    mkdir -p "$REPO/src/한글 폴더"
    printf 'k\n' > "$REPO/src/한글 폴더/기존 파일.js"
    git -C "$REPO" add -A src
    git -C "$REPO" commit -qm src
    printf 'k2\n' >> "$REPO/src/한글 폴더/기존 파일.js"
    printf 'n\n' > "$REPO/src/한글 폴더/새 파일.js"
    printf 'b\n' >> "$REPO/app.js"

    run -0 review --fingerprint
    local all="$output"
    is_hash "$all"
    run -0 review --fingerprint --only "$(only 'src/한글 폴더/기존 파일.js' 'src/한글 폴더/새 파일.js' app.js)"
    [ "$output" = "$all" ]
    printf 'SRC/한글 폴더/기존 파일.JS\r\nsrc/한글 폴더/새 파일.js\r\nAPP.JS\r\n' > "$BATS_TEST_TMPDIR/upper.txt"
    run -0 review --fingerprint --only "$BATS_TEST_TMPDIR/upper.txt"
    [ "$output" = "$all" ]
    run -0 review --fingerprint --only "$(only app.js)"
    is_hash "$output"
    [ "$output" != "$all" ]
    run -0 review --fingerprint --only "$(only other.js)"
    [ "$output" = EMPTY_DIFF ]
}

@test "code 변경분에서 exclude, lock 파일, 문서, 결과 폴더를 뺀다" {
    set_config '{"exclude": ["dist"]}'
    mkdir -p "$REPO/dist" "$REPO/docs" "$REPO/.claude/cross-reviews/2026-12/08"
    printf 'x\n' > "$REPO/dist/bundle.js"
    printf '{}\n' > "$REPO/package-lock.json"
    printf '# t\n' > "$REPO/README.md"
    printf 'x\n' > "$REPO/docs/notes.txt"
    printf 'x\n' > "$REPO/.claude/cross-reviews/2026-12/08/120000.diff"
    run -0 review --fingerprint
    [ "$output" = EMPTY_DIFF ]

    # output을 바꾸면 그 폴더를 뺀다.
    set_config '{"output": "reviews"}'
    mkdir -p "$REPO/reviews"
    printf 'x\n' > "$REPO/reviews/120000.diff"
    rm -rf "$REPO/dist" "$REPO/package-lock.json" "$REPO/.claude/cross-reviews"
    run -0 review --fingerprint
    [ "$output" = EMPTY_DIFF ]
}

@test "scope마다 대상 문서를 나눈다" {
    mkdir -p "$REPO/docs/design"
    printf '# d\n' > "$REPO/docs/design/api.md"
    printf '# g\n' > "$REPO/docs/guide.md"
    run -0 review --fingerprint --scope design --only "$(only docs/design/api.md)"
    is_hash "$output"
    run -0 review --fingerprint --scope docs --only "$(only docs/design/api.md)"
    [ "$output" = EMPTY_DIFF ]
    run -0 review --fingerprint --scope docs --only "$(only docs/guide.md)"
    is_hash "$output"
    run -0 review --fingerprint --scope code
    [ "$output" = EMPTY_DIFF ]

    set_config '{"paths": {"design": ["spec"]}}'
    mkdir -p "$REPO/spec"
    printf '# s\n' > "$REPO/spec/api.md"
    run -0 review --fingerprint --scope design --only "$(only spec/api.md)"
    is_hash "$output"
    run -0 review --fingerprint --scope design --only "$(only docs/design/api.md)"
    [ "$output" = EMPTY_DIFF ]
}

@test "--fingerprint에 scope를 여럿 주면 scope마다 따로 실행한 결과를 한 줄씩 낸다" {
    mkdir -p "$REPO/docs/design"
    printf '# d\n' > "$REPO/docs/design/api.md"
    printf 'b\n' >> "$REPO/app.js"
    local code design
    run -0 review --fingerprint --scope code
    code="$output"
    run -0 review --fingerprint --scope design
    design="$output"
    is_hash "$code"
    is_hash "$design"
    run -0 review --fingerprint --scope code,design,docs
    [ "${#lines[@]}" -eq 3 ]
    [ "${lines[0]}" = "code $code" ]
    [ "${lines[1]}" = "design $design" ]
    [ "${lines[2]}" = "docs EMPTY_DIFF" ]
}

@test "scope를 여럿 줄 때 한 scope의 변경분을 만들지 못해도 나머지 scope의 해시는 내고 2로 끝난다" {
    use_fake git
    printf '# r\n' > "$REPO/README.md"
    git -C "$REPO" add README.md
    git -C "$REPO" commit -qm readme
    printf '# r2\n' >> "$REPO/README.md"
    printf 'n\n' > "$REPO/new.js"
    local docs
    run -0 review --fingerprint --scope docs
    docs="$output"
    is_hash "$docs"

    # 새 파일(new.js)이 있는 code scope만 실패한다.
    export FAKE_GIT_FAIL=no-index
    run -2 --separate-stderr review --fingerprint --scope code,docs
    [ "${#lines[@]}" -eq 2 ]
    [ "${lines[0]}" = "code ERROR 새 파일의 diff를 만들지 못했다(new.js): error: Could not access 'new.js'" ]
    [ "${lines[1]}" = "docs $docs" ]
    [ "${stderr_lines[0]}" = "새 파일의 diff를 만들지 못했다(new.js): error: Could not access 'new.js'" ]
}

@test "scope를 여럿 주는 것은 --fingerprint에서만 받고, 모르는 scope는 거부한다" {
    run -2 --separate-stderr review --print-prompt --scope code,design
    [ "$stderr" = "scope를 여럿 줄 수 있는 것은 --fingerprint뿐이다: code,design" ]
    run -2 --separate-stderr review --fingerprint --scope code,desing
    [ "$stderr" = "알 수 없는 scope: desing" ]
}

@test "없는 기준점이면 변경분이 없다고 하지 않고 2로 끝난다" {
    printf 'b\n' >> "$REPO/app.js"
    printf 'n\n' > "$REPO/new.js"
    run -2 --separate-stderr review --fingerprint INVALID_REF
    [ "$stderr" = "기준 커밋을 찾지 못했다: INVALID_REF" ]
    [ -z "$output" ]
    run -2 --separate-stderr review --fingerprint --only "$(only app.js new.js)" INVALID_REF
    [ "$stderr" = "기준 커밋을 찾지 못했다: INVALID_REF" ]
    [ -z "$output" ]
    run -2 --separate-stderr review --fingerprint 'HEAD^{tree}'
    [ "$stderr" = "기준 커밋을 찾지 못했다: HEAD^{tree}" ]
}

@test "첫 커밋 전 저장소는 빈 트리와 비교해 스테이징한 파일도 넣는다" {
    REPO="$BATS_TEST_TMPDIR/unborn"
    mkdir -p "$REPO/.claude/cross-review"
    git -C "$REPO" init -q
    printf '{}\n' > "$REPO/.claude/cross-review/config.json"
    printf 's\n' > "$REPO/staged.js"
    git -C "$REPO" add staged.js
    run -0 review --fingerprint --only "$(only staged.js)"
    is_hash "$output"
    local staged="$output"
    printf 'u\n' > "$REPO/untracked.js"
    run -0 review --fingerprint
    is_hash "$output"
    [ "$output" != "$staged" ]
}

@test "git 명령이 실패하면 줄바꿈 경고가 아닌 git 오류를 첫 줄에 적고 2로 끝난다" {
    use_fake git
    printf 'b\n' >> "$REPO/app.js"
    printf 'n\n' > "$REPO/new.js"

    export FAKE_GIT_FAIL=diff
    run -2 --separate-stderr review --fingerprint
    [ "$stderr" = "변경분을 만들지 못했다: fatal: simulated diff failure" ]
    [ -z "$output" ]
    run -2 --separate-stderr review --fingerprint --only "$(only app.js new.js)"
    [ "$stderr" = "변경된 파일 목록을 만들지 못했다: fatal: simulated diff failure" ]
    [ -z "$output" ]

    export FAKE_GIT_FAIL=ls-files
    run -2 --separate-stderr review --fingerprint
    [ "$stderr" = "새 파일 목록을 만들지 못했다: fatal: simulated ls-files failure" ]
    [ -z "$output" ]

    # git diff --no-index는 차이가 있을 때도 1을 반환하므로 종료 코드만으로는 접근 오류를 알 수 없다.
    export FAKE_GIT_FAIL=no-index
    run -2 --separate-stderr review --fingerprint
    [ "$stderr" = "새 파일의 diff를 만들지 못했다(new.js): error: Could not access 'new.js'" ]
    [ -z "$output" ]
}

@test "읽을 수 없는 새 파일이 있으면 2로 끝난다" {
    printf 'n\n' > "$REPO/new.js"
    chmod 000 "$REPO/new.js"
    if [ -r "$REPO/new.js" ]; then
        chmod 644 "$REPO/new.js"
        skip "이 환경에서는 읽기 권한을 막을 수 없다(Windows 또는 root)"
    fi
    run -2 --separate-stderr review --fingerprint
    chmod 644 "$REPO/new.js"
    [ "$stderr" = "새 파일의 diff를 만들지 못했다(new.js): 파일을 읽을 수 없다" ]
    [ -z "$output" ]
}

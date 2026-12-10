#!/usr/bin/env bats
# 설정 파일 검사(lib.sh의 check_config). 잘못된 설정은 기본값으로 읽지 않고 리뷰하지 않는다(보완 사항 19).
# hook의 알림은 hooks.bats에서 확인한다.

setup() {
    load helpers
    common_setup
    REPO="$BATS_TEST_TMPDIR/repo"
    make_repo "$REPO"
    CONFIG="$REPO/.claude/cross-review/config.json"
}

# stderr 줄 가운데 인자와 같은 줄이 있는지 확인한다. 없으면 무엇이 없는지 출력한다.
has_line() {
    printf '%s\n' "${stderr_lines[@]}" | grep -qxF -- "$1" || { echo "없는 줄: $1"; return 1; }
}

@test "기본값만 쓰는 설정, null 값, 모르는 키, CRLF, BOM, 예시 설정은 통과한다" {
    local c
    for c in '{}' \
        '{"base": null, "exclude": null, "paths": {"design": null}}' \
        '{"unknownKey": 1}' \
        $'{\r\n  "base": "session"\r\n}\r\n' \
        $'\xef\xbb\xbf{"base": "head"}'; do
        printf '%s' "$c" > "$CONFIG"
        run -0 review --print-prompt
    done
    cp "$PLUGIN_DIR/examples/config.example.json" "$CONFIG"
    run -0 review --print-prompt
}

@test "JSON 문법이 깨졌으면 읽지 못했다고 알리고 2로 끝난다" {
    printf '{"base": "head"' > "$CONFIG"
    run -2 --separate-stderr review --fingerprint
    [[ "${stderr_lines[0]}" == "설정 파일을 읽지 못했다("*"/.claude/cross-review/config.json): "* ]]
    [ -z "$output" ]
}

@test "빈 파일, JSON 값 여러 개, 최상위 배열은 받지 않는다" {
    : > "$CONFIG"
    run -2 --separate-stderr review --print-prompt
    [ "${stderr_lines[1]}" = "- 파일이 비어 있다. 기본값만 쓰려면 {}를 적는다" ]
    printf '{} {}' > "$CONFIG"
    run -2 --separate-stderr review --print-prompt
    [ "${stderr_lines[1]}" = "- JSON 값이 2개다. 객체 하나만 둔다" ]
    printf '["code"]' > "$CONFIG"
    run -2 --separate-stderr review --print-prompt
    [ "${stderr_lines[1]}" = '- 최상위 값이 객체가 아니다(지금 값: ["code"])' ]
}

@test "형식이 틀린 키는 키 이름과 지금 값을 모두 알린다" {
    cat > "$CONFIG" <<'EOF'
{
  "repos": "app",
  "stopScopes": ["code", "plan"],
  "base": "sesion",
  "output": "",
  "backlog": 1,
  "exclude": "dist",
  "paths": {"design": "docs/design", "plan": [1]},
  "forbidden": [{"label": "키"}],
  "emailCheck": "no",
  "codexArgs": "-m o3",
  "codexTimeout": 0.5
}
EOF
    run -2 --separate-stderr review --print-prompt
    [[ "${stderr_lines[0]}" == "설정 파일의 값이 잘못됐다("*"/.claude/cross-review/config.json)" ]]
    has_line '- repos: 문자열 배열이어야 한다(지금 값: "app")'
    has_line '- stopScopes: "code" · "design" · "docs" 가운데 고른 배열이어야 한다(지금 값: ["code","plan"])'
    has_line '- base: "head"나 "session"이어야 한다(지금 값: "sesion")'
    has_line '- output: 비어 있지 않은 문자열이어야 한다(지금 값: "")'
    has_line '- backlog: 비어 있지 않은 문자열이어야 한다(지금 값: 1)'
    has_line '- exclude: 문자열 배열이어야 한다(지금 값: "dist")'
    has_line '- paths.design: 문자열 배열이어야 한다(지금 값: "docs/design")'
    has_line '- paths.plan: 문자열 배열이어야 한다(지금 값: [1])'
    has_line '- forbidden: label과 pattern(비어 있지 않은 문자열)을 가진 객체의 배열이어야 한다(지금 값: [{"label":"키"}])'
    has_line '- emailCheck: true나 false여야 한다(지금 값: "no")'
    has_line '- codexArgs: 문자열 배열이어야 한다(지금 값: "-m o3")'
    has_line '- codexTimeout: 1 이상의 정수(초)여야 한다(지금 값: 0.5)'
    [ "${#stderr_lines[@]}" -eq 13 ]
}

@test "codexTimeout은 1 이상의 정수만 받는다" {
    local v
    for v in 0 -1 1.5 '"600"'; do
        set_config "{\"codexTimeout\": $v}"
        run -2 review --print-prompt
    done
    set_config '{"codexTimeout": 1}'
    run -0 review --print-prompt
}

@test "설정이 깨졌으면 docs scope도 CLEAN을 내지 않는다" {
    printf 'mail employee@company.org\n' > "$REPO/note.md"
    printf '{"emailCheck": false' > "$CONFIG"
    run -2 --separate-stderr review --scope docs
    [ -z "$output" ]
}

@test "forbidden의 pattern을 awk가 정규식으로 읽지 못하면 읽지 못한 pattern을 모두 알린다(보완 사항 21)" {
    cat > "$CONFIG" <<'JSON'
{
  "forbidden": [
    {"label": "열린 대괄호", "pattern": "["},
    {"label": "AWS 키", "pattern": "AKIA[0-9A-Z]+"},
    {"label": "경로", "pattern": "/etc/(passwd"}
  ]
}
JSON
    run -2 --separate-stderr review --print-prompt
    [[ "${stderr_lines[0]}" == "설정 파일의 값이 잘못됐다("*"/.claude/cross-review/config.json)" ]]
    has_line '- forbidden: pattern을 awk 정규식으로 읽지 못한다(지금 값: "[")'
    has_line '- forbidden: pattern을 awk 정규식으로 읽지 못한다(지금 값: "/etc/(passwd")'
    [ "${#stderr_lines[@]}" -eq 3 ]
}

#!/usr/bin/env bats
# 플러그인 파일: 셸 스크립트 구문, hook 설정과 매니페스트, 버전 확인 스크립트, 설정 조사 스크립트.

setup() {
    load helpers
    common_setup
}

@test "모든 셸 스크립트가 bash -n 구문 검사를 통과한다" {
    local f
    for f in "$PLUGIN_DIR"/skills/*/scripts/*.sh; do
        bash -n "$f"
    done
}

@test "hooks.json이 가리키는 스크립트가 모두 있다" {
    local cmds c rel
    cmds="$(jq -r '.hooks[][].hooks[].command' "$PLUGIN_DIR/hooks/hooks.json" | tr -d '\r')"
    [ "$(printf '%s\n' "$cmds" | wc -l)" -eq 2 ]
    while IFS= read -r c; do
        rel="${c#*\$\{CLAUDE_PLUGIN_ROOT\}/}"
        rel="${rel%\"}"
        [ -f "$PLUGIN_DIR/$rel" ] || { echo "없는 스크립트: $c"; return 1; }
    done <<< "$cmds"
}

@test "Stop hook의 시간 제한이 hook 안에서 쓰는 리뷰 시간 예산보다 길다" {
    local limit budget
    limit="$(jq -r '.hooks.Stop[0].hooks[0].timeout' "$PLUGIN_DIR/hooks/hooks.json" | tr -d '\r')"
    budget="$(sed -n 's/.*CROSS_REVIEW_BUDGET:-\([0-9]*\).*/\1/p' "$SCRIPTS/stop-hook.sh")"
    [ -n "$budget" ]
    [ "$budget" -lt "$limit" ]
}

@test "marketplace와 plugin 매니페스트가 올바른 JSON이고 버전이 x.y.z 형식이다" {
    [ "$(jq -r '.plugins[0].source' "$REPO_ROOT/.claude-plugin/marketplace.json" | tr -d '\r')" = "./plugins/cross-review" ]
    [[ "$(jq -r .version "$PLUGIN_DIR/.claude-plugin/plugin.json" | tr -d '\r')" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

@test "version.sh는 jq 없이 plugin.json의 이름과 버전을 출력한다" {
    local v
    v="$(jq -r .version "$PLUGIN_DIR/.claude-plugin/plugin.json" | tr -d '\r')"
    hide_cmd jq
    run -0 bash "$PLUGIN_DIR/skills/version/scripts/version.sh"
    [ "${lines[0]}" = "cross-review $v" ]
    [[ "${lines[1]}" == "설치 경로: "* ]]
}

@test "survey.sh는 비밀 값을 출력하지 않고 값이 있어 보이는 줄 수만 센다" {
    REPO="$BATS_TEST_TMPDIR/repo"
    make_repo "$REPO" none
    printf 'API_KEY=supersecretvalue\nDEBUG=true\n' > "$REPO/.env"
    git -C "$REPO" add -f .env
    git -C "$REPO" commit -qm env
    run -0 bash "$PLUGIN_DIR/skills/setup/scripts/survey.sh" "$REPO"
    [[ "$output" == *"  .env: 값으로 보이는 줄 1개"* ]]
    [[ "$output" != *supersecretvalue* ]]
    [[ "$output" == *"## 필요한 도구"* ]]
}

@test "survey.sh는 백로그로 보이는 파일을 저장소 밖 문서 폴더까지 찾는다" {
    local p="$BATS_TEST_TMPDIR/ws"
    make_repo "$p/backend" none
    mkdir -p "$p/docs"
    printf '# 백로그\n' > "$p/docs/BACKLOG.md"
    printf '# 할 일\n' > "$p/backend/TODO.md"
    run -0 bash "$PLUGIN_DIR/skills/setup/scripts/survey.sh" "$p"
    [[ "$output" == *$'## 백로그로 보이는 파일\n  backend/TODO.md\n  docs/BACKLOG.md\n'* ]]
}

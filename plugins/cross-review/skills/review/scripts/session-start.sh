#!/usr/bin/env bash
# SessionStart hook: config의 base가 session인 프로젝트에서 세션을 시작한 시점의 커밋을 저장소별로 기록한다.
# Stop hook은 이 커밋과 비교해서, 세션 중에 커밋한 변경도 리뷰한다.
# 이어 하기(resume) · 압축(compact)으로 다시 실행돼도 처음 기록을 유지한다.
# 필요한 도구가 없으면 작업을 시작하기 전에 사용자에게 알린다(systemMessage).
# stdout은 세션 컨텍스트에 들어갈 수 있으므로 그 JSON 한 줄 말고는 출력하지 않는다.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/lib.sh"

INPUT="$(cat)"
PROJECT="$(project_dir "$INPUT")"
CONFIG="$(find_config "$PROJECT")" || exit 0
MSGS=()
MISSING="$(missing_cmds jq sha1sum sha256sum codex timeout)"
[ -z "$MISSING" ] || MSGS+=("교차 리뷰: 필요한 도구가 PATH에 없다($MISSING). $RESTART_HINT")
# 깨진 설정을 기본값으로 읽지 않는다. jq가 없으면 검사할 수 없지만 위에서 이미 알린다.
CONFIG_OK=0
if command -v jq >/dev/null 2>&1; then
    if CONFIG_ERR="$(check_config 2>&1)"; then
        CONFIG_OK=1
    else
        MSGS+=("교차 리뷰: 설정 파일 문제로 고칠 때까지 리뷰하지 않는다
$CONFIG_ERR")
    fi
fi
# stdout에는 JSON 한 줄만 낸다. 알릴 것이 둘이면 한 메시지로 합친다.
[ ${#MSGS[@]} -eq 0 ] || system_message_raw "$(printf '%s\n' "${MSGS[@]}")"
[ "$CONFIG_OK" = 1 ] && [ "$(cfg_value '.base' head)" = "session" ] || exit 0

STATE_DIR="$(state_root)/$(jq -r '.session_id // "unknown"' <<< "$INPUT" | tr -d '\r')"
mkdir -p "$STATE_DIR" || exit 0
while IFS= read -r root; do
    [ -n "$root" ] || continue
    f="$STATE_DIR/$(repo_key "$root").start"
    [ -s "$f" ] && continue
    git -C "$root" rev-parse --verify -q HEAD > "$f" 2>/dev/null || rm -f "$f"
done <<< "$(candidate_repos "$PROJECT")"
exit 0

#!/usr/bin/env bash
# Stop hook: Claude가 응답을 마칠 때 이 세션이 편집 도구로 고친 파일을 scope별로 점검한다.
# 프로젝트에 .claude/codex-review/config.json이 있을 때만 실행한다.
# 직전 점검 이후 변경분이 달라진 scope만 다시 점검한다. 지적이 있는 결과만 Claude에게 넘기고,
# 지적 없음 · 실패 · 시간 부족은 사용자에게만 알린다(systemMessage).
# CODEX_REVIEW_DRY_RUN=1이면 Codex를 호출하지 않고 대상 파일과 변경분 해시만 출력한다(동작 확인용).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/lib.sh"
DRY_RUN="${CODEX_REVIEW_DRY_RUN:-0}"

INPUT="$(cat)"
# 결과를 분류하느라 이어진 턴이면 다시 점검하지 않는다(무한 반복 방지).
[ "$(jq -r '.stop_hook_active // false' <<< "$INPUT" | tr -d '\r')" = "true" ] && exit 0

PROJECT="$(project_dir "$INPUT")"
CONFIG="$(find_config "$PROJECT")" || exit 0
SESSION="$(jq -r '.session_id // "unknown"' <<< "$INPUT" | tr -d '\r')"
TRANSCRIPT="$(jq -r '.transcript_path // empty' <<< "$INPUT" | tr -d '\r')"

STATE_ROOT="$(state_root)"
START_DIR="$STATE_ROOT/$SESSION"
if [ "$DRY_RUN" = 1 ]; then
    # 확인용 실행은 상태를 남기지 않는다. 세션 시작 커밋만 실제 상태에서 읽는다.
    STATE_DIR="$(mktemp -d)"
    trap 'rm -rf "$STATE_DIR"' EXIT
else
    STATE_DIR="$START_DIR"
    mkdir -p "$STATE_DIR"
    # 2주 넘게 갱신되지 않은 세션 상태는 지운다.
    find "$STATE_ROOT" -mindepth 1 -maxdepth 1 -type d -mtime +14 -exec rm -rf -- {} + 2>/dev/null
fi

# 같은 폴더에서 여러 세션이 동시에 작업할 수 있다. 이 세션이 고친 파일로 거르지 않으면 다른 세션의 변경분까지 리뷰하게 된다.
OWNED="$(edited_paths "$TRANSCRIPT" | map_to_repos "$(candidate_repos "$PROJECT")")"
[ -n "$OWNED" ] || exit 0
mapfile -t SCOPES < <(cfg_list '.stopScopes' code)
BASE_MODE="$(cfg_value '.base' head)"
CODEX_TIMEOUT="$(cfg_value '.codexTimeout' 600)"
# hooks.json의 timeout(1800초)에 걸리면 이미 끝난 결과도 전달하지 못한다.
# 그보다 먼저 끝나도록 Codex 실행마다 남은 시간에 맞춰 시간 제한을 줄이고, 남은 시간이 너무 적으면 다음 Stop으로 미룬다.
BUDGET="${CODEX_REVIEW_BUDGET:-1680}"
MIN_RUN="${CODEX_REVIEW_MIN_RUN:-120}"

# base가 session이면 세션 시작 커밋과 비교해서, 세션 중에 커밋한 변경도 리뷰한다.
# 그 커밋이 지금 HEAD의 조상이 아니면(브랜치를 바꿨으면) 커밋 전 변경만 본다.
base_for() {
    local root="$1" start=""
    if [ "$BASE_MODE" = session ]; then
        start="$(cat "$START_DIR/$(repo_key "$root").start" 2>/dev/null)"
        if [ -n "$start" ] && git -C "$root" merge-base --is-ancestor "$start" HEAD 2>/dev/null; then
            printf '%s\n' "$start"
            return
        fi
    fi
    printf 'HEAD\n'
}

REVIEWS=()  # 지적이 있어 Claude가 판정할 결과
NOTES=()    # 사용자에게만 알릴 결과
while IFS= read -r root; do
    [ -n "$root" ] || continue
    key="$(repo_key "$root")"
    label="$(repo_label "$root" "$PROJECT")"
    only="$STATE_DIR/$key.files"
    # 같은 저장소라도 이 세션이 고친 파일만 점검한다. 다른 세션의 변경분과 작업 트리에 남은 다른 파일은 제외한다.
    printf '%s\n' "$OWNED" | LC_ALL=C awk -F'\t' -v r="$root" '$1 == r { print $2 }' > "$only"
    base="$(base_for "$root")"
    if [ "$DRY_RUN" = 1 ]; then
        printf '[%s] base=%s\n' "$label" "$base"
        sed 's/^/  file /' "$only"
    fi
    for scope in "${SCOPES[@]}"; do
        fp="$(cd "$root" && bash "$SCRIPT_DIR/review.sh" --config "$CONFIG" --fingerprint --scope "$scope" --only "$only" "$base")"
        if [ "$DRY_RUN" = 1 ]; then
            printf '  %s %s\n' "$scope" "$fp"
            continue
        fi
        state="$STATE_DIR/$key.$scope"
        prev="$(cat "$state" 2>/dev/null)"
        [ "$fp" = "$prev" ] && continue
        if [ "$fp" = "EMPTY_DIFF" ]; then
            printf '%s' "$fp" > "$state"
            continue
        fi
        args=()
        if [ "$scope" != docs ]; then
            left=$((BUDGET - SECONDS))
            if [ "$left" -lt "$MIN_RUN" ]; then
                # 해시를 기록하지 않았으므로 다음 Stop에서 이 변경분을 리뷰한다.
                NOTES+=("$label $scope: 시간이 부족해 다음 응답이 끝날 때 리뷰한다")
                continue
            fi
            args=(--timeout "$((left < CODEX_TIMEOUT ? left : CODEX_TIMEOUT))")
        fi
        # 같은 변경분을 매 턴 다시 리뷰하지 않도록 실행 전에 기록한다.
        printf '%s' "$fp" > "$state"
        out="$(cd "$root" && bash "$SCRIPT_DIR/review.sh" --config "$CONFIG" --scope "$scope" --only "$only" ${args[@]+"${args[@]}"} "$base" | tail -n 1)"
        case "$out" in
            CLEAN)
                NOTES+=("$label $scope: 지적 없음") ;;
            "FAILED "*)
                if [ "$prev" = "FAILED:$fp" ]; then
                    NOTES+=("$label $scope: Codex 실행이 다시 실패했다. 같은 이름의 .err를 확인한다(${out#FAILED })")
                else
                    # 사용량 제한이나 인증 만료처럼 일시적인 실패일 수 있어 다음 Stop에서 한 번 더 시도한다.
                    printf 'FAILED:%s' "$fp" > "$state"
                    NOTES+=("$label $scope: Codex 실행이 실패해 다음 응답이 끝날 때 한 번 더 시도한다(${out#FAILED })")
                fi ;;
            *)
                if [ "$(tr -d '[:space:]' < "$out" 2>/dev/null)" = "없음" ]; then
                    NOTES+=("$label $scope: 지적 없음")
                else
                    REVIEWS+=("$label $scope: $out")
                fi ;;
        esac
    done
done <<< "$(printf '%s\n' "$OWNED" | cut -f1 | LC_ALL=C sort -u)"

[ ${#REVIEWS[@]} -eq 0 ] && [ ${#NOTES[@]} -eq 0 ] && exit 0

MSG=""
[ ${#NOTES[@]} -eq 0 ] || MSG="Codex 교차 리뷰
$(printf -- '- %s\n' "${NOTES[@]}")"

# 지적이 없으면 Claude의 턴을 이어 가지 않고 사용자에게만 보여 준다.
if [ ${#REVIEWS[@]} -eq 0 ]; then
    jq -n --arg m "$MSG" '{systemMessage: $m}'
    exit 0
fi

LIST="$(printf -- '- %s\n' "${REVIEWS[@]}")"
REASON="자동 교차 점검이 끝났다. codex-review:review 스킬 절차 2~4단계를 따른다.
$LIST
scope별로 결과 파일을 읽는다(같은 이름의 .diff는 리뷰 근거).
- code: 코드 리뷰. 지적마다 항목 / 판정([수용]|[반박]|[보류]) / 근거 1~2문장 표로 정리한다.
- design: 설계 문서와 코드의 대조. 불일치마다 문서와 코드 중 어느 쪽을 고칠지 판정한다.
- docs: 문서 금지 항목(config의 forbidden · 이메일) grep 결과. 실제 노출인지 예시 값인지 판정한다.
코드와 문서는 수정하지 않는다. 승인된 항목만 다음 턴에서 고친다."

jq -n --arg r "$REASON" --arg m "$MSG" '{decision: "block", reason: $r} + (if $m == "" then {} else {systemMessage: $m} end)'

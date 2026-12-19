#!/usr/bin/env bash
# Stop hook: Claude가 응답을 마칠 때 이 세션이 편집 도구로 고친 파일을 scope별로 점검한다.
# 프로젝트에 .claude/cross-review/config.json이 있을 때만 실행한다.
# 직전 점검 이후 변경분이 달라진 scope만 다시 점검하고, 리뷰어에게는 그 scope의 지난 성공 리뷰 뒤에 바뀐 부분만 보낸다.
# 지난 성공 리뷰의 내용은 상태 폴더의 <저장소>.<scope>.snap에 남긴다(review.sh --snapshot). 지적이 있는 결과만 Claude에게 넘기고,
# 지적 없음 · 실패 · 시간 부족은 사용자에게만 알린다(systemMessage). 알림 첫 줄에 결과를 쓴다.
# 이 세션에서 [반박] · [보류]로 판정한 지적은 다음 리뷰 프롬프트에 붙인다.
# CROSS_REVIEW_DRY_RUN=1이면 Codex를 호출하지 않고 지난 판정 행 수, 대상 파일, 변경분 해시만 출력한다(동작 확인용).
set -uo pipefail

# 설정이 없는 프로젝트에서도 응답마다 실행되므로, 설정 파일을 찾을 때까지는 다른 프로그램을 띄우지 않는다.
# Git Bash에서는 프로그램(dirname · cat · cygpath · jq)이나 서브셸을 띄울 때마다 수십~수백 ms가 걸린다.
# hook은 절대 경로로 실행되므로 스크립트 폴더를 문자열로 구한다. 설치 경로의 역슬래시는 /로 바꾼다.
SCRIPT_DIR="${BASH_SOURCE[0]//\\//}"
case "$SCRIPT_DIR" in
    /*/*|[A-Za-z]:/*/*) SCRIPT_DIR="${SCRIPT_DIR%/*}" ;;
    *) SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" ;;
esac
. "$SCRIPT_DIR/lib.sh"
DRY_RUN="${CROSS_REVIEW_DRY_RUN:-0}"

IFS= read -r -d '' INPUT || true
# 설정 파일부터 찾는다. hook에는 CLAUDE_PROJECT_DIR이 있어 project_dir도 jq를 쓰지 않는다.
PROJECT="$(project_dir "$INPUT")"
CONFIG="$(find_config "$PROJECT")" || exit 0
# 입력에서 쓸 값을 jq 한 번으로 읽는다. jq가 없으면 모두 비고, 아래에서 jq가 없다고 알린다.
{ IFS= read -r ACTIVE; IFS= read -r SESSION; IFS= read -r TRANSCRIPT; } \
    <<< "$(jq -r '(.stop_hook_active // false), (.session_id // "unknown"), (.transcript_path // "")' <<< "$INPUT" 2>/dev/null)"
ACTIVE="${ACTIVE%$'\r'}"
SESSION="${SESSION%$'\r'}"
TRANSCRIPT="${TRANSCRIPT%$'\r'}"
# 결과를 분류하느라 이어진 턴이면 다시 점검하지 않는다(무한 반복 방지).
[ "$ACTIVE" = "true" ] && exit 0
# 설정은 있는데 jq가 없으면 세션 기록을 읽지 못해 고친 파일이 없는 것처럼 아무 메시지 없이 끝났다. 끝내기 전에 알린다.
# codex와 timeout은 리뷰를 실행하기 직전에 확인한다. docs scope는 둘 다 쓰지 않는다.
MISSING="$(missing_cmds jq sha1sum sha256sum)"
if [ -n "$MISSING" ]; then
    system_message_raw "교차 리뷰: 필요한 도구가 PATH에 없어 실행하지 않았다($MISSING). $RESTART_HINT"
    exit 0
fi
# 깨진 설정을 기본값으로 읽고 리뷰하지 않는다. 설정을 고칠 때까지 응답마다 알린다.
if ! CONFIG_ERR="$(check_config 2>&1)"; then
    system_message_raw "교차 리뷰: 설정 파일 문제로 리뷰하지 않았다
$CONFIG_ERR"
    exit 0
fi

STATE_ROOT="$(state_root)"
START_DIR="$STATE_ROOT/$SESSION"
if [ "$DRY_RUN" = 1 ]; then
    # 확인용 실행은 상태를 남기지 않는다. 세션 시작 커밋만 실제 상태에서 읽는다.
    STATE_DIR="$(mktemp -d)"
    trap 'rm -rf "$STATE_DIR"' EXIT
else
    STATE_DIR="$START_DIR"
    [ -d "$STATE_DIR" ] || mkdir -p "$STATE_DIR"
    # 상태 파일을 덮어써도 폴더 시각은 바뀌지 않는다. 오래 쉬었다 이어 한 세션의 폴더가 아래에서 지워지지 않도록 갱신한다.
    touch "$STATE_DIR"
    # 2주 넘게 갱신되지 않은 세션 상태는 지운다.
    find "$STATE_ROOT" -mindepth 1 -maxdepth 1 -type d -mtime +14 -exec rm -rf -- {} + 2>/dev/null
fi

# 같은 폴더에서 여러 세션이 동시에 작업할 수 있다. 이 세션이 고친 파일로 거르지 않으면 다른 세션의 변경분까지 리뷰하게 된다.
OWNED="$(edited_paths "$TRANSCRIPT" | map_to_repos "$(candidate_repos "$PROJECT")")"
[ -n "$OWNED" ] || exit 0
# stopScopes와 base를 jq 한 번으로 읽는다. 줄마다 "<키><탭><값>"이다. 값이 없으면 기본값(code · head)을 쓴다.
SCOPES=()
BASE_MODE=""
while IFS=$'\t' read -r k v; do
    v="${v%$'\r'}"
    case "$k" in
        scope) SCOPES+=("$v") ;;
        base)  BASE_MODE="$v" ;;
    esac
done < <(jq -r '"scope\t\((.stopScopes // [])[])", "base\t\(.base // "")"' "$CONFIG")
[ ${#SCOPES[@]} -gt 0 ] || SCOPES=(code)
[ -n "$BASE_MODE" ] || BASE_MODE=head
# Codex로 리뷰할 때만 읽는다(바뀐 것이 없으면 jq를 띄우지 않는다).
CODEX_TIMEOUT=""
# Codex 리뷰에 쓰는 도구 중 없는 것. timeout은 실행해 봐야 알 수 있어서, 리뷰할 scope가 처음 나올 때 한 번만 확인한다.
REVIEW_MISSING=""
REVIEW_TOOLS_CHECKED=0
# scope별 해시. 저장소마다 비우고 다시 채운다.
declare -A FP=()
# hooks.json의 timeout(1800초)에 걸리면 이미 끝난 결과도 전달하지 못한다.
# 그보다 먼저 끝나도록 Codex 실행마다 남은 시간에 맞춰 시간 제한을 줄이고, 남은 시간이 너무 적으면 다음 Stop으로 미룬다.
BUDGET="${CROSS_REVIEW_BUDGET:-1680}"
MIN_RUN="${CROSS_REVIEW_MIN_RUN:-120}"
# 이 세션에서 [반박] · [보류]로 판정한 지적을 리뷰 프롬프트에 붙여, 같은 지적이 다시 나오지 않게 한다.
# 세션 기록을 읽는 비용이 있으므로 Codex로 리뷰할 scope를 처음 실행할 때 한 번만 뽑는다.
VERDICTS="$STATE_DIR/verdicts.md"
VERDICTS_READY=0
if [ "$DRY_RUN" = 1 ]; then
    prior_verdicts "$TRANSCRIPT" > "$VERDICTS"
    printf '지난 판정 %s행\n' "$(wc -l < "$VERDICTS" | tr -d ' ')"
fi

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
FAILS=()    # 리뷰하지 못한 결과(실패 · 변경분 계산 실패)
DEFERS=()   # 시간이 부족해 다음 Stop으로 미룬 결과
OKS=()      # 지적이 없는 저장소 · scope
# 오류 파일의 첫 줄. 비어 있으면 그렇다고 적는다.
first_err() { local m; m="$(head -n 1 "$1" 2>/dev/null | tr -d '\r')"; printf '%s' "${m:-오류 메시지 없음}"; }
join_by() { local d="$1" out="$2" x; shift 2; for x in "$@"; do out="$out$d$x"; done; printf '%s' "$out"; }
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
    # 모든 scope의 해시를 review.sh 한 번으로 구한다. scope마다 따로 실행하면 설정 검사와 설정 읽기를 scope 수만큼
    # 되풀이해서, 바뀐 것이 없는 응답에도 몇 초씩 걸렸다. scope가 여럿이면 줄마다 "<scope> <결과>"가 나온다.
    fperr="$STATE_DIR/$key.fingerprint.stderr"
    fps="$(cd "$root" && bash "$SCRIPT_DIR/review.sh" --config "$CONFIG" --fingerprint \
        --scope "$(join_by , "${SCOPES[@]}")" --only "$only" "$base" 2> "$fperr")"
    FP=()
    if [ ${#SCOPES[@]} -eq 1 ]; then
        FP[${SCOPES[0]}]="$fps"
    else
        while read -r s r; do
            [ -n "$s" ] && FP[$s]="$r"
        done <<< "$fps"
    fi
    for scope in "${SCOPES[@]}"; do
        errf="$STATE_DIR/$key.$scope.stderr"
        fp="${FP[$scope]:-}"
        if [ "$DRY_RUN" = 1 ]; then
            printf '  %s %s\n' "$scope" "$fp"
            continue
        fi
        # review.sh가 해시를 내기 전에 끝났거나 이 scope의 변경분을 만들지 못했다.
        # 빈 값끼리 비교하면 리뷰할 변경분이 없는 것으로 보고 넘어가게 된다.
        case "$fp" in
            "")
                FAILS+=("$label $scope: 변경분을 계산하지 못해 리뷰하지 않았다($(first_err "$fperr"))")
                continue ;;
            "ERROR "*)
                FAILS+=("$label $scope: 변경분을 계산하지 못해 리뷰하지 않았다(${fp#ERROR })")
                continue ;;
        esac
        state="$STATE_DIR/$key.$scope"
        prev="$(cat "$state" 2>/dev/null)"
        [ "$fp" = "$prev" ] && continue
        if [ "$fp" = "EMPTY_DIFF" ]; then
            printf '%s' "$fp" > "$state"
            continue
        fi
        args=()
        if [ "$scope" != docs ]; then
            if [ "$REVIEW_TOOLS_CHECKED" = 0 ]; then
                REVIEW_MISSING="$(missing_cmds codex timeout)"
                REVIEW_TOOLS_CHECKED=1
            fi
            if [ -n "$REVIEW_MISSING" ]; then
                # 해시를 기록하지 않았으므로 도구를 설치한 뒤 다음 Stop에서 이 변경분을 리뷰한다.
                FAILS+=("$label $scope: 필요한 도구가 PATH에 없어 리뷰하지 않았다($REVIEW_MISSING). $RESTART_HINT")
                continue
            fi
            left=$((BUDGET - SECONDS))
            if [ "$left" -lt "$MIN_RUN" ]; then
                # 해시를 기록하지 않았으므로 다음 Stop에서 이 변경분을 리뷰한다.
                DEFERS+=("$label $scope: 시간이 부족해 다음 응답이 끝날 때 리뷰한다")
                continue
            fi
            [ -n "$CODEX_TIMEOUT" ] || CODEX_TIMEOUT="$(cfg_value '.codexTimeout' 600)"
            args=(--timeout "$((left < CODEX_TIMEOUT ? left : CODEX_TIMEOUT))")
            if [ "$VERDICTS_READY" = 0 ]; then
                prior_verdicts "$TRANSCRIPT" > "$VERDICTS"
                VERDICTS_READY=1
            fi
            args+=(--verdicts "$VERDICTS")
        fi
        # 같은 변경분을 매 턴 다시 리뷰하지 않도록 실행 전에 기록한다.
        printf '%s' "$fp" > "$state"
        # 지난 성공 리뷰 뒤에 바뀐 부분만 리뷰한다. 실패하면 기준이 그대로 남아, 다음 리뷰가 그 부분까지 함께 본다.
        out="$(cd "$root" && bash "$SCRIPT_DIR/review.sh" --config "$CONFIG" --scope "$scope" --only "$only" \
            --snapshot "$state.snap" ${args[@]+"${args[@]}"} "$base" 2> "$errf" | tail -n 1)"
        case "$out" in
            EMPTY_DIFF)
                # 지난 성공 리뷰 뒤에 바뀐 부분이 없다. 리뷰한 내용을 커밋했거나 그 내용으로 되돌려 해시만 바뀐 경우다.
                ;;
            CLEAN)
                OKS+=("$label $scope") ;;
            ""|"FAILED "*)
                # Codex가 실패했거나(FAILED) review.sh가 결과 경로를 내기 전에 끝났다(빈 출력).
                if [ -n "$out" ]; then
                    why="같은 이름의 .err 참고: ${out#FAILED }"
                else
                    why="review.sh 오류: $(first_err "$errf")"
                fi
                if [ "$prev" = "FAILED:$fp" ]; then
                    FAILS+=("$label $scope: 리뷰가 다시 실패했다($why)")
                else
                    # 사용량 제한이나 인증 만료처럼 일시적인 실패일 수 있어 다음 Stop에서 한 번 더 시도한다.
                    printf 'FAILED:%s' "$fp" > "$state"
                    FAILS+=("$label $scope: 리뷰가 실패해 다음 응답이 끝날 때 한 번 더 시도한다($why)")
                fi ;;
            *)
                if [ "$(tr -d '[:space:]' < "$out" 2>/dev/null)" = "없음" ]; then
                    OKS+=("$label $scope")
                else
                    REVIEWS+=("$label $scope: $out")
                fi ;;
        esac
    done
done <<< "$(printf '%s\n' "$OWNED" | cut -f1 | LC_ALL=C sort -u)"

[ $(( ${#REVIEWS[@]} + ${#FAILS[@]} + ${#DEFERS[@]} + ${#OKS[@]} )) -eq 0 ] && exit 0

# 알림은 첫 줄만 보고 넘기기 쉬우므로 첫 줄에 결과를 바로 쓴다.
# 모두 지적 없음이면 한 줄로 끝내고, 그 밖의 결과가 섞이면 첫 줄에 종류별 건수를, 아래에 내용을 쓴다.
# 지적 있음만 있으면 Claude가 이어서 보고하므로 따로 알리지 않는다.
MSG=""
if [ $(( ${#REVIEWS[@]} + ${#FAILS[@]} + ${#DEFERS[@]} )) -eq 0 ]; then
    MSG="교차 리뷰: 지적 없음($(join_by ' · ' "${OKS[@]}"))"
elif [ $(( ${#FAILS[@]} + ${#DEFERS[@]} + ${#OKS[@]} )) -gt 0 ]; then
    parts=()
    [ ${#REVIEWS[@]} -eq 0 ] || parts+=("지적 있음 ${#REVIEWS[@]}")
    [ ${#FAILS[@]} -eq 0 ] || parts+=("실패 ${#FAILS[@]}")
    [ ${#DEFERS[@]} -eq 0 ] || parts+=("미룸 ${#DEFERS[@]}")
    [ ${#OKS[@]} -eq 0 ] || parts+=("지적 없음 ${#OKS[@]}")
    lines=(${FAILS[@]+"${FAILS[@]}"} ${DEFERS[@]+"${DEFERS[@]}"})
    for o in ${OKS[@]+"${OKS[@]}"}; do lines+=("$o: 지적 없음"); done
    MSG="교차 리뷰: $(join_by ' · ' "${parts[@]}")
$(printf -- '- %s\n' "${lines[@]}")"
fi

# 지적이 없으면 Claude의 턴을 이어 가지 않고 사용자에게만 보여 준다.
if [ ${#REVIEWS[@]} -eq 0 ]; then
    jq -n --arg m "$MSG" '{systemMessage: $m}'
    exit 0
fi

LIST="$(printf -- '- %s\n' "${REVIEWS[@]}")"
REASON="자동 교차 점검이 끝났다. cross-review:review 스킬 절차 2~4단계를 따른다.
$LIST
scope별로 결과 파일을 읽는다(같은 이름의 .diff는 리뷰 근거).
- code: 코드 리뷰. 지적마다 항목 / 판정([수용]|[반박]|[보류]) / 근거 1~2문장 표로 정리한다.
  [보류]는 근거 앞에 보류한 이유를 적고, 프로젝트에서는 고쳐야 할 항목이면 판정 칸에 [보류] 백로그라고 쓴다.
- design: 설계 문서와 코드의 대조. 불일치마다 문서와 코드 중 어느 쪽을 고칠지 판정한다.
- docs: 설정의 금지 패턴(forbidden)에 걸린 문서 줄. 실제 노출인지 예시 값인지 판정한다.
코드와 문서는 수정하지 않는다. 승인된 항목만 다음 턴에서 고친다."

jq -n --arg r "$REASON" --arg m "$MSG" '{decision: "block", reason: $r} + (if $m == "" then {} else {systemMessage: $m} end)'

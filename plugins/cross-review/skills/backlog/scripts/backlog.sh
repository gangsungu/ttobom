#!/usr/bin/env bash
# 이 세션의 판정 표에서 백로그로 표시한 보류 항목([보류] 백로그 행)을 모아 출력한다. 백로그 파일은 고치지 않는다.
# 사용법: backlog.sh --session <세션 ID> [--done <시각>]
#   목록    지난 정리 이후에 쓴 행을 출력한다. 출력 형식:
#             BACKLOG <백로그 파일 경로>
#             EXISTS yes|no
#             UNTIL <시각>   이번 목록이 세션 기록을 어디까지 봤는지. 백로그에 다 쓴 뒤 --done에 넘긴다
#             ROWS <행 수>
#             <행>…
#           설정에 backlog 키가 없으면 NO_BACKLOG_KEY만 출력한다.
#   --done  이 세션의 행을 <시각>까지 정리했다고 기록한다. 기록한 행과 고르지 않은 행 모두 다음 목록에 나오지 않는다.
#           기록은 결과 폴더(output)의 .backlog/<세션 ID>에 남긴다. 스킬이 실행한 Bash에는 플러그인 데이터 폴더 경로가 없어서다.
# 설정 파일, 세션 ID, 세션 기록에 문제가 있으면 stderr 첫 줄에 이유를 적고 2로 끝난다.
set -uo pipefail

SESSION_ID=""
DONE=""
DONE_SET=0
while [ $# -gt 0 ]; do
    case "$1" in
        --session) SESSION_ID="$2"; shift 2 ;;
        --done) DONE="$2"; DONE_SET=1; shift 2 ;;
        *) echo "알 수 없는 인자: $1" >&2; exit 2 ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/../../review/scripts/lib.sh"

# 세션 ID는 상태 파일 이름이 되므로 session_transcript와 같은 글자만 받는다.
case "$SESSION_ID" in
    ""|*[!A-Za-z0-9_-]*) echo "세션 ID가 비었거나 형식이 맞지 않는다: ${SESSION_ID:-(빈 값)}" >&2; exit 2 ;;
esac
TS_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?Z$'
if [ "$DONE_SET" = 1 ] && ! [[ "$DONE" =~ $TS_RE ]]; then
    echo "--done 시각의 형식이 맞지 않는다: ${DONE:-(빈 값)}" >&2
    exit 2
fi

CONFIG="$(find_config "$PWD")" || { echo "설정 파일이 없다: $CONFIG_REL" >&2; exit 2; }
check_config || exit 2
CONFIG_DIR="$(cd "$(dirname "$CONFIG")" && pwd)"
PROJECT_ROOT="$(to_mixed "$(cd "$CONFIG_DIR/../.." && pwd)")"

# 상대 경로는 프로젝트 루트 기준이다(output과 같다).
abs_path() {
    case "$1" in
        /*|[A-Za-z]:*) to_mixed "$1" ;;
        *) to_mixed "$PROJECT_ROOT/$1" ;;
    esac
}

OUT_DIR="$(abs_path "$(cfg_value '.output' .claude/cross-reviews)")"
STATE_DIR="$OUT_DIR/.backlog"
STATE="$STATE_DIR/$SESSION_ID"

if [ "$DONE_SET" = 1 ]; then
    mkdir -p "$STATE_DIR" || exit 2
    # 결과 폴더가 git 작업 트리 안에 있으면 review.sh처럼 폴더 전체를 git이 무시하게 한다.
    if [ ! -f "$OUT_DIR/.gitignore" ] && git -C "$OUT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        printf '*\n' > "$OUT_DIR/.gitignore"
    fi
    # 앞선 정리가 더 뒤까지 봤으면 되돌리지 않는다. 시각은 형식이 같은 UTC라 문자열로 비교한다.
    # [[ < ]]는 로캘의 정렬 순서를 따르므로 바이트 순서로 비교하는 LC_ALL=C sort를 쓴다.
    prev=""
    [ -f "$STATE" ] && prev="$(tr -d '\r\n' < "$STATE")"
    [[ "$prev" =~ $TS_RE ]] || prev=""
    latest="$(printf '%s\n%s\n' "$prev" "$DONE" | LC_ALL=C sort | tail -n 1)"
    if [ "$latest" != "$prev" ]; then
        printf '%s\n' "$latest" > "$STATE" || exit 2
    fi
    # 한 달 넘게 쓰지 않은 세션의 기록은 지운다.
    find "$STATE_DIR" -type f -mtime +30 -exec rm -f -- {} + 2>/dev/null
    printf 'DONE %s\n' "$latest"
    exit 0
fi

BACKLOG_CFG="$(cfg_value '.backlog')"
if [ -z "$BACKLOG_CFG" ]; then
    echo "NO_BACKLOG_KEY"
    exit 0
fi
BACKLOG="$(abs_path "$BACKLOG_CFG")"

TRANSCRIPT="$(session_transcript "$SESSION_ID")" || {
    echo "세션 기록을 찾지 못했다(세션 ID: $SESSION_ID)" >&2
    exit 2
}
since=""
[ -f "$STATE" ] && since="$(tr -d '\r\n' < "$STATE")"
[[ "$since" =~ $TS_RE ]] || since=""
# 시각을 행보다 먼저 구한다. 행을 먼저 읽으면 그 뒤에 쓴 행이 목록에 없는데도 UNTIL 안에 들어가, --done 뒤에는 다시 나오지 않는다.
until_ts="$(last_timestamp "$TRANSCRIPT")"
[ -n "$until_ts" ] || until_ts="$(date -u +%Y-%m-%dT%H:%M:%S.000Z)"
rows="$(backlog_rows "$TRANSCRIPT" "$since")"

printf 'BACKLOG %s\n' "$BACKLOG"
if [ -f "$BACKLOG" ]; then echo "EXISTS yes"; else echo "EXISTS no"; fi
printf 'UNTIL %s\n' "$until_ts"
if [ -n "$rows" ]; then
    printf 'ROWS %s\n' "$(printf '%s\n' "$rows" | wc -l | tr -d ' ')"
    printf '%s\n' "$rows"
else
    echo "ROWS 0"
fi

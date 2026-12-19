#!/usr/bin/env bash
# 현재 저장소의 변경분을 scope별로 점검한다.
# 사용법: review.sh [--fingerprint | --print-prompt] [--scope code|design|plan|docs] [--only <목록 파일>] [--config <config.json>] [--timeout <초>] [--verdicts <판정 파일> | --session <세션 ID>] [--snapshot <폴더>] [base-ref]
#   code   (기본) 코드 변경을 Codex로 교차 리뷰한다. 문서(*.md, docs/)는 제외한다.
#   design 설계 문서(paths.design)의 서술을 실제 코드와 대조한다(Codex).
#   plan   계획서(paths.plan)를 코드 · 설계 문서 · 진행 이력과 대조한다(Codex). Stop hook에서는 실행하지 않는다.
#   docs   그 밖의 문서는 Codex를 호출하지 않고 설정의 금지 패턴(forbidden)에 걸리는 줄만 찾는다.
#          문서는 판단 근거가 저장소 밖에 있는 경우가 많아 열린 리뷰의 효과가 낮다.
# --fingerprint  점검하지 않고 변경분 해시만 출력한다. Stop hook이 같은 변경분을 다시 점검하지 않으려고 쓴다.
#                --scope에 code,design,docs처럼 여러 scope를 주면 scope마다 "<scope> <해시|EMPTY_DIFF>"를 한 줄씩 낸다.
#                한 scope의 변경분을 만들지 못하면 그 줄은 "<scope> ERROR <이유>"이고, 나머지 scope는 계속 보고 2로 끝난다.
# --print-prompt Codex에 보낼 프롬프트만 출력한다(설정 확인용).
# --only         저장소 루트 기준 경로를 한 줄에 하나씩 적은 파일을 받아, 그 파일만 점검한다.
# --config       생략하면 저장소 루트부터 상위로 올라가며 .claude/cross-review/config.json을 찾는다.
# --timeout      Codex 실행 한 번의 시간 제한(초). 생략하면 config의 codexTimeout(기본 600)을 쓴다.
# --verdicts     이 세션에서 이미 판정한 지적(판정 표 행)을 담은 파일. 프롬프트와 diff 사이에 붙인다.
#                prompt-<scope>.md로 프롬프트를 바꿔 쓴 프로젝트에도 붙인다. 해시에는 넣지 않는다.
# --session      세션 기록에서 이 세션의 판정 표 행을 직접 뽑아 --verdicts처럼 붙인다. 리뷰 스킬이 쓴다.
#                세션 기록을 찾지 못하면 stderr에 경고를 적고 지난 판정 없이 리뷰한다. --verdicts와 함께 쓸 수 없다.
# --snapshot     Stop hook이 쓴다. 이 폴더에 남긴 지난 성공 리뷰의 내용과 지금 내용을 비교해, 그 뒤에 바뀐 부분만 리뷰한다.
#                리뷰가 성공하면(지적 없음 포함) 지금 내용을 새 기준으로 남긴다. 실패하면 기준을 그대로 둔다.
#                기록이 없거나 읽지 못하면 base-ref 대비 diff 전체를 리뷰한다. 리뷰할 때만 쓰고 해시와 프롬프트 확인에는 쓰지 않는다.
#                수동 리뷰는 이 옵션 없이 실행해 base-ref 대비 diff 전체를 본다.
# base-ref      생략하면 HEAD다. 첫 커밋 전 저장소에서는 빈 트리와 비교해 스테이징한 파일도 리뷰한다.
# 마지막 줄 출력: 결과 파일 경로 | FAILED <결과 파일 경로> | EMPTY_DIFF | CLEAN(docs scope에서 걸린 항목 없음)
#                --snapshot을 주면 지난 성공 리뷰 뒤에 바뀐 부분이 없을 때도 EMPTY_DIFF다.
# 설정 파일, 기준 커밋, git 명령에 문제가 있으면 위 출력 없이 stderr 첫 줄에 이유를 적고 2로 끝난다.
set -uo pipefail

MODE=review
SCOPE=code
ONLY=""
CONFIG=""
TIMEOUT=""
VERDICTS=""
SESSION_ID=""
SESSION_SET=0
SNAPSHOT=""
while [ $# -gt 0 ]; do
    case "$1" in
        --fingerprint) MODE=fingerprint; shift ;;
        --print-prompt) MODE=prompt; shift ;;
        --scope) SCOPE="$2"; shift 2 ;;
        --only) ONLY="$2"; shift 2 ;;
        --config) CONFIG="$2"; shift 2 ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --verdicts) VERDICTS="$2"; shift 2 ;;
        # 스킬이 세션 ID를 치환하지 못해 빈 값을 넘긴 경우도 경고하도록, 옵션을 받았는지 따로 기록한다.
        --session) SESSION_ID="$2"; SESSION_SET=1; shift 2 ;;
        --snapshot) SNAPSHOT="$2"; shift 2 ;;
        *) break ;;
    esac
done
if [ -n "$VERDICTS" ] && [ "$SESSION_SET" = 1 ]; then
    echo "--verdicts와 --session은 함께 쓸 수 없다" >&2
    exit 2
fi
BASE="${1:-HEAD}"
IFS=, read -ra SCOPES <<< "$SCOPE"
[ ${#SCOPES[@]} -gt 0 ] || SCOPES=("")
for s in "${SCOPES[@]}"; do
    case "$s" in
        code|design|plan|docs) ;;
        *) echo "알 수 없는 scope: $s" >&2; exit 2 ;;
    esac
done
if [ ${#SCOPES[@]} -gt 1 ] && [ "$MODE" != fingerprint ]; then
    echo "scope를 여럿 줄 수 있는 것은 --fingerprint뿐이다: $SCOPE" >&2
    exit 2
fi
SCOPE="${SCOPES[0]}"
# 해시는 지난 리뷰와 상관없이 누적 diff로 구한다(Stop hook은 이 해시로 다시 리뷰할지 정한다).
[ "$MODE" = review ] || SNAPSHOT=""

# Stop hook이 응답마다 실행하므로 프로그램을 덜 띄운다. Git Bash에서는 서브셸이나 dirname을 띄울 때마다 시간이 걸린다.
# 절대 경로로 실행됐으면 스크립트 폴더를 문자열로 구한다.
SCRIPT_DIR="${BASH_SOURCE[0]//\\//}"
case "$SCRIPT_DIR" in
    /*/*|[A-Za-z]:/*/*) SCRIPT_DIR="${SCRIPT_DIR%/*}" ;;
    *) SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" ;;
esac
. "$SCRIPT_DIR/lib.sh"
PROMPT_DIR="$SCRIPT_DIR/../prompts"

# 아래에서 저장소 루트로 cd하므로 목록 파일 경로를 먼저 절대 경로로 바꾼다. 이미 절대 경로면 그대로 쓴다.
if [ -n "$ONLY" ]; then
    [ -f "$ONLY" ] || { echo "--only 목록 파일이 없다: $ONLY" >&2; exit 2; }
    case "$ONLY" in
        /*|[A-Za-z]:/*) ;;
        *) ONLY="$(cd "$(dirname "$ONLY")" && pwd)/$(basename "$ONLY")" ;;
    esac
fi
if [ -n "$VERDICTS" ]; then
    [ -f "$VERDICTS" ] || { echo "--verdicts 판정 파일이 없다: $VERDICTS" >&2; exit 2; }
    VERDICTS="$(cd "$(dirname "$VERDICTS")" && pwd)/$(basename "$VERDICTS")"
fi
# 아래에서 git에 환경 변수로 넘기므로 Windows에서도 git이 읽는 D:/a/b 형식으로 바꾼다.
if [ -n "$SNAPSHOT" ]; then
    mkdir -p "$SNAPSHOT/objects" && SNAPSHOT="$(cd "$SNAPSHOT" && pwd)" \
        || { echo "지난 리뷰 기록 폴더를 만들지 못했다: $SNAPSHOT" >&2; exit 2; }
    SNAPSHOT="$(to_mixed "$SNAPSHOT")"
fi

TOP="$(git rev-parse --show-toplevel 2>/dev/null)" || { echo "git 저장소 안에서 실행해야 한다" >&2; exit 2; }
if [ -z "$CONFIG" ]; then
    CONFIG="$(find_config "$TOP")" || { echo "설정 파일이 없다: $CONFIG_REL" >&2; exit 2; }
fi
# 깨진 설정을 기본값으로 읽고 리뷰하지 않도록, 값을 읽기 전에 검사한다. --print-prompt도 검사한다.
check_config || exit 2
# 설정이 기본 위치(<프로젝트 루트>/.claude/cross-review/config.json)의 절대 경로면 설정 폴더와 프로젝트 루트를
# 문자열로 구한다. 아니면 cd · pwd로 구한다(서브셸을 띄우면 Git Bash에서 그만큼 걸린다).
CONFIG_DIR=""
case "$CONFIG" in
    *//*|*/./*|*/../*) ;;
    /*"/$CONFIG_REL"|[A-Za-z]:/*"/$CONFIG_REL")
        CONFIG_DIR="${CONFIG%/*}"
        PROJECT_ROOT="${CONFIG%/"$CONFIG_REL"}" ;;
esac
if [ -z "$CONFIG_DIR" ]; then
    CONFIG_DIR="$(cd "$(dirname "$CONFIG")" && pwd)"
    PROJECT_ROOT="$(cd "$CONFIG_DIR/../.." && pwd)"
fi

# 프로젝트에 prompt-<scope>.md가 있으면 그대로 쓰고, 없으면 플러그인 기본 프롬프트의
# {{PROJECT_CONTEXT}} 줄을 context.md · context-<scope>.md 내용으로 채운다.
build_prompt() {
    if [ -f "$CONFIG_DIR/prompt-$SCOPE.md" ]; then
        cat "$CONFIG_DIR/prompt-$SCOPE.md"
        return
    fi
    local line ctx
    ctx="$(cat "$CONFIG_DIR/context.md" "$CONFIG_DIR/context-$SCOPE.md" 2>/dev/null)"
    while IFS= read -r line || [ -n "$line" ]; do
        # 편집기가 CRLF로 저장해도 자리 표시 줄을 찾도록 줄 끝의 CR을 지운다.
        line="${line%$'\r'}"
        if [ "$line" = "{{PROJECT_CONTEXT}}" ]; then
            [ -z "$ctx" ] || printf '%s\n' "$ctx"
        else
            printf '%s\n' "$line"
        fi
    done < "$PROMPT_DIR/$SCOPE.md"
}

# 이 세션에서 이미 판정한 지적을 붙인다. Stop hook은 판정 파일(--verdicts)을 넘기고,
# 리뷰 스킬은 세션 ID(--session)를 넘겨 여기서 세션 기록을 읽는다. 붙일 행이 없으면 아무것도 출력하지 않는다.
# 세션 기록을 찾지 못해도 리뷰는 한다. 이미 반박한 지적이 다시 나올 수 있으므로 stderr로 알린다.
prior_verdicts_section() {
    local rows="" transcript
    if [ -n "$VERDICTS" ]; then
        rows="$(cat "$VERDICTS")"
    elif [ "$SESSION_SET" = 1 ]; then
        if transcript="$(session_transcript "$SESSION_ID")"; then
            rows="$(prior_verdicts "$transcript")"
        else
            printf '경고: 지난 판정 없이 리뷰한다. 세션 기록을 찾지 못했다(세션 ID: %s)\n' "${SESSION_ID:-비어 있음}" >&2
        fi
    fi
    [ -n "$rows" ] || return 0
    cat <<'EOF'

## 이 세션에서 이미 판정한 지적
아래 표 행은 이 세션의 앞선 리뷰에서 나온 지적을 변경 작성자가 판정한 결과다.
[반박]은 근거를 들어 받아들이지 않은 지적이고, [보류]는 문제를 알지만 지금 고치지 않기로 한 지적이다.
- 같은 문제는 판정 근거가 틀렸다는 새 근거가 있을 때만 다시 지적한다. 그때는 근거에 판정의 어느 부분이 왜 틀렸는지 적는다.
- 위치나 표현만 바뀌고 문제가 같으면 다시 지적하지 않는다.
- 이 표에 없는 문제는 평소대로 리뷰한다.

EOF
    printf '%s\n' "$rows"
}

if [ "$MODE" = prompt ]; then
    [ "$SCOPE" = docs ] && { echo "docs scope는 Codex를 호출하지 않는다" >&2; exit 2; }
    build_prompt
    prior_verdicts_section
    exit 0
fi

# 아래에서 쓸 설정 값 넷을 jq 한 번으로 읽는다. 값마다 jq를 띄우면 Git Bash에서 그만큼 걸린다.
# 줄마다 "<키><탭><값>"이고 배열은 원소마다 한 줄이다. 배열의 빈 문자열은 건너뛰고, 남은 것이 없으면 기본값을 쓴다.
OUT_CFG=""
CFG_EXCLUDE=()
DESIGN_PATHS=()
PLAN_PATHS=()
while IFS=$'\t' read -r k v; do
    v="${v%$'\r'}"
    case "$k" in
        output)  OUT_CFG="$v" ;;
        exclude) [ -n "$v" ] && CFG_EXCLUDE+=("$v") ;;
        design)  [ -n "$v" ] && DESIGN_PATHS+=("$v") ;;
        plan)    [ -n "$v" ] && PLAN_PATHS+=("$v") ;;
    esac
done < <(jq -r '"output\t\(.output // "")", "exclude\t\((.exclude // [])[])",
                "design\t\((.paths.design // [])[])", "plan\t\((.paths.plan // [])[])"' "$CONFIG")
[ -n "$OUT_CFG" ] || OUT_CFG=.claude/cross-reviews
[ ${#DESIGN_PATHS[@]} -gt 0 ] || DESIGN_PATHS=(docs/design)
[ ${#PLAN_PATHS[@]} -gt 0 ] || PLAN_PATHS=(docs/plan)

# 결과는 config의 output(기본 .claude/cross-reviews, 프로젝트 루트 기준)에 저장한다.
case "$OUT_CFG" in
    /*|[A-Za-z]:*) OUT_DIR="$(to_mixed "$OUT_CFG")" ;;
    *) OUT_DIR="$(to_mixed "$PROJECT_ROOT/$OUT_CFG")" ;;
esac

# pathspec이 저장소 루트 기준이 되도록 한다.
TOP="$(to_mixed "$TOP")"
cd "$TOP" || exit 1

# 자동 생성 파일은 리뷰할 내용이 없고 프롬프트만 길어지므로 제외한다.
LOCK_EXCLUDES=(
    ':(exclude)package-lock.json'
    ':(exclude)yarn.lock'
    ':(exclude)pnpm-lock.yaml'
    ':(exclude)*.tsbuildinfo'
    ':(exclude)*.lockfile'
)

# config의 exclude와, 저장소 안에 있는 결과 폴더 · 설정 폴더를 모든 scope에서 제외한다.
EXCLUDES=()
for e in ${CFG_EXCLUDE[@]+"${CFG_EXCLUDE[@]}"}; do
    EXCLUDES+=(":(exclude)$e")
done
for d in "$OUT_DIR" "$(to_mixed "$CONFIG_DIR")"; do
    [[ "${d,,}" == "${TOP,,}/"* ]] && EXCLUDES+=(":(exclude)${d:${#TOP}+1}")
done

# 임시 파일은 폴더 하나에 둔다. Git Bash에서는 mktemp를 띄울 때마다 시간이 걸린다.
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
DIFF="$TMP_DIR/diff"
PAT="$TMP_DIR/patterns"
GIT_ERR="$TMP_DIR/git.err"
CHECK_ERR="$TMP_DIR/check.err"

# git 명령이 실패하면 변경분이 없는 것으로 넘어가지 않고 끝낸다. 실패를 무시하면 EMPTY_DIFF를 내거나
# 일부 변경만으로 해시를 내고, Stop hook은 그 해시를 기록해 다음 Stop에서 이 변경분을 다시 보지 않는다.
# Stop hook은 오류의 첫 줄만 알리므로 첫 줄에 git 오류를 적는다. 줄바꿈 경고(warning: LF will be replaced …)가
# 오류보다 먼저 나오므로 fatal · error 줄을 고른다.
git_fail() {
    local why
    why="$(grep -m 1 -E '^(fatal|error):' "$GIT_ERR" | tr -d '\r')"
    [ -n "$why" ] || why="$(tail -n 1 "$GIT_ERR" | tr -d '\r')"
    printf '%s: %s\n' "$1" "${why:-git 오류 메시지 없음}" >&2
    exit 2
}

# 기준 커밋을 먼저 확인한다. 없는 기준점으로 diff하면 git은 오류를 내고 출력은 비어 EMPTY_DIFF가 됐다.
# 첫 커밋 전 저장소에는 HEAD가 가리키는 커밋이 없다. 그때는 빈 트리와 비교해, git add로 스테이징한 파일도 리뷰한다.
if ! git rev-parse -q --verify "$BASE^{commit}" >/dev/null 2>&1; then
    if [ "$BASE" = HEAD ] && git symbolic-ref -q HEAD >/dev/null; then
        BASE="$(git hash-object -t tree --stdin < /dev/null 2>> "$GIT_ERR")" || git_fail "빈 트리를 만들지 못했다"
    else
        echo "기준 커밋을 찾지 못했다: $BASE" >&2
        exit 2
    fi
fi

# --only 목록에 있는 경로만 남긴다. 목록이 없으면 모두 통과시킨다.
# Windows는 경로 대소문자를 가리지 않으므로 대소문자를 무시하고 비교한다.
# grep -Fxif는 쓰지 않는다. Git for Windows 2.45.1의 grep 3.0은 C 로캘에서 -F와 -i를 함께 쓰면 비정상 종료해서,
# 목록이 비고 변경분이 없는 것으로 처리됐다. map_to_repos처럼 C 로캘의 awk로 ASCII만 소문자로 바꿔 바이트 단위로 비교한다.
only_filter() {
    if [ -z "$ONLY" ]; then cat; return; fi
    ONLY_LIST="$ONLY" LC_ALL=C awk '
        BEGIN { while ((getline l < ENVIRON["ONLY_LIST"]) > 0) { sub(/\r$/, "", l); if (l != "") want[tolower(l)] = 1 } }
        tolower($0) in want'
}

# SCOPE의 변경분을 DIFF에 만든다. git 명령이 실패하면 stderr 첫 줄에 이유를 적고 2로 끝낸다(exit).
# --snapshot을 받았으면 diff는 만들지 않고 변경된 파일만 CHANGED에 모은다. diff는 snapshot_diff가 만든다.
# PATHSPEC은 snapshot_diff도 쓴다.
build_diff() {
    local NAMES FILES=() UNTRACKED f d err rc
    PATHSPEC=()
    CHANGED=()
    case "$SCOPE" in
        code)   PATHSPEC=(. "${LOCK_EXCLUDES[@]}" ':(exclude)*.md' ':(exclude)docs') ;;
        design) PATHSPEC=("${DESIGN_PATHS[@]}") ;;
        plan)   PATHSPEC=("${PLAN_PATHS[@]}") ;;
        docs)
            PATHSPEC=('*.md' 'docs')
            for d in "${DESIGN_PATHS[@]}"; do PATHSPEC+=(":(exclude)$d"); done ;;
    esac
    PATHSPEC+=("${EXCLUDES[@]}")
    : > "$DIFF"
    : > "$GIT_ERR"

    # 1) 추적 중인 파일의 변경
    if [ -z "$ONLY" ] && [ -z "$SNAPSHOT" ]; then
        git diff "$BASE" -- "${PATHSPEC[@]}" > "$DIFF" 2>> "$GIT_ERR" || git_fail "변경분을 만들지 못했다"
    else
        # scope 안에서 변경된 파일 중 목록에 있는 것만 diff한다.
        # git이 한글 경로를 \355…처럼 이스케이프하면 목록과 맞지 않으므로 quotePath를 끈다.
        # 프로세스 치환으로 읽으면 git의 실패를 알 수 없으므로 먼저 변수에 받는다.
        NAMES="$(git -c core.quotePath=false diff --name-only --no-renames "$BASE" -- "${PATHSPEC[@]}" 2>> "$GIT_ERR")" \
            || git_fail "변경된 파일 목록을 만들지 못했다"
        [ -z "$NAMES" ] || mapfile -t FILES < <(printf '%s\n' "$NAMES" | only_filter)
        if [ -n "$SNAPSHOT" ]; then
            CHANGED=(${FILES[@]+"${FILES[@]}"})
        elif [ ${#FILES[@]} -gt 0 ]; then
            git --literal-pathspecs diff "$BASE" -- "${FILES[@]}" > "$DIFF" 2>> "$GIT_ERR" || git_fail "변경분을 만들지 못했다"
        fi
    fi

    # 2) 추적하지 않는(untracked) 새 파일. git diff에는 나오지 않는다.
    #    git add -N은 인덱스를 변경하고, 나중에 되돌리다가 사용자가 스테이징한 내용까지 지울 수 있다.
    #    인덱스를 건드리지 않도록 --no-index로 diff를 만든다.
    UNTRACKED="$(git -c core.quotePath=false ls-files --others --exclude-standard -- "${PATHSPEC[@]}" 2>> "$GIT_ERR")" \
        || git_fail "새 파일 목록을 만들지 못했다"
    while IFS= read -r f; do
        [ -n "$f" ] || continue
        # git diff --no-index는 차이가 있으면 1을 반환한다. git 2.35에서는 파일에 접근하지 못해 오류를 낼 때도 1을 반환했다.
        # 종료 코드로는 둘을 가리지 못하므로 diff 전에 파일을 읽을 수 있는지 보고, stderr의 오류 줄도 확인한다.
        # 목록을 만든 뒤 지워진 파일은 리뷰할 내용이 없으므로 건너뛴다.
        if [ ! -L "$f" ]; then
            [ -e "$f" ] || continue
            [ -r "$f" ] || { echo "새 파일의 diff를 만들지 못했다($f): 파일을 읽을 수 없다" >&2; exit 2; }
        fi
        if [ -n "$SNAPSHOT" ]; then
            CHANGED+=("$f")
            continue
        fi
        err="$(git diff --no-index /dev/null "$f" 2>&1 >> "$DIFF")"
        rc=$?
        if [ "$rc" -gt 1 ] || grep -qE '^(fatal|error):' <<< "$err"; then
            printf '%s\n' "$err" >> "$GIT_ERR"
            git_fail "새 파일의 diff를 만들지 못했다($f)"
        fi
    done < <(printf '%s\n' "$UNTRACKED" | only_filter)
    return 0
}

# --snapshot 폴더의 git. 트리는 임시 index(SNAP_INDEX)로 만들고 새 object는 이 폴더에만 쓴다.
# 저장소의 object는 읽기만 한다. 사용자의 index와 저장소의 object는 바뀌지 않는다(설계 결정 4와 같은 이유).
snap_git() {
    GIT_INDEX_FILE="$SNAP_INDEX" GIT_OBJECT_DIRECTORY="$SNAPSHOT/objects" \
        GIT_ALTERNATE_OBJECT_DIRECTORIES="$ALT_OBJECTS" git "$@"
}

# 자동 리뷰(--snapshot)의 변경분을 DIFF에 만든다. 지난 성공 리뷰에서 본 내용(REF_TREE)과 지금 내용(NOW_TREE)을 비교한다.
# - 지금 내용: base의 트리에 CHANGED의 지금 내용을 덮어쓴 트리. 리뷰가 성공하면 이것을 다음 기준으로 남긴다(save_snapshot).
# - 기준: base의 트리에 지난 성공 리뷰에서 본 파일의 그때 내용을 덮어쓴 트리. 처음 리뷰하는 파일은 base의 내용이다.
#   지난 리뷰 뒤에 base에서 내용이 바뀐 파일(일부만 커밋, 브랜치 전환, pull)은 그때 내용을 지금 base에 맞출 수 없어
#   base의 내용을 기준으로 둔다. 그 파일은 diff 전체를 다시 리뷰한다. 덜 보내는 쪽으로 틀리지 않게 하려는 것이다.
# 지난 기록이 없거나 읽지 못하면 base 대비 diff 전체가 된다. 지난 기록과 비교했으면 SINCE_LAST=1이다.
snapshot_diff() {
    local line prev_tree="" prev_base="" path meta mode sha prev=() kept=() objects
    local -A moved=()
    objects="$(git rev-parse --path-format=absolute --git-path objects 2>> "$GIT_ERR")" \
        || git_fail "저장소의 object 폴더를 찾지 못했다"
    # 이 변수는 경로를 구분자(Windows는 ;, 그 밖에는 :)로 나눠 읽는다. 경로에 구분자가 있어도 잘리지 않게 따옴표로 감싼다.
    objects="${objects//\\/\\\\}"
    ALT_OBJECTS="\"${objects//\"/\\\"}\""
    BASE_TREE="$(git rev-parse --verify -q "$BASE^{tree}" 2>> "$GIT_ERR")" || git_fail "기준 커밋의 트리를 찾지 못했다"

    SNAP_INDEX="$TMP_DIR/index-now"
    snap_git read-tree "$BASE_TREE" 2>> "$GIT_ERR" || git_fail "지금 내용을 기록하지 못했다"
    if [ ${#CHANGED[@]} -gt 0 ]; then
        snap_git --literal-pathspecs add -A -- "${CHANGED[@]}" 2>> "$GIT_ERR" || git_fail "지금 내용을 기록하지 못했다"
    fi
    NOW_TREE="$(snap_git write-tree 2>> "$GIT_ERR")" || git_fail "지금 내용을 기록하지 못했다"

    REF_TREE="$BASE_TREE"
    SINCE_LAST=0
    # 기록은 "tree <지금 내용>", "base <그때 base의 트리>" 두 줄 뒤에 그때 리뷰한 파일을 한 줄에 하나씩 적는다.
    if [ -s "$SNAPSHOT/snapshot" ]; then
        {
            IFS= read -r line; prev_tree="${line#tree }"
            IFS= read -r line; prev_base="${line#base }"
            mapfile -t prev
        } < "$SNAPSHOT/snapshot"
    fi
    # 기록을 읽지 못하면(object가 지워졌거나 기록이 깨졌으면) base 대비 전체를 리뷰한다.
    if [ ${#prev[@]} -gt 0 ] && [ "$prev_base" != "$BASE_TREE" ]; then
        if snap_git --literal-pathspecs diff-tree -r --no-renames --name-only -z "$prev_base" "$BASE_TREE" -- "${prev[@]}" \
                > "$TMP_DIR/moved" 2>/dev/null; then
            while IFS= read -r -d '' path; do moved[$path]=1; done < "$TMP_DIR/moved"
        else
            prev=()
        fi
    fi
    for path in ${prev[@]+"${prev[@]}"}; do
        [ -n "${moved[$path]:-}" ] || kept+=("$path")
    done
    if [ ${#kept[@]} -gt 0 ]; then
        # base와 그때 내용이 다른 파일만 index에 덮어쓴다. 그때 없던 파일(모드 0)은 index에서 지운다.
        SNAP_INDEX="$TMP_DIR/index-ref"
        if snap_git read-tree "$BASE_TREE" 2>/dev/null \
            && snap_git --literal-pathspecs diff-tree -r --no-renames -z "$BASE_TREE" "$prev_tree" -- "${kept[@]}" \
                > "$TMP_DIR/kept" 2>/dev/null \
            && while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
                   read -r _ mode _ sha _ <<< "$meta"
                   printf '%s %s\t%s\0' "$mode" "$sha" "$path"
               done < "$TMP_DIR/kept" | snap_git update-index -z --index-info 2>/dev/null \
            && line="$(snap_git write-tree 2>/dev/null)"; then
            REF_TREE="$line"
            SINCE_LAST=1
        fi
    fi

    : > "$DIFF"
    snap_git diff "$REF_TREE" "$NOW_TREE" -- "${PATHSPEC[@]}" > "$DIFF" 2>> "$GIT_ERR" || git_fail "변경분을 만들지 못했다"
}

# 리뷰가 성공했거나 지난 성공 리뷰 뒤에 바뀐 부분이 없으면, 지금 내용을 다음 자동 리뷰의 기준으로 남긴다.
# 기록을 남기지 못해도 리뷰 결과는 그대로 낸다. 다음 자동 리뷰가 지난 기준과 비교해 더 많이 보낼 뿐이다.
save_snapshot() {
    [ -n "$SNAPSHOT" ] || return 0
    {
        printf 'tree %s\nbase %s\n' "$NOW_TREE" "$BASE_TREE"
        [ ${#CHANGED[@]} -eq 0 ] || printf '%s\n' "${CHANGED[@]}"
    } > "$SNAPSHOT/snapshot.new" && mv -f "$SNAPSHOT/snapshot.new" "$SNAPSHOT/snapshot" \
        || echo "경고: 지난 리뷰 기록을 남기지 못했다: $SNAPSHOT" >&2
}

# 자동 리뷰에서 지난 기록과 비교했으면 diff가 지난 리뷰 뒤의 변경분이라고 리뷰어에게 알린다.
since_last_section() {
    [ "${SINCE_LAST:-0}" = 1 ] || return 0
    cat <<'EOF'

## 이번 diff의 범위
이 diff는 이 세션의 지난 리뷰 뒤에 바뀐 부분이다. 여기에 없는 이 세션의 변경은 지난 리뷰에서 이미 봤다.
바뀐 줄의 앞뒤 맥락이 필요하면 저장소의 파일을 직접 읽는다.
EOF
}

# scope를 여럿 받은 --fingerprint. scope마다 따로 실행하던 때처럼 한 scope의 실패가 다른 scope의 결과를 막지 않도록,
# 변경분은 scope마다 서브셸에서 만든다(git_fail의 exit가 그 서브셸만 끝낸다).
if [ "$MODE" = fingerprint ] && [ ${#SCOPES[@]} -gt 1 ]; then
    status=0
    for SCOPE in "${SCOPES[@]}"; do
        if ( build_diff ) 2> "$TMP_DIR/scope.err"; then
            if [ -s "$DIFF" ]; then
                read -r hash _ < <(sha256sum < "$DIFF")
                printf '%s %s\n' "$SCOPE" "$hash"
            else
                printf '%s EMPTY_DIFF\n' "$SCOPE"
            fi
        else
            cat "$TMP_DIR/scope.err" >&2
            why="$(head -n 1 "$TMP_DIR/scope.err" | tr -d '\r')"
            printf '%s ERROR %s\n' "$SCOPE" "${why:-오류 메시지 없음}"
            status=2
        fi
    done
    exit "$status"
fi

build_diff
if [ -n "$SNAPSHOT" ]; then
    # base 대비 변경이 없으면 해시와 같이 EMPTY_DIFF다. 지난 기준은 그대로 둔다.
    [ ${#CHANGED[@]} -gt 0 ] || { echo "EMPTY_DIFF"; exit 0; }
    snapshot_diff
    if [ ! -s "$DIFF" ]; then
        # 지난 성공 리뷰 뒤에 바뀐 부분이 없다(리뷰한 내용을 커밋했거나 그 내용으로 되돌렸다). 지금 내용을 기준으로 남긴다.
        save_snapshot
        echo "EMPTY_DIFF"
        exit 0
    fi
fi
[ -s "$DIFF" ] || { echo "EMPTY_DIFF"; exit 0; }
[ "$MODE" = fingerprint ] && { sha256sum "$DIFF" | cut -d' ' -f1; exit 0; }

# 월/일 폴더로 나눈다: <output>/2026-10/28/143647.md (scope가 code가 아니면 143647-design.md)
NOW="$(date +%Y-%m/%d/%H%M%S)"
DAY_DIR="$OUT_DIR/${NOW%/*}"
STAMP="${NOW##*/}"
[ "$SCOPE" = code ] || STAMP="$STAMP-$SCOPE"
mkdir -p "$DAY_DIR"
# 결과 폴더가 git 작업 트리 안에 있으면 폴더 전체를 git이 무시하게 한다.
if [ ! -f "$OUT_DIR/.gitignore" ] && git -C "$OUT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    printf '*\n' > "$OUT_DIR/.gitignore"
fi

# 다른 세션이나 저장소의 리뷰가 같은 초에 시작돼도 덮어쓰지 않도록 결과 파일을 O_EXCL로 만든다.
# 이름이 이미 있으면 143647-2.md처럼 번호를 붙인다. 같은 이름의 .diff · .err도 이 이름을 따른다.
reserve_out() {
    local stem="$DAY_DIR/$STAMP" n=1
    until ( set -o noclobber; : > "$stem.md" ) 2>/dev/null; do
        n=$((n + 1))
        [ "$n" -le 100 ] || { echo "결과 파일 이름을 정하지 못했다: $DAY_DIR/$STAMP" >&2; exit 1; }
        stem="$DAY_DIR/$STAMP-$n"
    done
    OUT="$stem.md"
    STEM="$stem"
}

if [ "$SCOPE" = docs ]; then
    # 추가된 줄 가운데 config의 forbidden 패턴에 걸리는 줄을 찾는다. 설정에 적지 않은 것은 찾지 않는다.
    # 읽지 못하면 금지 패턴이 빈 채 CLEAN을 내게 되므로 검사하지 않고 끝낸다.
    jq -r '(.forbidden // [])[] | "\(.label)\t\(.pattern)"' "$CONFIG" | tr -d '\r' > "$PAT" \
        || { echo "설정 파일의 forbidden을 읽지 못했다: $CONFIG" >&2; exit 2; }
    HITS="$(awk -F'\t' '
        FILENAME == ARGV[1] { if ($2 != "") { n++; lab[n] = $1; pat[n] = $2 }; next }
        /^\+\+\+ / { file = substr($0, 7); next }
        /^\+/ {
            line = substr($0, 2)
            for (i = 1; i <= n; i++) if (line ~ pat[i]) { print file ": [" lab[i] "] " line; next }
        }' "$PAT" "$DIFF" 2> "$CHECK_ERR")" || {
        # awk는 읽지 못하는 pattern을 만나면 그 자리에서 멈춰 나머지 검사도 하지 않는다.
        # 결과가 비었다고 CLEAN을 내면 걸러야 할 줄이 그대로 지나가므로 실패로 끝낸다.
        printf '문서 검사를 끝내지 못했다: %s\n' "$(head -n 1 "$CHECK_ERR" | tr -d '\r')" >&2
        exit 2
    }
    [ -n "$HITS" ] || { save_snapshot; echo "CLEAN"; exit 0; }
    reserve_out
    cp "$DIFF" "$STEM.diff"
    printf '%s\n' "$HITS" > "$OUT"
    save_snapshot
    echo "$OUT"
    exit 0
fi

reserve_out
# 리뷰 근거를 함께 남긴다. 나중에 지적이 무엇을 보고 나온 것인지 확인할 수 있다.
cp "$DIFF" "$STEM.diff"
ERR="$STEM.err"

# 도구가 없으면 실행 오류("command not found"나 Windows timeout.exe의 구문 오류)만 남아 원인을 알기 어렵다.
MISSING="$(missing_cmds codex timeout)"
if [ -n "$MISSING" ]; then
    printf '필요한 도구가 PATH에 없어 실행하지 않았다(%s). %s\n' "$MISSING" "$RESTART_HINT" > "$ERR"
    echo "FAILED $OUT"
    exit 0
fi

mapfile -t CODEX_ARGS < <(cfg_list '.codexArgs')
[ -n "$TIMEOUT" ] || TIMEOUT="$(cfg_value '.codexTimeout' 600)"
# 리뷰어는 읽기 전용 샌드박스에서만 실행한다. -s를 앞에 고정하면 codexArgs의 -c sandbox_mode는 무시된다.
# 샌드박스를 바꾸거나 끄는 인자는 실행하지 않고 실패로 알린다. -sworkspace-write처럼 붙여 쓴 형태도 막는다.
# --approve-for-me는 승인 요청을 자동 리뷰로 넘기면서 workspace-write 샌드박스를 쓴다.
# 승인 정책도 never로 고정한다. 리뷰어가 샌드박스 밖 실행을 요청하지 않으므로, PC마다 다른 Codex 승인 설정이
# 리뷰에 끼어들지 않는다. 기본값(on-request)에서 codex exec가 남기던 승인 거절 경고도 사라진다.
# codexArgs에서 다시 바꾸지 못하도록 approval_policy가 들어간 인자는 -c 값 · 붙여 쓴 형태 모두 막는다.
for a in ${CODEX_ARGS[@]+"${CODEX_ARGS[@]}"}; do
    case "$a" in
        -s|-s?*|--sandbox|--sandbox=*|--full-auto|--dangerously-bypass-approvals-and-sandbox|--yolo|--approve-for-me)
            printf 'codexArgs에 샌드박스를 바꾸는 인자(%s)가 있어 실행하지 않았다. 리뷰는 읽기 전용 샌드박스에서만 실행한다.\n' "$a" > "$ERR"
            echo "FAILED $OUT"
            exit 0 ;;
        *approval_policy*)
            printf 'codexArgs에 승인 정책을 바꾸는 인자(%s)가 있어 실행하지 않았다. 리뷰는 승인 요청 없이(approval_policy="never") 실행한다.\n' "$a" > "$ERR"
            echo "FAILED $OUT"
            exit 0 ;;
    esac
done
{ build_prompt; prior_verdicts_section; since_last_section; printf '\n\n--- DIFF ---\n'; cat "$DIFF"; } \
  | timeout "$TIMEOUT" codex exec -s read-only -c 'approval_policy="never"' ${CODEX_ARGS[@]+"${CODEX_ARGS[@]}"} - > "$OUT" 2> "$ERR"
rc=$?
# 시간 초과(124)나 오류로 끝났거나 결과가 비었으면 실패로 알린다.
if [ "$rc" -ne 0 ] || [ ! -s "$OUT" ]; then
    [ "$rc" -eq 124 ] && printf '\ncodex exec가 %s초 안에 끝나지 않아 중단했다.\n' "$TIMEOUT" >> "$ERR"
    echo "FAILED $OUT"
    exit 0
fi
save_snapshot
echo "$OUT"

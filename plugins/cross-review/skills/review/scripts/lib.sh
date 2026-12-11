#!/usr/bin/env bash
# stop-hook.sh · session-start.sh · review.sh가 함께 쓰는 함수 모음.
# 함수 안에서 쓰는 CONFIG는 호출하는 스크립트가 정한다.

CONFIG_REL=".claude/cross-review/config.json"

# 경로를 D:/a/b 형식으로 변환한다. MSYS 경로(/d/a/b)와 역슬래시 경로를 모두 받는다.
# Stop hook은 응답마다 실행되는데, Git Bash에서는 cygpath를 띄울 때마다 수십 ms가 걸린다. 이미 D:/a/b 형식이고
# cygpath가 정리할 부분(//, ., ..)이 없으면 드라이브 문자만 대문자로 바꿔 cygpath와 같은 결과를 낸다.
to_mixed() {
    local p="${1//\\//}"
    case "$p" in
        *//*|*/./*|*/../*|*/.|*/..) ;;
        [A-Za-z]:/*) printf '%s\n' "${p^}"; return 0 ;;
    esac
    if command -v cygpath >/dev/null 2>&1; then cygpath -m "$p"; else printf '%s\n' "$p"; fi
}

# 인자로 받은 명령 가운데 PATH에서 찾지 못한 것을 "jq · codex"처럼 한 줄로 출력한다. 모두 있으면 출력하지 않는다.
# timeout은 PATH에 있는지가 아니라 쓸 수 있는지를 본다(timeout_works). 확인할 때 프로그램을 띄우므로 응답마다 부르는 곳에는 넣지 않는다.
missing_cmds() {
    local c out=""
    for c in "$@"; do
        if [ "$c" = timeout ]; then
            timeout_works || out="${out:+$out · }coreutils의 timeout"
        else
            command -v "$c" >/dev/null 2>&1 || out="${out:+$out · }$c"
        fi
    done
    [ -z "$out" ] || printf '%s\n' "$out"
}

# review.sh처럼 "timeout <초> <명령>"으로 실행할 수 있는지 확인한다.
# Windows의 C:\Windows\System32\timeout.exe는 기다리기만 하는 다른 명령이다. PATH에서 Git Bash의 timeout보다
# 앞에 있으면 command -v는 성공하지만, 이렇게 부르면 구문 오류로 바로 끝난다. 그래서 --version 대신 직접 실행해 본다.
timeout_works() {
    timeout 5 true < /dev/null > /dev/null 2>&1
}

# systemMessage JSON을 jq 없이 출력한다. jq가 없다고 알릴 때도 써야 하므로 직접 이스케이프한다.
system_message_raw() {
    local m="$1"
    m="${m//\\/\\\\}"
    m="${m//\"/\\\"}"
    m="${m//$'\r'/}"
    m="${m//$'\n'/\\n}"
    printf '{"systemMessage":"%s"}\n' "$m"
}

# 도구를 설치한 뒤에 할 일. 이미 떠 있는 프로세스는 바뀐 PATH를 물려받지 못한다.
RESTART_HINT="설치한 뒤 Claude Code를 띄운 터미널 앱을 완전히 닫았다 다시 열고 Claude Code를 시작한다"

# 세션을 시작한 디렉터리. hook 입력의 cwd보다 CLAUDE_PROJECT_DIR을 먼저 본다.
project_dir() {
    local dir="${CLAUDE_PROJECT_DIR:-}"
    [ -n "$dir" ] || dir="$(jq -r '.cwd // empty' <<< "$1" | tr -d '\r')"
    [ -n "$dir" ] || dir="$PWD"
    to_mixed "$dir"
}

# 시작 디렉터리부터 상위로 올라가며 설정 파일을 찾아 경로를 출력한다.
# .claude를 .gitignore에 넣은 저장소는 worktree에 .claude가 없으므로, 못 찾으면 본 작업 트리에서도 찾는다.
# hook은 설정이 없는 프로젝트에서도 매번 실행되므로 이 함수가 그 비용을 정한다.
# 상위 폴더는 dirname 대신 문자열로 구한다. Git Bash에서는 dirname을 부를 때마다 프로세스를 새로 띄워 폴더 하나에 수십 ms가 걸렸다.
# 본 작업 트리는 올라오는 길에 .git 파일(worktree 표시)을 지났을 때만 git에 묻는다.
# .git이 폴더인 일반 저장소는 본 작업 트리가 이미 지나온 폴더이므로 git을 실행하지 않는다.
find_config() {
    local start d up common wt=0
    # 절대 경로는 그대로 쓴다. cd · pwd로 정리하면 서브셸을 띄워야 해서, 설정이 없는 프로젝트에서도 그만큼 걸린다.
    case "$1" in
        /*|[A-Za-z]:/*)
            [ -d "$1" ] || return 1
            start="$1"
            [ "$start" = / ] || start="${start%/}" ;;
        *) start="$(cd "$1" 2>/dev/null && pwd)" || return 1 ;;
    esac
    d="$start"
    while :; do
        if [ -f "${d%/}/$CONFIG_REL" ]; then to_mixed "${d%/}/$CONFIG_REL"; return 0; fi
        [ -f "${d%/}/.git" ] && wt=1
        up="${d%/*}"
        [ "$up" != "$d" ] || break
        d="$up"
    done
    [ "$wt" = 1 ] || return 1
    common="$(git -C "$start" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
    common="${common%/}"
    d="${common%/*}"
    if [ -f "$d/$CONFIG_REL" ]; then to_mixed "$d/$CONFIG_REL"; return 0; fi
    return 1
}

# 설정 파일에 둘 수 있는 키와 값의 형식. 값이 null이거나 키가 없으면 기본값을 쓰므로 검사하지 않는다. 모르는 키도 검사하지 않는다.
# 파일을 배열로 읽어(-s) 빈 파일과 JSON 값이 여럿인 파일도 잡는다.
CONFIG_RULES='
def strs: type == "array" and all(.[]; type == "string");
def shown: tojson | if length > 60 then .[:60] + "…" else . end;
def bad($key; v; ok; $want): v | select(. != null and (ok | not)) | "- \($key): \($want)(지금 값: \(shown))";
if length == 0 then "- 파일이 비어 있다. 기본값만 쓰려면 {}를 적는다"
elif length > 1 then "- JSON 값이 \(length)개다. 객체 하나만 둔다"
else .[0] | if type != "object" then "- 최상위 값이 객체가 아니다(지금 값: \(shown))" else
    bad("repos"; .repos; strs; "문자열 배열이어야 한다"),
    bad("stopScopes"; .stopScopes; strs and all(.[]; IN("code", "design", "docs"));
        "\"code\" · \"design\" · \"docs\" 가운데 고른 배열이어야 한다"),
    bad("base"; .base; IN("head", "session"); "\"head\"나 \"session\"이어야 한다"),
    bad("output"; .output; type == "string" and length > 0; "비어 있지 않은 문자열이어야 한다"),
    bad("backlog"; .backlog; type == "string" and length > 0; "비어 있지 않은 문자열이어야 한다"),
    bad("exclude"; .exclude; strs; "문자열 배열이어야 한다"),
    bad("paths"; .paths; type == "object"; "객체여야 한다"),
    bad("paths.design"; .paths | objects | .design; strs; "문자열 배열이어야 한다"),
    bad("paths.plan"; .paths | objects | .plan; strs; "문자열 배열이어야 한다"),
    bad("forbidden"; .forbidden;
        type == "array" and all(.[]; type == "object" and (.label | type) == "string"
                                    and (.pattern | type) == "string" and (.pattern | length) > 0);
        "label과 pattern(비어 있지 않은 문자열)을 가진 객체의 배열이어야 한다"),
    bad("emailCheck"; .emailCheck; type == "boolean"; "true나 false여야 한다"),
    bad("codexArgs"; .codexArgs; strs; "문자열 배열이어야 한다"),
    bad("codexTimeout"; .codexTimeout; type == "number" and . >= 1 and . == floor; "1 이상의 정수(초)여야 한다")
end end'

# 설정 파일을 검사한다. 문제가 있으면 stderr에 적고 1을 반환한다. 설정 값을 읽기 전에 부른다.
# 깨진 설정을 기본값으로 읽고 넘어가면 exclude가 비어 제외하려던 파일이 리뷰 대상에 들어가고,
# docs scope는 금지 패턴과 이메일 검사가 꺼진 채 CLEAN을 낸다.
check_config() {
    local out rc
    # 형식이 맞으면 forbidden의 pattern을 줄마다 "P:"를 붙여 함께 꺼낸다. hook이 응답마다 부르므로 jq를 한 번만 띄운다.
    # pattern은 형식이 맞을 때만 꺼낼 수 있으므로 형식 오류가 있으면 오류만 낸다.
    out="$(jq -rs "[$CONFIG_RULES] as \$errs
        | if (\$errs | length) > 0 then \$errs[]
          else (.[0].forbidden // [])[].pattern | split(\"\n\")[] | \"P:\" + . end" "$CONFIG" 2>&1)"
    rc=$?
    out="${out//$'\r'/}"
    if [ "$rc" -ne 0 ]; then
        printf '설정 파일을 읽지 못했다(%s): %s\n' "$CONFIG" "${out%%$'\n'*}" >&2
        return 1
    fi
    case "$out" in
        ""|P:*) out="$(bad_patterns "$out")" ;;
    esac
    [ -z "$out" ] && return 0
    printf '설정 파일의 값이 잘못됐다(%s)\n%s\n' "$CONFIG" "$out" >&2
    return 1
}

# check_config가 꺼낸 pattern("P:<pattern>" 줄)을 awk 정규식으로 읽어 보고, 읽지 못한 것을 check_config의 형식으로 출력한다.
# docs scope는 모든 pattern과 이메일 검사를 awk 한 번으로 돌린다. 읽지 못하는 pattern이 하나라도 있으면
# awk가 그 자리에서 멈춰 나머지 검사도 하지 않는다.
bad_patterns() {
    local pats="" p bad=()
    while IFS= read -r p; do
        [ "${p:0:2}" = "P:" ] && pats="$pats${p:2}"$'\n'
    done <<< "$1"
    pats="${pats%$'\n'}"
    [ -n "$pats" ] || return 0
    # 보통은 모두 읽히므로 awk 한 번으로 확인하고, 실패했을 때만 하나씩 다시 본다.
    printf '%s\n' "$pats" | awk '{ if ("" ~ $0) n++ }' 2>/dev/null && return 0
    while IFS= read -r p; do
        printf '%s\n' "$p" | awk '{ if ("" ~ $0) n++ }' 2>/dev/null || bad+=("$p")
    done <<< "$pats"
    [ ${#bad[@]} -gt 0 ] || return 0
    # 지금 값은 설정 파일에 적는 형태(JSON 문자열)로 보여 준다. 인자로 넘기면 Git Bash가 /로 시작하는 값을
    # Windows 경로로 바꾸므로 stdin으로 넘긴다.
    printf '%s\n' "${bad[@]}" | jq -rR '"- forbidden: pattern을 awk 정규식으로 읽지 못한다(지금 값: \(tojson))"' | tr -d '\r'
}

# 아래 두 함수는 check_config를 통과한 설정에서 부른다. 형식이 맞으므로 jq가 실패하지 않는다.
# 설정 값을 읽어 출력한다. 값이 없으면 둘째 인자를 기본값으로 출력한다.
cfg_value() {
    local v
    v="$(jq -r "$1 // empty" "$CONFIG" | tr -d '\r')"
    if [ -n "$v" ]; then printf '%s\n' "$v"; else printf '%s\n' "${2:-}"; fi
}

# 설정의 배열을 한 줄에 하나씩 출력한다. 배열이 비었으면 둘째 이후 인자를 기본값으로 출력한다.
cfg_list() {
    local v
    v="$(jq -r "($1 // [])[]" "$CONFIG" | tr -d '\r')"
    if [ -n "$v" ]; then printf '%s\n' "$v"; return; fi
    shift
    [ $# -gt 0 ] && printf '%s\n' "$@"
    return 0
}

# 세션별 상태(점검 대상 목록 · 변경분 해시 · 세션 시작 커밋)를 저장하는 폴더.
state_root() { to_mixed "${CLAUDE_PLUGIN_DATA:-$HOME/.claude/cross-review-data}/state"; }

# 상태 파일 이름. 이름이 같은 저장소가 겹치지 않게 경로 해시를 붙인다.
# Stop hook이 응답마다 부르므로 basename · cut 대신 문자열로 자른다.
repo_key() {
    local name="${1%/}" hash
    name="${name##*/}"
    read -r hash _ < <(printf '%s' "${1,,}" | sha1sum)
    printf '%s-%s\n' "$(printf '%s' "$name" | LC_ALL=C tr -c 'A-Za-z0-9._\n-' '_')" "${hash:0:8}"
}

# 리뷰할 저장소 루트를 출력한다. 세션 디렉터리가 저장소 안이면 그 저장소 하나,
# 아니면 바로 아래에 있는 저장소들이다(config에 repos가 있으면 그 목록만).
candidate_repos() {
    local project="$1" top r d repos
    if top="$(git -C "$project" rev-parse --show-toplevel 2>/dev/null)"; then
        to_mixed "$top"
        return
    fi
    repos="$(cfg_list '.repos')"
    if [ -n "$repos" ]; then
        while IFS= read -r r; do
            [ -e "$project/$r/.git" ] && to_mixed "$project/$r"
        done <<< "$repos"
    else
        for d in "$project"/*/; do
            [ -e "$d.git" ] && to_mixed "${d%/}"
        done
    fi
    return 0
}

# 이 세션(서브에이전트 포함)이 편집 도구로 고친 파일 경로를 세션 기록에서 추출한다.
# Read도 file_path를 받으므로 도구 이름으로 거른다.
edited_paths() {
    local transcript="$1"
    [ -f "$transcript" ] || return 0
    cat "$transcript" "${transcript%.jsonl}"/subagents/*.jsonl 2>/dev/null \
        | grep -hE '"(file_path|notebook_path)"' \
        | jq -rR 'fromjson? | select(.type == "assistant") | .message.content[]?
                  | select(.type == "tool_use" and (.name == "Edit" or .name == "Write" or .name == "NotebookEdit"))
                  | .input.file_path // .input.notebook_path // empty' \
        | tr -d '\r' | tr '\\' '/'
}

# 이 세션에서 Claude가 판정 표에 [반박] · [보류]로 적은 행을 세션 기록에서 추출한다.
# 다음 리뷰 프롬프트에 붙여, 이미 판정한 지적이 같은 세션에서 다시 나오지 않게 한다.
# 같은 행은 마지막 것만 남긴다. 최근 행부터 PRIOR_MAX_ROWS행, PRIOR_MAX_BYTES바이트까지 담고,
# PRIOR_MAX_ROW_BYTES보다 긴 행은 뺀다. 출력은 오래된 행부터다.
# 판정은 Claude의 응답에만 있으므로 서브에이전트 기록은 읽지 않는다.
prior_verdicts() {
    local transcript="$1"
    [ -f "$transcript" ] || return 0
    grep -h -e '\[반박\]' -e '\[보류\]' "$transcript" 2>/dev/null \
        | jq -rR 'fromjson? | select(.type == "assistant") | .message.content[]?
                  | select(.type == "text") | .text' \
        | tr -d '\r' \
        | LC_ALL=C awk -v max_rows="${PRIOR_MAX_ROWS:-30}" -v max_bytes="${PRIOR_MAX_BYTES:-16000}" \
                       -v max_row="${PRIOR_MAX_ROW_BYTES:-1500}" '
            /^[ \t]*\|/ && (index($0, "[반박]") || index($0, "[보류]")) {
                sub(/^[ \t]+/, ""); sub(/[ \t]+$/, "")
                if ($0 in pos) gone[pos[$0]] = 1
                row[++n] = $0; pos[$0] = n
            }
            END {
                for (i = n; i >= 1 && kept < max_rows; i--) {
                    if (gone[i] || length(row[i]) > max_row) continue
                    if (bytes + length(row[i]) + 1 > max_bytes) break
                    bytes += length(row[i]) + 1; out[++kept] = row[i]
                }
                for (i = kept; i >= 1; i--) print out[i]
            }'
}

# 세션 ID로 세션 기록(JSONL) 경로를 찾는다. 리뷰 스킬은 hook과 달리 기록 경로를 입력으로 받지 못한다.
# 기록은 <Claude 설정 폴더>/projects/<작업 폴더 경로로 만든 이름>/<세션 ID>.jsonl에 있다. 이름을 만드는 규칙에
# 기대지 않도록 projects 아래 폴더를 모두 본다. 여럿이면 가장 최근에 바뀐 것을 쓴다.
# 서브에이전트 기록은 한 단계 더 아래에 있어 걸리지 않는다. 찾지 못하면 1을 반환한다.
session_transcript() {
    local id="$1" dir f found=""
    # 경로에 넣는 값이므로 영문자 · 숫자 · `-` · `_`만 받는다(세션 ID는 UUID다).
    case "$id" in ""|*[!A-Za-z0-9_-]*) return 1 ;; esac
    dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
    dir="${dir//\\//}"
    for f in "$dir"/projects/*/"$id".jsonl; do
        [ -f "$f" ] || continue
        if [ -z "$found" ] || [ "$f" -nt "$found" ]; then found="$f"; fi
    done
    [ -n "$found" ] || return 1
    printf '%s\n' "$found"
}

# 판정 표에서 백로그로 표시한 행을 세션 기록에서 추출한다. /cross-review:backlog가 쓴다.
# 칸 하나가 "[보류] 백로그"로 시작하는 표 행만 고른다. 근거 칸에 "백로그"라는 말만 있는 행이나 표 밖의 문장은 고르지 않는다.
# 둘째 인자로 시각(세션 기록의 timestamp 형식)을 주면 그보다 뒤에 쓴 응답의 행만 고른다.
# 같은 행은 마지막 것만 남긴다. 출력은 오래된 행부터다.
backlog_rows() {
    local transcript="$1" since="${2:-}"
    [ -f "$transcript" ] || return 0
    grep -h -e '\[보류\]' "$transcript" 2>/dev/null \
        | jq -rR --arg since "$since" 'fromjson? | select(.type == "assistant")
                  | select($since == "" or (.timestamp // "") > $since)
                  | .message.content[]? | select(.type == "text") | .text' \
        | tr -d '\r' \
        | LC_ALL=C awk -v label="[보류]" -v mark="백로그" '
            /^[ \t]*\|/ {
                n = split($0, cell, "|")
                for (i = 2; i < n; i++) {
                    c = cell[i]; sub(/^[ \t]+/, "", c)
                    if (index(c, label) != 1) continue
                    c = substr(c, length(label) + 1); sub(/^[ \t]+/, "", c)
                    if (index(c, mark) != 1) continue
                    r = $0; sub(/^[ \t]+/, "", r); sub(/[ \t]+$/, "", r)
                    if (r in pos) gone[pos[r]] = 1
                    row[++m] = r; pos[r] = m
                    break
                }
            }
            END { for (i = 1; i <= m; i++) if (!gone[i]) print row[i] }'
}

# 세션 기록에서 가장 늦은 시각을 출력한다. 백로그 정리가 어디까지 봤는지 기록할 때 쓴다.
# 끝의 200줄만 본다. 시각이 없는 줄(설정 · 상태 기록)도 있어서 마지막 줄 하나로 정하지 않고 가장 늦은 시각을 고른다.
last_timestamp() {
    local transcript="$1"
    [ -f "$transcript" ] || return 0
    tail -n 200 "$transcript" \
        | jq -rR 'fromjson? | .timestamp // empty | strings' \
        | tr -d '\r' | LC_ALL=C sort | tail -n 1
}

# 표준 입력의 경로를 저장소별로 나눠 "저장소 루트<TAB>저장소 기준 경로"로 출력한다.
# Windows 경로는 대소문자를 구분하지 않으므로 소문자로 비교한다.
# MSYS의 sed는 UTF-8 로캘에서 한글 경로를 매칭하지 못한 적이 있어, 바이트 단위로 비교하도록 C 로캘에서 실행한다.
map_to_repos() {
    ROOTS="$1" LC_ALL=C awk '
        BEGIN { n = split(ENVIRON["ROOTS"], r, "\n"); for (i = 1; i <= n; i++) lr[i] = tolower(r[i]) "/" }
        {
            lp = tolower($0); best = 0; blen = 0
            for (i = 1; i <= n; i++)
                if (r[i] != "" && index(lp, lr[i]) == 1 && length(lr[i]) > blen) { best = i; blen = length(lr[i]) }
            if (best) print r[best] "\t" substr($0, blen + 1)
        }' | LC_ALL=C sort -u
}

# 보고에 쓸 저장소 이름. 세션 디렉터리 아래에 있으면 상대 경로, 아니면 폴더 이름이다.
repo_label() {
    local root="$1" project="$2"
    if [[ "${root,,}" == "${project,,}/"* ]]; then
        printf '%s\n' "${root:${#project}+1}"
    else
        basename "$root"
    fi
}

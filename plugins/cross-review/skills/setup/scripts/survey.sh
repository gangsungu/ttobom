#!/usr/bin/env bash
# 교차 리뷰 설정 초안에 필요한 사실을 프로젝트에서 모아 출력한다. 파일은 만들거나 고치지 않는다.
# 사용법: survey.sh [프로젝트 폴더]   생략하면 CLAUDE_PROJECT_DIR, 그것도 없으면 현재 폴더
# 비밀 값은 출력하지 않는다. 값이 들어 있는 것으로 보이는 줄의 개수만 센다.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/../../review/scripts/lib.sh"

PROJECT="${1:-${CLAUDE_PROJECT_DIR:-$PWD}}"
[ -d "$PROJECT" ] || { echo "폴더가 없다: $PROJECT" >&2; exit 2; }
PROJECT="$(to_mixed "$(cd "$PROJECT" && pwd)")"
LIMIT=30
VENDOR_RE='(^|/)(node_modules|vendor|bower_components)/'

# 표준 입력을 LIMIT줄까지 출력하고, 넘치면 생략한 줄 수를 알린다. 입력이 없으면 "없음"을 출력한다.
cap() {
    awk -v n="$LIMIT" 'NR <= n { print } END { if (NR == 0) print "  없음"; else if (NR > n) printf "  … 외 %d줄\n", NR - n }'
}

echo "## 프로젝트 폴더"
echo "  $PROJECT"
echo "  설정 파일 위치: $PROJECT/$CONFIG_REL"

echo
echo "## 기존 설정"
if cfg="$(find_config "$PROJECT")"; then
    echo "  $cfg"
    ls -1 "$(dirname "$cfg")" | sed 's/^/  - /'
else
    echo "  없음"
fi

# 리뷰 대상 저장소는 Stop hook과 같은 규칙으로 고른다(config의 repos는 아직 없으므로 보지 않는다).
REPOS=()
if top="$(git -C "$PROJECT" rev-parse --show-toplevel 2>/dev/null)"; then
    REPOS=("$(to_mixed "$top")")
else
    for d in "$PROJECT"/*/; do
        [ -e "$d.git" ] && REPOS+=("$(to_mixed "${d%/}")")
    done
fi

echo
echo "## 저장소"
if [ ${#REPOS[@]} -eq 0 ]; then
    echo "  없음: 프로젝트 폴더가 git 저장소가 아니고, 바로 아래 폴더에도 저장소가 없다"
    exit 0
fi
for r in "${REPOS[@]}"; do
    if [ "${r,,}" = "${PROJECT,,}" ]; then label="(프로젝트 폴더)"; else label="$(repo_label "$r" "$PROJECT")"; fi
    printf -- '- %s: %s\n' "$label" "$r"
    br="$(git -C "$r" branch --show-current 2>/dev/null)"
    printf '  브랜치: %s\n' "${br:-(브랜치 없음)}"
    gd="$(git -C "$r" rev-parse --absolute-git-dir 2>/dev/null)"
    cd_="$(git -C "$r" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
    [ -n "$gd" ] && [ "${gd,,}" != "${cd_,,}" ] && printf '  worktree다. 본 작업 트리: %s\n' "$(to_mixed "$(dirname "$cd_")")"
    n="$(git -C "$r" rev-list --count -n 50 HEAD 2>/dev/null)"
    c="$(git -C "$r" log -n 50 -i --grep='^Co-Authored-By: Claude' --format=%h 2>/dev/null | wc -l | tr -d ' ')"
    printf '  최근 커밋 %s개 중 Co-Authored-By: Claude 꼬리말이 있는 커밋: %s개\n' "${n:-0}" "${c:-0}"
done

echo
echo "## 설정 파일의 git 추적 여부"
if git -C "$PROJECT" rev-parse --show-toplevel >/dev/null 2>&1; then
    if git -C "$PROJECT" check-ignore -q -- "$CONFIG_REL"; then
        echo "  .gitignore에 걸린다. 설정은 커밋되지 않고 이 PC에만 남는다"
    else
        echo "  .gitignore에 걸리지 않는다. 커밋하면 저장소를 받는 사람도 같은 설정으로 리뷰한다"
    fi
else
    echo "  프로젝트 폴더가 저장소 밖이라 설정은 커밋되지 않는다"
fi

FILES="$(mktemp)"
trap 'rm -f "$FILES"' EXIT
for r in "${REPOS[@]}"; do
    if [ "${r,,}" = "${PROJECT,,}" ]; then label="(프로젝트 폴더)"; else label="$(repo_label "$r" "$PROJECT")"; fi
    git -C "$r" -c core.quotepath=off ls-files > "$FILES" 2>/dev/null

    echo
    echo "## [$label] 최상위 폴더(파일 수, 많은 확장자 3개)"
    LC_ALL=C awk -F/ '
        {
            k = (NF > 1) ? $1 "/" : "(루트 파일)"
            e = $NF
            if (index(e, ".") > 1) { sub(/^.*\./, "", e); e = tolower(e) } else e = "-"
            total[k]++; cnt[k SUBSEP e]++
        }
        END {
            for (k in total) {
                split("", used); s = ""
                for (i = 1; i <= 3; i++) {
                    best = ""; bn = 0
                    for (ke in cnt) {
                        split(ke, p, SUBSEP)
                        if (p[1] != k || (p[2] in used)) continue
                        if (cnt[ke] > bn) { bn = cnt[ke]; best = p[2] }
                    }
                    if (best == "") break
                    used[best] = 1; s = s (s == "" ? "" : ", ") best " " bn
                }
                printf "  %s %d개 (%s)\n", k, total[k], s
            }
        }' "$FILES" | LC_ALL=C sort | cap

    # 외부 라이브러리 폴더 안의 파일은 빌드 · 비밀 값 후보에서 뺀다. 하위 프로젝트까지 보도록 깊이 3까지만 출력한다.
    echo
    echo "## [$label] 빌드 · 패키지 파일(깊이 3까지)"
    grep -iE '(^|/)(pom\.xml|build\.gradle(\.kts)?|settings\.gradle(\.kts)?|package\.json|composer\.json|requirements[^/]*\.txt|pyproject\.toml|setup\.py|go\.mod|Cargo\.toml|Gemfile|[^/]*\.csproj|[^/]*\.sln|Dockerfile|docker-compose[^/]*\.ya?ml|compose\.ya?ml)$' "$FILES" \
        | grep -viE "$VENDOR_RE" \
        | awk -F/ 'NF <= 3 { print "  " $0; next } { deep++ } END { if (deep) printf "  (더 깊은 경로 %d개는 생략)\n", deep }' | cap

    # 파일 이름으로 후보를 고르고, 비밀 값이 들어 있는 것으로 보이는 줄을 센다.
    # ${...} 자리 표시는 기본값까지 지우고 센다. 값이 %...% · <...>로 시작하거나 비어 있으면 세지 않는다.
    echo
    echo "## [$label] 비밀 값이 있을 수 있는 파일(git이 추적하는 파일)"
    grep -iE '(^|/)(\.env(\.[^/]*)?|(application|bootstrap)[^/]*\.(properties|ya?ml)|appsettings[^/]*\.json|[^/]*\.(pem|key|p12|pfx|jks|keystore|tfvars)|id_(rsa|dsa|ecdsa|ed25519)|[^/]*(credential|secret)[^/]*\.(json|ya?ml|properties|xml|ini|conf|cfg|toml|txt)|[^/.]*(credential|secret)[^/.]*|\.npmrc|\.pypirc|settings\.xml|(gradle|local)\.properties|wp-config\.php|config\.php|database\.ya?ml)$' "$FILES" \
        | grep -viE '\.(example|sample|template|dist)$|\.(example|sample|template)\.[^/]*$' \
        | grep -viE "$VENDOR_RE" \
        | while IFS= read -r f; do
            if [[ "${f,,}" =~ \.(pem|key|p12|pfx|jks|keystore)$ ]] || [[ "${f,,}" =~ (^|/)id_(rsa|dsa|ecdsa|ed25519)$ ]]; then
                printf '  %s: 키 · 인증서 파일\n' "$f"
            elif [ -f "$r/$f" ]; then
                k="$(sed -E 's/\$\{[^}]*\}//g' "$r/$f" | grep -ciE '(password|passwd|pwd|secret|secret[_-]?key|token|api[_-]?key|access[_-]?key|private[_-]?key|credentials?)["'"'"']?[[:space:]]*[:=][[:space:]]*["'"'"']?[^[:space:]"'"'"'$%{<]')"
                if [ "${k:-0}" -gt 0 ]; then printf '  %s: 값으로 보이는 줄 %s개\n' "$f" "$k"; else echo ZERO; fi
            fi
        done \
        | awk '$0 == "ZERO" { z++; next } { print } END { if (z) printf "  (값으로 보이는 줄이 없는 후보 %d개는 생략)\n", z }' | cap

    # 결과물 폴더는 가장 바깥 것만, 압축 · 소스맵 파일은 최상위 폴더별로 센다.
    echo
    echo "## [$label] 생성 · 빌드 결과물로 보이는 경로(git이 추적하는 파일)"
    LC_ALL=C awk '
        {
            n = split($0, c, "/"); p = ""
            for (i = 1; i < n; i++) {
                p = p (i > 1 ? "/" : "") c[i]
                if (tolower(c[i]) ~ /^(dist|build|out|target|generated|vendor|node_modules|bower_components|\.next|\.nuxt|coverage)$/) { cnt[p "/"]++; next }
            }
            if (tolower(c[n]) ~ /\.min\.(js|css)$|\.(js|css)\.map$/) cnt[(n > 1 ? c[1] "/" : "(루트)") " 안의 압축 · 소스맵 파일"]++
        }
        END { for (k in cnt) printf "  %s %d개\n", k, cnt[k] }' "$FILES" | LC_ALL=C sort | cap

    echo
    echo "## [$label] 문서(*.md)가 있는 폴더"
    LC_ALL=C awk -F/ 'tolower($NF) ~ /\.md$/ { if (NF == 1) k = "(루트)"; else { k = $1; for (i = 2; i < NF && i <= 3; i++) k = k "/" $i; k = k "/" } cnt[k]++ }
        END { for (k in cnt) printf "  %s %d개\n", k, cnt[k] }' "$FILES" | LC_ALL=C sort | cap
done

# 규칙 문서는 git이 무시하는 .claude 안에도 있으므로 파일 시스템에서 찾는다.
echo
echo "## 규칙 · 지침 문서"
find "$PROJECT" -maxdepth 4 \( -name node_modules -o -name .git -o -name dist -o -name build -o -name target -o -name cross-reviews \) -prune -o -type f \
    \( -iname 'CLAUDE.md' -o -iname 'CLAUDE.local.md' -o -iname 'AGENTS.md' -o -iname 'CONTRIBUTING.md' -o -iname '*CONVENTION*.md' \
       -o -iname 'copilot-instructions.md' -o -iname '.cursorrules' -o -path '*/.claude/rules/*.md' -o -path '*/.cursor/rules/*' \) -print 2>/dev/null \
    | awk -v p="$PROJECT/" '{ print "  " (index($0, p) == 1 ? substr($0, length(p) + 1) : $0) }' | LC_ALL=C sort | cap

# 보류한 작업을 적어 두는 파일이 있으면 backlog 키의 후보가 된다. 저장소 밖(세션 폴더의 docs 등)에 둔 경우도 있어 git 추적 목록이 아니라 파일 시스템에서 찾는다.
echo
echo "## 백로그로 보이는 파일"
find "$PROJECT" -maxdepth 4 \( -name node_modules -o -name .git -o -name dist -o -name build -o -name target -o -name cross-reviews \) -prune -o -type f \
    \( -iname 'BACKLOG*.md' -o -iname 'TODO.md' -o -iname '*백로그*.md' \) -print 2>/dev/null \
    | awk -v p="$PROJECT/" '{ print "  " (index($0, p) == 1 ? substr($0, length(p) + 1) : $0) }' | LC_ALL=C sort | cap

# hook은 Claude Code 프로세스의 PATH로 실행되고, 이 스크립트도 같은 PATH로 실행된다.
# 여기서 찾지 못한 도구는 hook에서도 찾지 못하므로, 설정하기 전에 알린다.
echo
echo "## 필요한 도구"
for c in jq sha1sum sha256sum codex timeout; do
    if ! p="$(command -v "$c" 2>/dev/null)"; then
        echo "  $c: 없음(PATH에서 찾지 못했다)"
    elif [ "$c" = timeout ] && ! timeout_works; then
        # Windows의 System32\timeout.exe처럼 이름만 같은 명령이 먼저 잡힌 경우다.
        echo "  $c: $p(coreutils의 timeout이 아니어서 쓸 수 없다)"
    else
        echo "  $c: $p"
    fi
done
exit 0

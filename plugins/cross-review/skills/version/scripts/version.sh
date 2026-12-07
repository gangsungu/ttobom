#!/usr/bin/env bash
# 이 세션이 불러온 플러그인 사본의 버전과 경로를 출력한다.
# 새 PC에서는 도구를 설치하기 전에도 버전을 확인해야 하므로 jq 없이 plugin.json을 읽는다.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
MANIFEST="$ROOT/.claude-plugin/plugin.json"
# Git Bash에서는 Windows 경로(C:/...)로 보여 준다.
SHOWN="$(cd "$ROOT" && { pwd -W 2>/dev/null || pwd; })"

# 한 줄로 줄인 JSON과 CRLF 파일에서도 값만 꺼낸다.
manifest_str() {
    sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" "$MANIFEST" 2>/dev/null | head -n 1
}

VERSION="$(manifest_str version)"
if [ -z "$VERSION" ]; then
    echo "플러그인 버전을 읽지 못했다: $SHOWN/.claude-plugin/plugin.json" >&2
    exit 1
fi
NAME="$(manifest_str name)"

printf '%s %s\n설치 경로: %s\n' "${NAME:-cross-review}" "$VERSION" "$SHOWN"

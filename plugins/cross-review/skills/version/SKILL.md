---
name: version
description: 이 세션이 불러온 cross-review 플러그인의 버전과 설치 경로를 출력한다
disable-model-invocation: true
allowed-tools: Bash(bash ${CLAUDE_SKILL_DIR}/scripts/version.sh)
---

## 절차
1. `bash ${CLAUDE_SKILL_DIR}/scripts/version.sh`를 실행한다.
2. 출력한 두 줄(이름 · 버전, 설치 경로)을 그대로 보여 준다. 실패하면 오류 메시지를 그대로 보여 준다.
3. 사용자가 묻지 않았으면 갱신 방법 같은 설명을 덧붙이지 않는다.

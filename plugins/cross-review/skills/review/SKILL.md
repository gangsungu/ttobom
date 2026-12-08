---
name: review
description: Codex CLI로 현재 변경분을 교차 리뷰하고 지적 사항을 수용 · 반박 · 보류로 분류한다
argument-hint: "[--scope code|design|plan|docs] [base-ref]"
disable-model-invocation: true
allowed-tools: Bash(bash ${CLAUDE_SKILL_DIR}/scripts/review.sh *) Read
---

## 절차
1. 리뷰할 git 저장소 루트에서 `bash ${CLAUDE_SKILL_DIR}/scripts/review.sh $ARGUMENTS`를 실행한다.
   세션 디렉터리 아래에 저장소가 여럿이면(BE · FE 분리 등) 변경이 있는 저장소마다 실행한다.
   실행에 몇 분이 걸리므로 타임아웃을 넉넉히 주거나 백그라운드로 실행하고 끝날 때까지 기다린다.
   - 기본은 코드만 리뷰한다(`*.md` · `docs/` 제외).
   - `--scope design`: 설계 문서를 코드와 대조한다.
   - `--scope docs`: 그 밖의 문서에서 금지 항목만 찾는다. 문서에는 열린 리뷰를 맡기지 않는다.
   - `--scope plan`: 계획서를 코드 · 설계 문서 · 진행 이력과 대조한다. Stop hook에서는 실행하지 않으므로 계획서를 확정하기 전에 직접 실행한다.
   - "설정 파일이 없다"가 나오면 `.claude/cross-review/config.json`이 필요하고 `/cross-review:setup`으로 만들 수 있다고 알린 뒤 멈춘다.
   - "설정 파일을 읽지 못했다"나 "설정 파일의 값이 잘못됐다"가 나오면 메시지를 그대로 보여 주고, 설정 파일을 고쳐야 리뷰할 수 있다고 알린 뒤 멈춘다. 설정 파일은 고치지 않는다.
   - "기준 커밋을 찾지 못했다"나 "…를 만들지 못했다"가 나오면 변경분을 만들지 못한 것이다. 변경분이 없다고 보고하지 말고, 메시지를 그대로 보여 준 뒤 멈춘다.
2. 출력이 `EMPTY_DIFF`면 변경분이 없다고 보고하고 멈춘다.
   `FAILED <경로>`면 같은 이름의 `.err`를 읽어 실패 원인(시간 초과, 인증 만료, `codexArgs`의 샌드박스 · 승인 정책 인자 등)을 보고하고 멈춘다.
   아니면 출력된 경로의 리뷰 파일을 읽는다. 같은 이름의 `.diff`는 리뷰 근거(지적이 무엇을
   보고 나왔는지 확인용)다.
3. 각 지적 사항을 표로 정리한다: 항목 / 판정([수용]|[반박]|[보류]) / 근거 1~2문장.
   Codex가 도메인을 모르고 지적한 항목은 반박하되 왜 아닌지 적는다.
   design · plan scope는 불일치마다 문서와 대조 대상 중 어느 쪽을 고칠지 판정한다.
4. 코드는 수정하지 않는다. 승인된 항목만 다음 턴에서 고친다.

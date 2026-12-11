# 2026-12-07 저장소 점검

README, 셸 스크립트 5개, 프롬프트, 설정 예시와 hook 구성을 점검했다. 재현은 Git Bash의 임시 저장소에서 했고, 실제 Codex 호출과 Claude Code hook 연동은 실행하지 않았다. 셸 스크립트 5개는 모두 `bash -n` 구문 검사를 통과했다.

아래 항목은 점검할 때 모두 해결하지 않은 상태였다. 해결한 항목은 우선도 칸에 표시하고, 해결 방법은 [해결한 한계](../limitations.md#해결한-한계)에 적었다. 번호는 [한계와 로드맵](../limitations.md)의 번호와 이어진다.

| # | 우선도 | 보완 사항 | 확인 방법 | 개선 방향 |
|---|---|---|---|---|
| 19 | 높음(해결) | 잘못된 JSON 설정을 읽어도 기본값으로 계속 진행한다 | 문법이 깨진 설정에서 `jq` 오류가 나도 fingerprint가 생성되는 것을 재현했다. docs scope에서는 이메일 검사까지 꺼져, 실제 주소가 있어도 `CLEAN`을 반환했다 | 실행 전에 JSON 문법과 필드 타입을 검증하고, 설정 읽기에 실패하면 리뷰를 중단한다 |
| 20 | 높음(해결) | Git 오류를 변경 없음으로 처리한다 | 수정된 추적 파일이 있는 저장소에서 기준점을 `INVALID_REF`로 주자 Git 오류 뒤 `EMPTY_DIFF`, 종료 코드 0을 반환했다. 첫 커밋 전 저장소에서 `git add`만 한 파일도 `EMPTY_DIFF`로 끝났다 | diff 생성 명령의 종료 코드를 검사하고 실패를 상위 호출자에게 전달한다 |
| 21 | 중간(해결) | 문서 검사 실패를 지적 없음으로 처리한다 | `forbidden.pattern`을 `[`로 두자 `awk`가 잘못된 정규식으로 중단됐지만 `CLEAN`을 반환했다. 함께 둔 `AKIA…` 패턴도 검사하지 못했다 | 검사가 성공했을 때만 빈 결과를 `CLEAN`으로 처리한다 |
| 22 | 중간(해결) | 예시 이메일과 같은 줄의 실제 이메일을 놓친다 | `user@example.com and employee@company.org`는 `CLEAN`이지만 실제 주소만 남기면 탐지됐다. 같은 줄에 `a@b.com`이 있어도 실제 주소를 놓쳤다 | 주소를 각각 추출한 뒤 예시 도메인을 제외한다 |
| 23 | 낮음 | 설정이나 프롬프트를 바꿔도 동일 diff는 재검사하지 않는다 | 코드 흐름 확인. fingerprint는 diff만 해시하고, Stop hook은 이전 해시와 같으면 건너뛴다 | 유효 설정과 프롬프트도 fingerprint에 포함한다 |
| 24 | 낮음(해결) | 자동 회귀 테스트와 CI가 없다 | 저장소 파일 구성 확인 | 오류 처리, 재시도, worktree 설정 탐색과 기존 수정 사례를 재현 가능한 테스트로 남긴다 |
| 25 | 낮음(해결) | 수동 리뷰 스킬에 `CLEAN` 처리 안내가 없다 | 스크립트는 `CLEAN`을 반환하지만 스킬은 `EMPTY_DIFF`와 `FAILED` 외의 출력을 파일 경로로 읽도록 안내한다 | `CLEAN`이면 지적 없음으로 보고하고 종료하도록 절차에 명시한다 |
| 26 | 낮음(해결) | 필수 도구 `timeout`의 안내와 사전 점검이 빠져 있다 | 실행 코드는 `timeout`을 쓰지만 설치 문서의 요구 사항과 도구 검사 목록에는 없다 | 요구 사항과 설정 조사 · hook의 필요한 도구 검사에 반영한다 |

## 구현 위치와 주의할 점

- **설정 검증(19):** [`lib.sh`](../../plugins/cross-review/skills/review/scripts/lib.sh)의 `cfg_value` · `cfg_list`는 `jq` 오류를 호출자에게 전달하지 않는다. 이때 `exclude`도 빈 목록으로 처리될 수 있어, 제외하려던 파일이 리뷰 대상에 포함될 위험이 있다. docs scope는 [`review.sh`](../../plugins/cross-review/skills/review/scripts/review.sh)에서 `forbidden` · `emailCheck`를 `jq`로 직접 읽는데, 여기서도 실패를 확인하지 않는다. 설정이 깨지면 금지 패턴은 비고 이메일 검사는 꺼진다. 잘못된 설정을 기본값으로 대체하지 않아야 한다.
- **Git 오류 처리(20):** [`review.sh`](../../plugins/cross-review/skills/review/scripts/review.sh)의 diff 생성과 파일 목록 수집에서 실패를 확인해야 한다. 새 파일이 섞이면 추적 파일의 diff 생성에 실패해도 새 파일만으로 리뷰할 수 있다. Stop hook은 기준점으로 `HEAD`나 조상으로 확인한 세션 시작 커밋만 쓰므로, `INVALID_REF` 같은 오류는 주로 수동 실행에서 생긴다. 다만 첫 커밋 전 저장소에는 `HEAD`가 없어서, Stop hook에서도 스테이징한 파일이 아무 메시지 없이 빠진다. `git diff --no-index`는 차이가 있으면 1을 반환한다. git 2.35에서는 파일에 접근하지 못해 `error: Could not access`를 낼 때도 1을 반환했다. 종료 코드만으로는 둘을 구분할 수 없으므로, stderr를 함께 보거나 diff 전에 파일을 읽을 수 있는지 확인한다. 기존 해결 항목 8은 출력이 비었을 때만 감지하므로, `EMPTY_DIFF`나 일부 변경의 해시가 반환되는 이 경우는 잡지 못한다.
- **문서 검사(21 · 22):** 같은 스크립트의 `HITS` 계산에서는 `awk` 종료 상태를 확인하지 않고 결과 문자열만 본다. 패턴 하나가 잘못되면 `awk` 전체가 멈춰, 다른 패턴과 이메일 검사도 끝까지 실행되지 않는다. 이메일 예외 조건도 개별 주소가 아닌 줄 전체에 적용한다. 예외 정규식의 `[a-z]\.com`은 `a@b.com`이나 `@x.com`에도 걸려서, 같은 줄의 실제 주소를 가린다.
- **캐시 무효화(23):** [`review.sh`](../../plugins/cross-review/skills/review/scripts/review.sh)의 fingerprint와 [`stop-hook.sh`](../../plugins/cross-review/skills/review/scripts/stop-hook.sh)의 이전 해시 비교가 대상이다. `forbidden` · `emailCheck`를 강화하거나 `context.md` · 프롬프트를 고쳐도 diff가 같으면 다음 Stop에서 건너뛴다. 상태는 세션마다 따로 저장하고, diff가 조금이라도 바뀌면 다시 검사한다. 영향이 같은 세션에서 diff가 그대로인 동안으로 한정되므로 우선도는 낮음으로 둔다.
- **수동 실행과 도구 안내(25 · 26):** [리뷰 스킬](../../plugins/cross-review/skills/review/SKILL.md), [`survey.sh`](../../plugins/cross-review/skills/setup/scripts/survey.sh), 두 hook의 도구 검사 목록을 실제 스크립트의 반환값과 의존성에 맞춘다. Windows에서는 `C:\Windows\System32\timeout.exe`도 PATH에 있어서, GNU `timeout`이 없어도 `command -v timeout`이 성공한다. 도구 검사에서는 `timeout --version` 출력으로 GNU coreutils인지 확인한다.

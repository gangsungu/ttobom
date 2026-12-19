# 또봄 (Ttobom) 🌱

**Claude가 고친 코드, 다른 AI가 또 봅니다.**

또봄은 Claude Code에서 코드 변경 사항을 자동으로 교차 리뷰하는 플러그인입니다. Claude가 응답을 마치면 Codex CLI가 변경 사항을 검토합니다.

Claude는 리뷰 의견을 **수용 · 반박 · 보류**로 나누고, 각 판단의 근거를 작업 중인 대화에 표로 정리합니다. 표를 보고 반영할 항목을 고르면 Claude가 다음 턴에 수정합니다. [실제 리뷰와 판정 표 보기](docs/sample-output.md)

> **베타(0.x)** · 실제 Codex로 사용해 본 환경은 Windows의 Git Bash입니다. Linux와 macOS에서는 모의 Codex로 CI 테스트를 진행했습니다. 베타 기간에는 설정과 동작이 바뀔 수 있습니다.
>
> **설치 전 확인** · Codex로 리뷰할 때 코드와 프로젝트 정보가 OpenAI로 전송됩니다. 외부 전송이 허용된 저장소에서만 사용해 주세요. [전송 범위 확인하기](#데이터-흐름)

[시작하기](#시작하기) · [끄기와 제거](#끄기와-제거) · [베타 피드백](#베타-피드백) · [알려진 한계](docs/limitations.md)

## 시작하기

### 요구 사항

- 플러그인과 hook을 지원하는 Claude Code, 로그인한 Codex CLI
- Bash 4 이상, Git, `jq`, `sha1sum`, `sha256sum`, GNU coreutils의 `timeout`

Windows에서는 Git Bash를 사용합니다. macOS에서는 기본 Bash 3.2로 실행할 수 없어 `brew install bash coreutils`로 필요한 도구를 설치하세요. Claude Code 안에서 `! bash --version`과 `! timeout --version`으로 실제 실행되는 버전을 확인할 수 있습니다. [설치와 PATH 문제 해결](docs/install.md#요구-사항)

### 설치와 첫 리뷰

또봄의 설치 ID는 `cross-review@claude-kit`입니다. Claude Code에서는 `/cross-review:`로 시작하는 명령을 사용합니다.

터미널에서 다음 두 명령을 실행하세요.

```bash
claude plugin marketplace add gangsungu/ttobom
claude plugin install cross-review@claude-kit
```

1. 외부 전송이 가능한 테스트용 Git 저장소에서 Claude Code를 다시 열고 `/cross-review:version`으로 설치를 확인합니다.
2. `/cross-review:setup`을 실행합니다. Claude가 제안한 `config.json`과 `context.md`를 검토하고 승인하면 프로젝트의 `.claude/cross-review/`에 저장됩니다. **설정을 만든 응답부터** 이 세션에서 이미 편집한 파일도 리뷰 대상이 됩니다.
3. Claude에게 기존 코드 파일의 작은 수정을 요청하세요. 예를 들어 “계산 함수에 경계값 테스트를 하나 추가하고 커밋은 하지 마”라고 요청할 수 있습니다.
4. 응답이 끝나면 리뷰 결과를 확인하세요. 지적이 없으면 ‘교차 리뷰: 지적 없음’ 알림이 뜹니다. 지적이 있으면 Claude가 판정 표를 작성합니다. 반영할 항목이 있다면 “첫 번째 항목만 고쳐 줘”처럼 알려 주세요.

**대기 시간과 사용량** · Windows에서 리뷰 한 번에 보통 1~2분이 걸렸습니다. Codex 실행 시간 제한은 기본 600초입니다. 리뷰에는 본인의 Codex 사용량이, 판정 표 작성에는 Claude 사용량이 추가로 듭니다. 변경이 없어도 Windows에서는 확인에 1~2초가 걸릴 수 있습니다.

**다른 리뷰 도구와 함께 쓸 때** · 같은 응답에 자동 리뷰가 두 번 실행될 수 있습니다. 예를 들어 Codex 플러그인의 리뷰 게이트를 이미 사용 중이라면 자동 리뷰를 맡길 도구 하나만 켜 두세요.

## 데이터 흐름

Codex CLI는 리뷰 프롬프트와 변경 내용(diff)을 OpenAI로 보냅니다. **자동 리뷰와 수동 리뷰는 파일을 고르는 기준이 다릅니다.**

| 실행 방식 | 리뷰에 포함되는 변경 |
|---|---|
| 자동 리뷰 | 현재 세션과 서브에이전트가 편집 도구로 수정한 파일을 고릅니다. 보통 지난 성공 리뷰 이후의 변경분만 보냅니다. 같은 파일에 다른 세션이 남긴 변경도 포함될 수 있습니다. Bash로만 바꾼 파일은 빠질 수 있습니다. |
| 수동 리뷰(`/cross-review:review`) | 선택한 범위에 속하는 기준 커밋 대비 변경을 검토합니다. 같은 작업 트리에서 다른 세션이 수정한 파일도 포함될 수 있습니다. |

- 기본 프롬프트에는 설정한 `context.md`와 범위별 맥락 파일의 내용이 들어갑니다. 같은 세션에서 이미 반박하거나 보류한 지적과 근거도 다음 리뷰에 함께 보냅니다.
- Codex는 리뷰 중 저장소의 다른 파일도 읽을 수 있고, 읽은 내용도 OpenAI로 전송됩니다. **`exclude`는 diff에서 파일을 제외할 뿐, 파일 읽기를 차단하지 않습니다.**
- Codex CLI는 읽기 전용 샌드박스에서 실행합니다. 샌드박스나 승인 정책을 바꾸는 인자가 `codexArgs`에 있으면 리뷰를 실행하지 않습니다. 플러그인은 리뷰 결과와 diff, 실행 로그를 로컬 결과 폴더에 저장합니다. 기본 위치는 `.claude/cross-reviews/`입니다.
- 다음 자동 리뷰에서 비교할 수 있도록 리뷰한 파일 내용도 로컬 플러그인 데이터 폴더에 저장합니다.
- 자동 리뷰는 세션을 시작한 폴더와 상위 폴더에서 설정을 찾습니다. Git worktree에서는 본 작업 트리의 설정도 확인합니다. 여러 프로젝트가 있는 홈 폴더에는 설정을 두지 마세요.

회사 프로젝트에서는 외부 AI 서비스 이용 정책을 먼저 확인하세요. [설정과 프롬프트](docs/configuration.md) · [알려진 한계](docs/limitations.md#남은-한계)

## 리뷰 범위와 명령

프로젝트 설정이 있으면 기본적으로 응답이 끝날 때 코드 변경을 확인합니다. 리뷰할 변경이 없거나 직전에 리뷰를 마친 변경과 동일하면 Codex를 호출하지 않습니다. 자동 리뷰 범위는 `stopScopes`로 바꿀 수 있습니다.

| 범위 | 확인하는 내용 | 실행 방식 |
|---|---|---|
| `code` | 코드 변경을 리뷰합니다. Markdown, `docs/`, 주요 의존성 잠금 파일은 제외합니다. | 자동 기본값 · 수동 |
| `design` | 설계 문서와 코드를 대조합니다. | 자동 선택 · 수동 |
| `plan` | 계획서를 코드, 설계 문서, Git 이력과 대조합니다. | 수동 |
| `docs` | 문서에 추가한 줄에서 설정한 금지 패턴을 로컬로 검사합니다. Codex를 호출하지 않습니다. | 자동 선택 · 수동 |

- `/cross-review:review [--scope code|design|plan|docs] [base-ref]`로 직접 리뷰할 수 있습니다. 예를 들어 계획서를 검토할 때는 `/cross-review:review --scope plan`을 입력하세요.
- `/cross-review:backlog`는 판정 표에서 `[보류] 백로그`로 표시한 항목을 모아 보여 줍니다. 이 중 선택한 항목만 설정의 `backlog` 파일에 옮깁니다.

Codex 실행이 실패하면 같은 변경에 대해 다음 응답이 끝날 때 한 번 더 시도합니다. 다만 리뷰 도중 hook 자체가 중단되면 같은 변경을 건너뛸 수 있습니다. 결과가 없다면 [전송 범위](#데이터-흐름)를 확인한 뒤 수동으로 리뷰할 수 있습니다.

## 베타 피드백

설치 중 막힌 단계, 예상과 달랐던 리뷰 범위, 같은 지적이 반복된 사례를 [GitHub 이슈](https://github.com/gangsungu/ttobom/issues)로 알려 주세요. 특히 Linux와 macOS에서 첫 리뷰까지 진행한 경험이 궁금합니다.

- 사용 환경과 버전(`/cross-review:version`의 첫 줄, OS, Bash 버전)
- 어떤 작업을 했고 어떤 결과를 기대했는지
- 실제 결과와 필요한 경우 오류 메시지 일부

공개 이슈에는 사용자명, 설치 경로, 저장소 이름, 회사 코드, 인증 정보를 가려 주세요. `context.md`, diff, 결과 파일과 오류 로그(`.err`)는 원본을 첨부하지 말고 문제를 재현하는 데 필요한 부분만 발췌해 주세요.

## 끄기와 제거

한 프로젝트에서 끄려면 `/cross-review:setup`으로 적용 중인 설정을 확인하고 프로젝트의 `.claude/cross-review/config.json` 이름을 바꾸세요. 상위 폴더나 본 작업 트리에 설정이 남아 있으면 해당 설정이 적용될 수 있습니다.

모든 프로젝트에서 잠시 끄려면 다음 명령을 실행하고 Claude Code를 다시 시작하세요.

```bash
claude plugin disable cross-review@claude-kit
```

다시 켜려면 `claude plugin enable cross-review@claude-kit`을 실행하고 Claude Code를 다시 시작하세요.

플러그인과 마켓플레이스를 제거하려면 다음 명령을 실행하세요.

```bash
claude plugin uninstall cross-review@claude-kit
claude plugin marketplace remove claude-kit
```

제거하면 플러그인의 세션 상태도 삭제됩니다. 프로젝트의 설정 폴더(`.claude/cross-review/`)와 결과 폴더(기본 `.claude/cross-reviews/`)는 남습니다.

## 업데이트

```bash
claude plugin marketplace update claude-kit
claude plugin update cross-review@claude-kit
```

Claude Code를 다시 시작한 뒤 `/cross-review:version`으로 버전을 확인하세요. 변경 내역은 [머지된 PR](https://github.com/gangsungu/ttobom/pulls?q=is%3Apr+is%3Amerged)에서 볼 수 있습니다.

## 설계 결정

### 1. 응답이 끝날 때 리뷰를 시작한다

Claude가 수정한 코드를 커밋하기 전에 다른 모델로 한 번 더 검토하곤 했습니다. 매번 직접 리뷰를 요청하다 보니 바쁜 날에는 이 단계를 자주 잊었습니다. 그래서 Claude Code의 Stop hook으로 리뷰를 시작하고, 작업하던 대화에서 바로 결과를 확인할 수 있게 만들었습니다.

### 2. 자동 수정 대신 판정과 사람의 승인을 거친다

한번은 백엔드 응답에 필드가 빠져 화면 계산 결과가 `NaN`이 될 수 있으니 프런트엔드에 기본값을 두자는 지적이 나왔습니다. 먼저 머지할 백엔드 PR에서 그 필드를 추가할 예정이었습니다. 기본값을 두면 나중에 API가 약속과 다르게 동작해도 알아채기 어려워집니다.

이런 순서는 코드만 봐서는 알기 어렵습니다. 그래서 Claude가 지적마다 근거를 적고, 사용자가 실제로 반영할 항목을 고르도록 했습니다.

### 3. 자동 리뷰는 세션 기록에서 대상 파일을 고른다

같은 작업 폴더에서 백엔드와 프런트엔드를 별도 세션으로 작업하면 서로의 변경까지 중복해서 리뷰할 수 있습니다. 이를 줄이기 위해 현재 세션과 서브에이전트의 편집 기록에서 파일 경로를 모읍니다. 필터는 파일 단위로 적용됩니다.

### 4. 새 파일을 리뷰할 때 Git 인덱스를 유지한다

아직 추적하지 않는 파일은 `git diff`에 나타나지 않습니다. 사용자가 스테이징한 내용에 영향을 주지 않도록 `git diff --no-index /dev/null <파일>`로 새 파일의 변경 내용을 만듭니다.

### 5. 자동 리뷰는 지난 성공 리뷰 이후의 변경분을 확인한다

파일 열 개를 리뷰한 뒤 주석 한 줄을 고쳤다면 그 한 줄을 다시 확인하면 됩니다. 자동 리뷰는 직전 성공 시점의 파일 내용과 현재 내용을 비교합니다. 리뷰가 실패하거나 미뤄지면 비교 기준을 유지합니다.

이전 기록을 읽을 수 없거나 일부 커밋, 브랜치 전환 등으로 파일의 기준 내용이 바뀌면 해당 파일은 기준 커밋 대비 변경 전체를 보냅니다. 수동 리뷰는 항상 선택한 범위에서 기준 커밋 대비 변경 전체를 확인합니다.

## 사용 기록과 문서

한 프로젝트에서 수집한 리뷰 결과 791건 중 395건은 지적이 없었습니다. Claude가 반박한 교차 리뷰 지적 113건 중 53건은 같은 세션에서 반복된 지적이었습니다. 이 기록을 바탕으로 다음 리뷰에 지난 판정 근거를 함께 보내도록 했습니다. 반박의 타당성은 별도로 검증하지 않았고, 변경 후 반복 빈도는 아직 측정하지 않았습니다.

- [설치](docs/install.md) · [설정](docs/configuration.md) · [샘플 출력](docs/sample-output.md)
- [한계와 로드맵](docs/limitations.md) · [테스트](docs/testing.md)
- [저장소 점검 기록](docs/audits/2026-12-07-repository.md) · [반박 분석](docs/audits/2026-12-07-rebuttal-analysis.md)

## 라이선스

[MIT](LICENSE)

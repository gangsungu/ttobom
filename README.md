# work_claude_kit

Claude Code에서 쓰는 개인 플러그인 모음이다. 지금은 Claude가 고친 코드를 다른 모델로 교차 리뷰하는 `cross-review` 하나가 들어 있다. 리뷰어는 지금 Codex CLI를 쓴다.

> **베타(0.x)다.** 지금까지는 만든 사람 혼자 Windows에서 써 왔고, 이제 주변 개발자 몇 명과 시험한다. 설정 키와 동작이 버전마다 바뀔 수 있다.
> 설치하기 전에 [데이터 흐름](#데이터-흐름)과 [쓰기 전에 알아 둘 것](#쓰기-전에-알아-둘-것)을 읽는다. 설치는 [시작하기](#시작하기), 끄는 방법은 [끄기와 제거](#끄기와-제거), 문제 보고는 [문제 보고](#문제-보고)에 있다.

## 문제

코드 품질을 유지하려고 Codex 플러그인을 설치해, Claude가 고친 코드를 다른 모델로 한 번 더 리뷰했다.
그런데 리뷰를 매번 직접 실행해야 해서 자주 빠뜨렸다.
그래서 Claude Code가 응답을 마칠 때마다 리뷰가 자동으로 실행되게 만들었다. 처음에는 한 PC에서만 만들어 썼는데, 생각보다 효과가 좋아서 다른 PC에서도 쓰려고 플러그인으로 분리했다.

리뷰를 자동으로 돌리자 다른 문제가 드러났다.

- 리뷰어는 프로젝트 규칙과 작업 진행 상태를 모른다. 그래서 그럴듯하지만 이 프로젝트에는 맞지 않는 지적이 섞인다. 한 프로젝트에서 Claude가 반박한 지적 113건 가운데 57건이 이 두 가지 때문이었다.
- 같은 작업 폴더에 세션을 여러 개 띄워 두고 작업하는 일이 많다. 작업 트리 전체를 리뷰하면 다른 세션이 고치고 있는 파일까지 리뷰한다.
- 응답마다 리뷰가 돌다 보니 이미 반박한 지적이 다음 리뷰에서 또 나온다. 반박 113건 가운데 53건이 이런 반복이었다.

앞의 두 문제는 [설계 결정](#설계-결정) 2와 3이 다룬다. 반복은 이 세션에서 반박 · 보류한 지적을 다음 리뷰에 함께 보내 줄인다.
모델마다 잘 잡아내는 문제가 다르므로, Codex 말고 다른 모델도 리뷰어로 쓸 수 있게 하려고 한다. [로드맵](docs/limitations.md#로드맵) 6단계(리뷰어 분리)가 이 작업이다.

## 동작 흐름

```mermaid
flowchart TD
    S["SessionStart<br/>필요한 도구 확인<br/>세션 시작 커밋 기록(base가 session일 때)"] --> W["Claude 작업<br/>Edit · Write"]
    W --> P["Stop<br/>응답 종료"]
    P --> C{"config.json이<br/>있는가"}
    C -- 없음 --> E["종료"]
    C -- 있음 --> T{"jq · sha1sum ·<br/>sha256sum이 있는가"}
    T -- 없음 --> M["사용자에게만 알림<br/>(리뷰하지 않음)"]
    T -- 있음 --> F["세션 기록에서<br/>고친 파일 추출"]
    F --> D["scope별 diff와<br/>해시 계산"]
    D --> H{"직전 리뷰와<br/>해시가 같은가"}
    H -- 같음 --> E
    H -- 다름 --> X["Codex 리뷰<br/>codex exec<br/>(이 세션의 지난 판정을 함께 보냄)"]
    X --> R{"지적이<br/>있는가"}
    R -- "없음 · 실패" --> N["사용자에게만 알림<br/>(실패는 다음 Stop에서 한 번 더 시도)"]
    R -- 있음 --> V["Claude가 판정 표 작성<br/>수용 · 반박 · 보류"]
    V --> A["사용자 승인"]
    A -- 승인한 항목만 고침 --> W
```

리뷰는 변경 종류(scope)별로 나눠 실행한다.

| scope | 대상 | 점검 방법 |
|---|---|---|
| `code` | 코드(`*.md` · `docs/` 제외) | Codex가 리뷰한다 |
| `design` | `paths.design` | Codex가 설계 문서의 서술을 코드와 대조한다 |
| `plan` | `paths.plan` | Codex가 계획서를 코드 · 설계 문서 · git 이력과 대조한다. 수동으로만 실행한다 |
| `docs` | 그 밖의 문서 | 설정의 금지 패턴(`forbidden`)을 grep한다. Codex를 호출하지 않는다 |

실제 리뷰 결과와 판정 표는 [샘플 출력](docs/sample-output.md)에 있다.

## 비슷한 플러그인과 비교

Stop hook으로 Codex 리뷰를 붙이는 플러그인은 이미 있다. OpenAI의 공식 플러그인 [openai/codex-plugin-cc](https://github.com/openai/codex-plugin-cc)에는 리뷰 게이트가 있고, [hamelsmu/claude-review-loop](https://github.com/hamelsmu/claude-review-loop)는 리뷰 루프를 돌린다.
아래 표는 2026-12-08에 두 저장소의 main(각각 1.0.6 `db52e28`, 1.8.0 `244f4c7`)을 읽고 정리했다.

| | cross-review | codex-plugin-cc 리뷰 게이트 | claude-review-loop |
|---|---|---|---|
| 실행 시점 | 설정 파일이 있는 프로젝트에서 응답이 끝날 때마다 | `/codex:setup --enable-review-gate`로 켠 뒤 응답이 끝날 때마다 | `/review-loop <작업>`으로 시작한 작업이 끝날 때 한 번 |
| 리뷰 대상 | 세션 기록에서 고른, 이 세션이 고친 파일의 diff | 직전 Claude 응답. 실제로 고친 내용은 Codex가 저장소를 보고 확인한다 | 작업 트리 전체의 diff와 최근 커밋 5개, 프로젝트 구조 |
| Codex 호출 | 변경이 없거나 직전 리뷰와 해시가 같으면 부르지 않는다 | 응답마다 부른다. 코드를 고치지 않은 턴이면 Codex가 바로 통과시킨다 | 루프마다 한 번. Claude가 Bash로 실행해 진행 상황이 화면에 보인다 |
| 지적 처리 | Claude가 수용 · 반박 · 보류 판정 표를 쓰고, 사용자가 승인한 항목만 고친다 | Stop을 막아 Claude가 바로 고치게 한다 | Claude가 동의하는 항목을 바로 고친다 |
| 지난 판정 | 이 세션에서 반박 · 보류한 지적을 다음 리뷰에 함께 보낸다 | 보내지 않는다 | 보내지 않는다 |
| Codex 권한 | 읽기 전용으로 고정한다. 권한을 바꾸는 인자가 있으면 실행하지 않는다 | 읽기 전용 | 기본값이 샌드박스와 승인을 모두 끈다(`--dangerously-bypass-approvals-and-sandbox`) |
| Codex 실패 | 사용자에게만 알리고 다음 Stop에서 한 번 더 시도한다 | 실패, 15분 초과, 형식에 맞지 않는 답 모두 Stop을 막는다 | 리뷰 파일이 없으면 한 번 더 실행하게 하고, 그래도 없으면 통과시킨다 |
| 리뷰 종류 | 코드 · 설계 문서 · 계획서 · 문서(scope별) | 코드 변경 | diff · 프로젝트 구조 · Next.js · UX(브라우저 E2E)를 Codex multi-agent로 병렬 실행 |
| 필요한 것 | bash 4, git, jq, sha1sum · sha256sum, GNU timeout, Codex CLI | Node.js 18.18 이상, Codex CLI | jq, Codex CLI |

가장 큰 차이는 지적을 곧바로 고치지 않는다는 점이다([설계 결정 2](#2-자동-수정-대신-판정과-사람의-승인을-거친다)).
공식 플러그인은 리뷰 게이트 말고도 수동 리뷰(`/codex:review`, `/codex:adversarial-review`)와 작업 위임(`/codex:rescue`)을 제공한다. cross-review가 대신하는 것은 리뷰 게이트뿐이다. 두 플러그인을 함께 설치한다면 리뷰 게이트는 켜지 않는다. 기본값은 꺼져 있고, 켜 두면 응답 하나에 리뷰가 두 번 돈다.

## 핵심 수치

다른 프로젝트 한 곳에서 2026년 9 ~ 12월에 쌓인 기록이다. 원인별 분류는 [반박 분석](docs/audits/2026-12-07-rebuttal-analysis.md)에 있다.

| 항목 | 수치 |
|---|---|
| 리뷰 결과 | 791건. 그중 지적 없음 395건 |
| 심각도를 붙인 지적 | 582건 |
| 판정 표(11월 6일 ~ 12월 7일) | 570행. 수용 278 · 보류 148 · 반박 144 |
| 반박한 교차 리뷰 지적의 원인 | 113건. 프로젝트 규칙 33 · 작업 진행 상태 24 · 일부러 나눠 둔 중복 21 · 현실성과 비용 판단 19 · 세션 중에 정한 결정 11 · 저장소를 덜 읽은 사실 오류 3 · 리뷰 도중 바뀐 파일 2 |
| 그중 같은 세션에서 반복된 지적 | 53건. 같은 지적이 여섯 번까지 나왔다 |

결과의 절반이 지적 없음이라서, 이런 결과는 Claude에 넘기지 않고 사용자에게만 알린다. 반복과 맥락 부족을 줄이는 수정(지난 판정 넘기기, 리뷰 맥락 보강)은 0.3.0에 넣었다. 그 뒤의 수치는 아직 모으지 않았다.

| 성능 | 수치 |
|---|---|
| 설정 파일이 없는 프로젝트의 hook 한 번(Windows 11 · Git Bash) | 약 0.15초. worktree에서는 약 0.19초 |
| 세션 기록에서 지난 판정 뽑기 | 11MB에서 0.3초, 54MB에서 0.6초 |
| 문제없이 리뷰한 가장 큰 diff | 435KB |

## 설계 결정

### 1. 오케스트레이션 도구 대신 Stop hook을 쓴다

이 플러그인은 Claude가 고친 코드를 IDE에서 직접 열어 확인한 뒤 커밋하는 작업 방식을 전제로 한다. 리뷰 결과도 그 흐름 안에서, 작업하던 대화로 바로 들어와야 판단하기 쉽다.
리뷰와 수정을 여러 에이전트가 이어서 처리하는 오케스트레이션 도구는 이런 작업 방식과 맞지 않았다. 중간 결과를 IDE에서 확인하며 진행하기보다 단계를 한 번에 이어 가는 데 맞춰져 있기 때문이다.
Stop hook은 평소 쓰는 세션을 그대로 두고, 응답이 끝나는 시점에만 리뷰를 끼워 넣는다. 수동 호출을 빠뜨리던 문제도 함께 해결된다.

### 2. 자동 수정 대신 판정과 사람의 승인을 거친다

Codex는 diff와 저장소 파일만 보고 판단한다. 팀이 정한 정책, PR을 머지하는 순서, 일부러 남긴 중복 같은 맥락은 모른다. 그래서 그럴듯하지만 이 프로젝트에는 맞지 않는 지적이 섞인다.

실제로 이런 지적이 있었다. 백엔드 응답에 필드가 없어 화면 계산이 `NaN`이 되니, 프런트엔드에 기본값을 두라는 [높음] 지적이었다.
하지만 그 필드는 먼저 머지될 백엔드 PR이 추가한다. 임시 기본값을 두면 나중에 두 쪽의 계약이 어긋나도 드러나지 않는다. Claude는 이 지적을 [반박]으로 판정했다.

자동으로 고쳤다면 이런 지적까지 코드에 들어가고, 리뷰 반영이 작업 커밋에 섞였을 것이다.
그래서 Claude는 지적마다 [수용] · [반박] · [보류]와 근거를 표로 남기기만 한다. 코드는 사용자가 승인한 항목만 다음 턴에 고친다.

### 3. 세션 기록에서 이 세션이 고친 파일만 고른다

같은 작업 폴더에서 백엔드 세션과 프런트엔드 세션을 동시에 띄워 작업하는 경우가 많다.
작업 트리의 변경 전체를 리뷰하면 한 세션의 Stop hook이 다른 세션이 고치고 있는 파일까지 리뷰한다. 같은 변경을 두 세션이 각각 리뷰하고, 그 파일을 모르는 세션이 판정까지 내리게 된다.
그래서 세션 기록(transcript)에서 Edit · Write · NotebookEdit 호출의 `file_path`만 모아 리뷰 대상으로 삼는다. 서브에이전트의 기록도 함께 읽는다.

### 4. `git add -N` 대신 `git diff --no-index`로 새 파일의 diff를 만든다

추적하지 않는(untracked) 새 파일은 `git diff`에 나오지 않는다. 흔히 쓰는 방법은 `git add -N`으로 인덱스에 등록한 뒤 diff를 만드는 것이다.
하지만 이 방법은 사용자의 인덱스를 바꾼다. 리뷰가 끝난 뒤 되돌리다가 사용자가 스테이징해 둔 내용까지 지울 수도 있다.
커밋할 파일을 직접 골라 스테이징하는 작업 방식에서는 리뷰가 인덱스를 건드리면 안 된다. 그래서 새 파일은 `git diff --no-index /dev/null <파일>`로 인덱스 없이 diff를 만든다.

## 데이터 흐름

이 플러그인을 쓰면 코드가 외부 서비스(OpenAI)로 전송된다.

- Codex CLI는 기본 프롬프트, `context.md`, 이 세션이 고친 파일의 diff를 OpenAI로 보낸다. Stop hook과 `/cross-review:review`가 실행한 리뷰에는 이 세션의 판정 표에서 [반박] · [보류]로 적은 행(지적 요약과 판정 근거)도 함께 보낸다.
- Codex는 맥락을 파악하고 중복 코드를 찾으려고 저장소의 다른 파일도 읽는다. 읽은 내용도 OpenAI로 전송된다. `exclude`는 diff에서만 빼므로, Codex가 그 파일을 직접 열 수는 있다.
- 리뷰 결과, diff, 실행 로그는 로컬 결과 폴더에만 저장한다. 플러그인은 Codex CLI 말고는 데이터를 어디에도 보내지 않는다.
- Codex는 읽기 전용 샌드박스에서만 실행한다. 스크립트가 `-s read-only`를 고정하고, `codexArgs`에 샌드박스를 바꾸는 인자가 있으면 리뷰를 실행하지 않는다.
- 승인 정책도 `-c approval_policy="never"`로 고정한다. 리뷰어는 샌드박스 밖 실행을 요청하지 않으므로, PC마다 다른 Codex 승인 설정이 리뷰에 끼어들지 않는다. `codexArgs`에 승인 정책을 바꾸는 인자가 있으면 리뷰를 실행하지 않는다.

회사 코드에 쓰기 전에 외부 AI 서비스로 코드를 보내도 되는지 사내 정책부터 확인한다.
보내면 안 되는 코드가 있는 저장소에는 설정 파일을 두지 않는다. 설정 파일이 없으면 hook은 아무것도 하지 않는다.
hook은 세션을 시작한 폴더부터 상위 폴더로 올라가며 설정 파일을 찾는다. 상위 폴더에 둔 설정은 그 아래의 모든 프로젝트에 적용되므로, 홈 폴더처럼 여러 프로젝트를 담은 폴더에는 설정을 두지 않는다.

## 시작하기

### 요구 사항

- bash 4 이상, git, `jq`, `sha1sum` · `sha256sum`, GNU coreutils의 `timeout`
- 로그인까지 마친 Codex CLI
- 이 저장소의 읽기 권한. 비공개 저장소라서 저장소 소유자에게 권한을 받고, 그 계정으로 GitHub에 접근할 git 인증을 해 둔다

| OS | 상태 |
|---|---|
| Windows | Git Bash로 실행한다. 실제 Codex로 써 본 환경은 지금까지 이것뿐이다 |
| Linux | CI 테스트(가짜 Codex)만 통과했다 |
| macOS | CI 테스트(가짜 Codex)만 통과했다. 기본 bash(3.2)로는 동작하지 않고 `timeout`도 없으므로 `brew install bash coreutils`로 설치한다 |

hook은 Claude Code 프로세스의 PATH에서 먼저 찾은 `bash`로 실행된다. bash 3.2로 실행되면 hook이 버전을 확인하지 않아 원인을 알기 어려운 오류로 끝난다.
`timeout`은 setup 조사와 hook이 직접 실행해 보고 확인한다. Windows의 `C:\Windows\System32\timeout.exe`처럼 이름만 같은 명령이 PATH에서 먼저 잡혀도 없는 것으로 알린다.
macOS에서는 Claude Code 안에서 `! bash --version`과 `! timeout --version`을 입력해 bash가 4 이상인지, `timeout`이 GNU coreutils의 것인지 확인한다. bash가 3.2로 나오면 Homebrew의 bash가 PATH에서 `/bin/bash`보다 앞에 오게 한다.
도구를 새로 설치했으면 Claude Code를 띄운 터미널 앱을 완전히 닫았다 다시 연다. 이유는 [설치 문서](docs/install.md#요구-사항)에 있다.

### 설치와 설정

```bash
claude plugin marketplace add gangsungu/claude-kit
claude plugin install cross-review@claude-kit
```

Claude Code를 다시 시작한 뒤 `/cross-review:version`으로 설치한 버전을 확인한다.
리뷰할 프로젝트에서 `/cross-review:setup`을 입력하면 Claude가 프로젝트를 조사해 설정 파일 초안을 보여 주고, 확인을 받은 뒤 파일을 만든다. 그다음부터는 Claude가 응답을 마칠 때마다 리뷰가 실행된다. 직접 실행하려면 `/cross-review:review [--scope code|design|plan|docs] [base-ref]`를 입력한다.
보류한 지적 가운데 프로젝트에서 나중에 고칠 것은 Claude가 판정 표에 `[보류] 백로그`로 표시한다. 세션을 마칠 때 `/cross-review:backlog`를 입력하면 이 항목을 모아 보여 주고, 고른 것만 설정의 `backlog` 파일에 옮긴다.

### 쓰기 전에 알아 둘 것

- **응답이 끝난 뒤 기다린다.** 코드를 고친 응답이 끝나면 리뷰가 끝날 때까지 "교차 리뷰: 변경 확인 중…"이 뜬다. 보통 1~2분 걸리고, Codex가 응답하지 않으면 `codexTimeout`(기본 600초)까지 기다린다. 설정이 있는 프로젝트에서는 코드를 고치지 않은 응답에도 변경을 확인하느라 Windows에서 1~2초 걸린다([한계 32](docs/limitations.md#남은-한계)).
- **사용량이 늘어난다.** Codex 리뷰는 각자의 Codex(OpenAI) 계정 사용량으로 실행된다. 지적이 있으면 Claude가 판정 표를 쓰느라 응답이 한 번 더 이어지므로 Claude 사용량도 늘어난다.
- **코드가 OpenAI로 전송된다.** 이 세션이 고친 파일의 diff, `context.md`, Codex가 읽은 저장소 파일이 전송된다. 회사 코드에 쓰기 전에 사내 정책을 확인한다([데이터 흐름](#데이터-흐름)).
- **편집 도구로 고친 파일만 리뷰한다.** Bash(`sed -i`, `git mv`, 코드 생성 스크립트)로 바꾼 파일은 빠진다([한계 4](docs/limitations.md#남은-한계)).
- **공식 Codex 플러그인의 리뷰 게이트는 끈다.** 함께 켜 두면 응답 하나에 리뷰가 두 번 돈다.
- **0.x 동안 설정 키와 동작이 바뀔 수 있다.** 예를 들어 `codexArgs` · `codexTimeout`은 리뷰어를 고를 수 있게 하면서 이름을 바꿀 예정이다([로드맵 6단계](docs/limitations.md#로드맵)).

### 끄기와 제거

한 프로젝트에서만 끄려면 적용되는 설정 파일(`.claude/cross-review/config.json`)을 지우거나 이름을 바꾼다. hook은 응답마다 설정 파일을 찾으므로 다음 응답부터 리뷰하지 않는다.
설정 파일은 세션을 시작한 폴더부터 상위 폴더로 올라가며 찾고, worktree에서는 본 작업 트리의 설정도 찾는다. 어느 파일이 적용되는지는 `/cross-review:setup`의 조사 결과에 나온다.

모든 프로젝트에서 잠시 끄거나 다시 켜려면 다음 명령을 쓰고 Claude Code를 다시 시작한다.

```bash
claude plugin disable cross-review@claude-kit
claude plugin enable cross-review@claude-kit
```

제거하려면 다음 명령을 쓴다. 세션 상태를 담은 플러그인 데이터 폴더(`~/.claude/plugins/data/cross-review-claude-kit`)도 함께 지워진다.
프로젝트에 만든 설정 폴더(`.claude/cross-review/`)와 결과 폴더(기본 `.claude/cross-reviews/`)는 남으므로, 필요 없으면 직접 지운다.

```bash
claude plugin uninstall cross-review@claude-kit
claude plugin marketplace remove claude-kit
```

### 갱신과 변경 내용

```bash
claude plugin marketplace update claude-kit
claude plugin update cross-review@claude-kit
```

갱신하면 GitHub main의 최신 버전을 받는다. Claude Code를 다시 시작한 뒤 `/cross-review:version`으로 버전을 확인한다.
따로 정리한 변경 이력은 아직 없다. 버전마다 바뀐 내용은 [머지된 PR](https://github.com/gangsungu/claude-kit/pulls?q=is%3Apr+is%3Amerged)에서 확인한다.

### 문제 보고

문제나 의견은 [GitHub 이슈](https://github.com/gangsungu/claude-kit/issues)로 남긴다. 다음을 함께 적으면 원인을 찾기 쉽다.

- `/cross-review:version`의 출력(버전과 설치 경로)
- OS와 bash 버전(`bash --version`의 첫 줄)
- 화면에 뜬 교차 리뷰 알림 문구
- 리뷰가 실패했으면 결과 폴더(기본 `.claude/cross-reviews/YYYY-MM/DD/`)에서 결과 파일(`HHMMSS.md`)과 이름이 같은 `.err` 파일에 적힌 오류

결과 폴더의 파일과 `context.md`에는 프로젝트 코드와 정보가 들어 있을 수 있다. 파일을 그대로 올리지 말고 필요한 부분만 옮겨 적는다. 회사 코드는 빼고 적는다.
리뷰 품질에 대한 의견은 지적이 맞았는지, 틀렸다면 리뷰어가 무엇을 몰랐는지(프로젝트 규칙, 작업 진행 상태 등)를 적어 준다. [반박 분석](docs/audits/2026-12-07-rebuttal-analysis.md)과 같은 기준으로 모은다.

## 문서

| 문서 | 내용 |
|---|---|
| [설치](docs/install.md) | 요구 사항과 PATH 문제, 설치 확인, 갱신, 머지 전 시험, 새 PC에서 시작하기 |
| [설정](docs/configuration.md) | `config.json` 키, 프롬프트, 동작 확인 |
| [샘플 출력](docs/sample-output.md) | 실제 리뷰 결과와 판정 표 |
| [한계와 로드맵](docs/limitations.md) | 남은 한계, 로드맵, 해결한 한계 |
| [테스트](docs/testing.md) | bats 테스트 실행 방법과 범위, CI |
| [2026-12-07 저장소 점검](docs/audits/2026-12-07-repository.md) | 보완 사항 19~26과 해결 여부 |
| [2026-12-07 반박 분석](docs/audits/2026-12-07-rebuttal-analysis.md) | 반박한 지적 113건의 원인 |

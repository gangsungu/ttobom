# work_claude_kit

Claude Code에서 쓰는 개인 플러그인 모음이다. 지금은 Claude가 고친 코드를 다른 모델로 교차 리뷰하는 `cross-review` 하나가 들어 있다. 리뷰어는 지금 Codex CLI를 쓴다.

## 배경

코드 품질을 유지하려고 Codex 플러그인을 설치해, Claude가 고친 코드를 다른 모델로 한 번 더 리뷰했다.
그런데 리뷰를 매번 직접 실행해야 해서 자주 빠뜨렸다.
그래서 Claude Code가 응답을 마칠 때마다 리뷰가 자동으로 실행되게 만들었다. 처음에는 한 PC에서만 만들어 썼는데, 생각보다 효과가 좋아서 다른 PC에서도 쓰려고 플러그인으로 분리했다.

모델마다 잘 잡아내는 문제가 다르다. 그래서 Codex 말고 다른 모델도 리뷰어로 쓸 수 있게 하려고 한다. 로드맵 6단계(리뷰어 분리)가 이 작업이다.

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
    H -- 다름 --> X["Codex 리뷰<br/>codex exec"]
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
| `docs` | 그 밖의 문서 | 금지 패턴과 이메일 주소를 grep한다. Codex를 호출하지 않는다 |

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

- Codex CLI는 기본 프롬프트, `context.md`, 이 세션이 고친 파일의 diff를 OpenAI로 보낸다.
- Codex는 맥락을 파악하고 중복 코드를 찾으려고 저장소의 다른 파일도 읽는다. 읽은 내용도 OpenAI로 전송된다. `exclude`는 diff에서만 빼므로, Codex가 그 파일을 직접 열 수는 있다.
- 리뷰 결과, diff, 실행 로그는 로컬 결과 폴더에만 저장한다. 플러그인은 Codex CLI 말고는 데이터를 어디에도 보내지 않는다.
- Codex는 읽기 전용 샌드박스에서만 실행한다. 스크립트가 `-s read-only`를 고정하고, `codexArgs`에 샌드박스를 바꾸는 인자가 있으면 리뷰를 실행하지 않는다.
- 승인 정책도 `-c approval_policy="never"`로 고정한다. 리뷰어는 샌드박스 밖 실행을 요청하지 않으므로, PC마다 다른 Codex 승인 설정이 리뷰에 끼어들지 않는다. `codexArgs`에 승인 정책을 바꾸는 인자가 있으면 리뷰를 실행하지 않는다.

회사 코드에 쓰기 전에 외부 AI 서비스로 코드를 보내도 되는지 사내 정책부터 확인한다.
보내면 안 되는 코드가 있는 저장소에는 설정 파일을 두지 않는다. 설정 파일이 없으면 hook은 아무것도 하지 않는다.
hook은 세션을 시작한 폴더부터 상위 폴더로 올라가며 설정 파일을 찾는다. 상위 폴더에 둔 설정은 그 아래의 모든 프로젝트에 적용되므로, 홈 폴더처럼 여러 프로젝트를 담은 폴더에는 설정을 두지 않는다.

## 요구 사항

- Claude Code(플러그인과 hook을 지원하는 버전)
- bash 4 이상, git, `jq`, `sha1sum` · `sha256sum`. Windows에서는 Git Bash로 실행한다.
- 로그인까지 마친 Codex CLI

hook은 Claude Code 프로세스의 PATH로 실행된다. 이미 떠 있는 프로세스는 바뀐 PATH를 물려받지 못하므로, 도구를 새로 설치했으면 Claude Code를 다시 시작해야 hook이 그 도구를 찾는다.
Windows에서 `winget install jqlang.jq`로 설치하면 사용자 PATH가 바뀌지만, 이 값은 새로 시작한 프로세스에만 적용된다. Claude Code를 띄운 터미널 앱(Windows Terminal · VS Code · IntelliJ 등)의 창을 모두 닫았다 다시 연다. 앱에 따라 새 탭이나 새 창은 예전 PATH를 그대로 물려받는다.
설치한 뒤에는 Claude Code에서 `! jq --version`을 입력해 hook과 같은 PATH에서 찾는지 확인한다. `/cross-review:setup`의 조사 결과에도 도구마다 찾은 경로가 나온다.

Windows 10과 Git Bash에서 시험했다. macOS 기본 bash(3.2)에는 `mapfile`이 없고 `sha1sum` · `sha256sum`도 없어서 그대로는 동작하지 않는다. Linux에서는 아직 시험하지 않았다.

## 설치

설치와 설정은 따로 한다. 설치는 PC마다 한 번 하고, 설정(`/cross-review:setup`)은 리뷰할 프로젝트마다 한다.

```bash
# <경로>: 이 저장소를 받은 로컬 경로, 또는 GitHub의 owner/repo
claude plugin marketplace add <경로>
claude plugin install cross-review@claude-kit
```

두 명령은 user 스코프(기본값)로 실행한다. hook은 모든 프로젝트에서 실행되지만, 설정 파일을 찾지 못하면 jq도 부르지 않고 바로 끝난다. Windows 11과 Git Bash에서 hook 한 번에 약 0.15초, worktree에서는 약 0.19초 걸렸다.
설치한 뒤 Claude Code를 다시 시작하고, 프로젝트 폴더에서 플러그인이 켜졌는지 확인한다. 켜져 있으면 플러그인 정보가, 아니면 `not found`가 나온다.

```bash
claude plugin details cross-review@claude-kit
```

`--scope local`은 권장하지 않는다. local 스코프는 그 폴더의 `.claude/settings.local.json`에서만 플러그인을 켠다.

- 이 파일은 git이 추적하지 않아 git worktree에는 없다. worktree에서 연 세션에서는 플러그인이 로드되지 않으므로, 본 작업 트리의 설정을 찾는 기능도 쓸 수 없다.
- 설치 명령 두 개를 프로젝트마다, PC마다 다시 실행해야 한다. `marketplace add`를 빠뜨려도 다른 프로젝트에서 받아 둔 marketplace 사본이 있으면 `install`이 성공해서, 빠뜨린 것을 새 PC에서야 알게 된다.
- `claude plugin list`는 프로젝트마다 설치한 기록을 경로 없이 같은 이름으로 나열한다. 어느 프로젝트의 기록인지는 `claude plugin list --json`의 `projectPath`로 확인한다.

플러그인은 설치할 때 Claude Code의 플러그인 캐시로 복사된다. 로컬 폴더를 marketplace로 등록했더라도, 저장소를 고친 내용은 갱신해야 반영된다. 갱신한 뒤에는 Claude Code를 다시 시작한다.

```bash
claude plugin marketplace update claude-kit
claude plugin update cross-review@claude-kit
```

설치한 뒤 리뷰할 프로젝트에서 `/cross-review:setup`을 입력해 설정 파일을 만든다. 그다음부터 Claude가 응답을 마칠 때마다 리뷰가 자동으로 실행된다. 지적이 있으면 Claude가 판정 표를 쓰고, 지적이 없거나 Codex 실행이 실패하면 사용자에게만 알린다. 직접 실행하려면 `/cross-review:review [--scope code|design|plan|docs] [base-ref]`를 입력한다.

### 새 PC에서 시작하기

1. [요구 사항](#요구-사항)의 도구를 설치하고 Codex CLI에 로그인한다. 도구를 새로 설치했으면 Claude Code를 띄울 터미널 앱을 완전히 닫았다 다시 연다.
2. 위의 두 명령으로 플러그인을 설치하고, Claude Code를 시작해 `claude plugin details cross-review@claude-kit`로 확인한다.
3. 리뷰할 프로젝트마다 `/cross-review:setup`을 실행한다. 설정 파일을 `.gitignore`에 넣은 프로젝트는 설정이 다른 PC로 옮겨지지 않으므로 PC마다 다시 만든다. 설정을 커밋한 프로젝트는 저장소를 받으면 설정도 함께 온다.

## 설정

`/cross-review:setup [프로젝트 폴더]`를 입력하면 Claude가 프로젝트를 조사해 `config.json`과 `context.md` 초안을 만든다. 키마다 근거를 붙여 초안을 보여 주고, 사용자가 확인하면 파일을 쓴다. 설정이 이미 있으면 새로 만들지 않고 무엇을 바꿀지 묻는다.
조사는 [`survey.sh`](plugins/cross-review/skills/setup/scripts/survey.sh)가 맡는다. 저장소 구성과 `Co-Authored-By: Claude` 꼬리말이 붙은 커밋 수를 확인하고, 비밀 값이 있을 수 있는 파일, 저장소에 커밋된 빌드 결과물, 규칙 문서를 찾는다. 비밀 값은 출력하지 않고 값으로 보이는 줄의 개수만 센다.
hook이 쓰는 도구(`jq` · `sha1sum` · `sha256sum` · `codex`)가 PATH에 있는지도 확인한다. 새 PC에 설치했을 때 빠진 도구를 설정 단계에서 알 수 있다.
서비스의 목적이나 다른 시스템과 같이 쓰는 DB 같은 업무 맥락은 코드로 알 수 없으므로 Claude가 사용자에게 묻는다.

직접 만들려면 다음 순서를 따른다.

1. 프로젝트 루트에 `.claude/cross-review/` 폴더를 만든다.
2. [`config.example.json`](plugins/cross-review/examples/config.example.json)을 `config.json`으로, [`context.example.md`](plugins/cross-review/examples/context.example.md)를 `context.md`로 복사한 뒤 프로젝트에 맞게 고친다.
   예시는 한 저장소 안에 `backend/`(Spring Boot)와 `frontend/`(React)를 둔 구성이다.
3. 결과 폴더가 저장소 안에 있으면 스크립트가 그 안에 `.gitignore`(`*`)를 만든다.

### `config.json`

모든 키를 생략할 수 있다. 빈 객체 `{}`만 두어도 기본값으로 동작한다.

| 키 | 기본값 | 설명 |
|---|---|---|
| `repos` | 바로 아래 저장소 전부 | 세션 폴더가 git 저장소가 아닐 때 리뷰할 하위 저장소. 백엔드와 프런트엔드를 별도 저장소로 둔 경우에 쓴다 |
| `stopScopes` | `["code"]` | Stop hook이 실행할 scope. `code` · `design` · `docs` 중에서 고른다 |
| `base` | `"head"` | `head`는 커밋 전 변경만 리뷰한다. `session`은 세션을 시작한 커밋부터 리뷰하므로, Claude가 세션 중에 커밋하는 프로젝트에 맞다 |
| `output` | `".claude/cross-reviews"` | 결과 폴더. 상대 경로는 프로젝트 루트 기준이다. 결과 파일 이름은 `YYYY-MM/DD/HHMMSS.md`이고, code 외의 scope는 `HHMMSS-<scope>.md`다. 같은 이름이 이미 있으면 `HHMMSS-2.md`처럼 번호를 붙인다 |
| `exclude` | `[]` | 모든 scope의 diff에서 제외할 pathspec |
| `paths.design` · `paths.plan` | `["docs/design"]` · `["docs/plan"]` | 설계 문서와 계획서 경로. 배열로 적는다 |
| `forbidden` | `[]` | `docs` scope에서 찾을 금지 패턴. `label`과 `pattern`(awk 정규식)을 적는다 |
| `emailCheck` | `true` | `docs` scope에서 예시가 아닌 이메일 주소를 찾는다 |
| `codexArgs` | `[]` | `codex exec`에 넘길 인자. 예시 파일은 추론 강도를 높이는 값을 넣었다. 샌드박스를 바꾸는 인자(`-s` · `--sandbox` · `--full-auto` · `--approve-for-me` 등)나 승인 정책을 바꾸는 인자(`-c approval_policy=…`)가 있으면 리뷰를 실행하지 않고 실패로 알린다 |
| `codexTimeout` | `600` | Codex 실행 한 번의 시간 제한(초). Stop hook은 hook 제한 시간(1800초) 안에 끝나도록 남은 시간에 맞춰 이 값을 더 줄인다 |

### 프롬프트

프롬프트 파일은 설정 파일과 같은 폴더에 둔다.

- `context.md`: 스택, 규칙, 심각도 기준처럼 Codex가 알아야 할 프로젝트 정보다. 모든 scope의 기본 프롬프트에 들어간다. `context-<scope>.md`는 해당 scope에만 들어간다.
- `prompt-<scope>.md`: 이 파일이 있으면 기본 프롬프트(`plugins/cross-review/skills/review/prompts/`) 대신 그대로 쓴다.

조합된 프롬프트는 저장소 루트에서 확인할 수 있다.

```bash
bash <플러그인 경로>/skills/review/scripts/review.sh --print-prompt --scope code
```

### 동작 확인

`CROSS_REVIEW_DRY_RUN=1`을 주면 Codex를 호출하지 않고 대상 파일과 변경분 해시만 출력한다.

```bash
echo '{"session_id":"x","transcript_path":"<세션 기록 jsonl>","cwd":"<프로젝트 폴더>"}' \
  | CROSS_REVIEW_DRY_RUN=1 bash plugins/cross-review/skills/review/scripts/stop-hook.sh
```

## 샘플 출력

실제 리뷰 결과와 그 결과에 대한 판정 표다. 프로젝트 고유 이름과 작업 번호만 바꿨다.

### Codex 리뷰 결과

결과 파일 `<output>/YYYY-MM/DD/HHMMSS.md`의 내용이다.

```markdown
### [중간] 가입 미완료 회원은 로그인 후 인증 화면으로 돌아오지 못한다
- 위치: src/pages/auth/VerifyEmailPage.tsx:30
- 문제: 새 인증 화면은 `RequireAuth`의 로그인 복귀에 의존하지만, 기존 로그인 처리는 가입 미완료 회원을 가입 폼으로 보내므로 인증이 실행되지 않는다.
- 근거: `profileCompleted=false`인 회원이 로그아웃 상태에서 인증 링크를 열면 로그인으로 이동한다. 이후 `src/pages/auth/LoginPage.tsx:41–45`는 일부 링크만 복귀 예외로 인정하고, 가입 폼으로 이동하면서 `verifyToken`이 담긴 state도 전달하지 않는다. 새 테스트는 로그인 화면을 `<p>`로 대체해 이 흐름을 검증하지 않는다.
- 제안: 이메일 인증 링크도 로그인 후 원래 화면으로 복귀하도록 연결하고, 실제 로그인 페이지를 포함한 가입 미완료 회원 테스트를 추가한다.

### [낮음] 새 인증 요청에 대응하는 백엔드 엔드포인트가 현재 저장소에 없다
- 위치: src/member/myInfoApi.ts:76
- 문제: 추가한 `POST /members/me/email-verification`을 처리할 API가 현재 백엔드에 없어 실제 서버에서는 인증을 완료할 수 없다.
- 근거: 백엔드 전체 검색 결과 해당 매핑이 없으며, `backend/src/main/java/com/example/member/controller/MemberController.java:97` 부근에는 재발송 API만 존재한다. 새 테스트는 인증 성공 응답을 모킹한다. 별도 BE PR에서 구현·배포할 예정인지는 확인되지 않아 통합 시점의 영향은 불확실하다.
- 제안: 해당 인증 API를 제공하는 BE 변경을 선행 의존성으로 확인하고 실제 서버와 연동 검증한다.
```

### Claude의 판정 표

| 항목 | 판정 | 근거 |
|---|---|---|
| [중간] 가입 미완료 회원이 로그인한 뒤 인증 화면으로 돌아오지 못함 (`VerifyEmailPage.tsx:30`) | **[수용]** | 앞의 리뷰들과 같은 지적입니다. 다음 작업 항목에서 `LoginPage`가 가입 폼보다 인증 링크 화면으로 먼저 돌아가게 고치고, 실제 로그인 화면을 연결한 테스트를 추가합니다. |
| [낮음] `POST /members/me/email-verification`을 처리할 BE API가 아직 없음 (`myInfoApi.ts:76`) | **[보류]** | 사실이지만 계획서에 이미 들어 있는 의존 관계입니다. 프런트엔드 PR은 백엔드 PR 다음에 올리고, 백엔드의 인증 확인 API는 아직 시작하지 않았습니다. 그 API가 나오면 실제 컨트롤러 · 에러 코드 · DTO와 대조하고, e2e로 실제 서버와 연결해 확인합니다. |

## 알려진 한계와 로드맵

실제 사용 기록(Codex 실행 723건)과 외부 리뷰에서 찾은 한계다. 번호는 로드맵에서 그대로 쓴다.

| # | 한계 | 영향 | 로드맵 |
|---|---|---|---|
| 3 | 지난 판정을 다음 리뷰에 넘기지 않는다 | 한 줄만 고쳐도 그 scope의 diff 전체를 다시 리뷰하고, [반박]한 지적이 또 나온다. 같은 지적이 연속 세 번 나온 적이 있다 | 3단계 |
| 4 | 편집 도구로 고친 파일만 대상으로 한다 | Bash(`rm`, `git mv`, `sed -i`, 코드 생성 스크립트)로 바꾼 파일은 빠진다. 편집 도구로 고친 적이 있는 파일을 지운 경우는 삭제로 잡힌다 | 4단계 |
| 5 | `base`가 `session`일 때 세션 시작 커밋이 HEAD의 조상이 아니면 커밋 전 변경만 리뷰한다 | 시작 커밋을 amend하거나 rebase로 다시 쓰면 세션 중에 커밋한 변경이 리뷰에서 빠진다. 브랜치를 바꾼 경우와 구분하지 못한다 | 4단계 |
| 7 | diff 크기에 상한이 없다 | 큰 생성 파일을 Write로 만들면 그대로 프롬프트에 들어간다. 지금까지 435KB까지는 정상적으로 리뷰됐다 | 5단계 |
| 13 | 리뷰어가 Codex CLI로 고정되어 있다 | 다른 회사의 모델(Gemini 등)을 리뷰어로 쓰거나 Codex와 함께 쓸 수 없다. Codex를 실행하는 곳은 `review.sh`의 한 줄뿐이다. 하지만 읽기 전용 검사와 설정 키 `codexArgs` · `codexTimeout`이 Codex를 전제로 한다 | 6단계 |

### 2026-12-07 저장소 점검에서 확인한 보완 사항

아래 항목은 아직 해결하지 않았다. README, 셸 스크립트 5개, 프롬프트, 설정 예시와 hook 구성을 점검했다. 재현은 Git Bash의 임시 저장소에서 했고, 실제 Codex 호출과 Claude Code hook 연동은 실행하지 않았다. 셸 스크립트 5개는 모두 `bash -n` 구문 검사를 통과했다.

| # | 우선도 | 보완 사항 | 확인 방법 | 개선 방향 |
|---|---|---|---|---|
| 19 | 높음 | 잘못된 JSON 설정을 읽어도 기본값으로 계속 진행한다 | 문법이 깨진 설정에서 `jq` 오류가 나도 fingerprint가 생성되는 것을 재현했다. docs scope에서는 이메일 검사까지 꺼져, 실제 주소가 있어도 `CLEAN`을 반환했다 | 실행 전에 JSON 문법과 필드 타입을 검증하고, 설정 읽기에 실패하면 리뷰를 중단한다 |
| 20 | 높음 | Git 오류를 변경 없음으로 처리한다 | 수정된 추적 파일이 있는 저장소에서 기준점을 `INVALID_REF`로 주자 Git 오류 뒤 `EMPTY_DIFF`, 종료 코드 0을 반환했다. 첫 커밋 전 저장소에서 `git add`만 한 파일도 `EMPTY_DIFF`로 끝났다 | diff 생성 명령의 종료 코드를 검사하고 실패를 상위 호출자에게 전달한다 |
| 21 | 중간 | 문서 검사 실패를 지적 없음으로 처리한다 | `forbidden.pattern`을 `[`로 두자 `awk`가 잘못된 정규식으로 중단됐지만 `CLEAN`을 반환했다. 함께 둔 `AKIA…` 패턴도 검사하지 못했다 | 검사가 성공했을 때만 빈 결과를 `CLEAN`으로 처리한다 |
| 22 | 중간 | 예시 이메일과 같은 줄의 실제 이메일을 놓친다 | `user@example.com and employee@company.org`는 `CLEAN`이지만 실제 주소만 남기면 탐지됐다. 같은 줄에 `a@b.com`이 있어도 실제 주소를 놓쳤다 | 주소를 각각 추출한 뒤 예시 도메인을 제외한다 |
| 23 | 낮음 | 설정이나 프롬프트를 바꿔도 동일 diff는 재검사하지 않는다 | 코드 흐름 확인. fingerprint는 diff만 해시하고, Stop hook은 이전 해시와 같으면 건너뛴다 | 유효 설정과 프롬프트도 fingerprint에 포함한다 |
| 24 | 낮음 | 자동 회귀 테스트와 CI가 없다 | 저장소 파일 구성 확인 | 오류 처리, 재시도, worktree 설정 탐색과 기존 수정 사례를 재현 가능한 테스트로 남긴다 |
| 25 | 낮음 | 수동 리뷰 스킬에 `CLEAN` 처리 안내가 없다 | 스크립트는 `CLEAN`을 반환하지만 스킬은 `EMPTY_DIFF`와 `FAILED` 외의 출력을 파일 경로로 읽도록 안내한다 | `CLEAN`이면 지적 없음으로 보고하고 종료하도록 절차에 명시한다 |
| 26 | 낮음 | 필수 도구 `timeout`의 안내와 사전 점검이 빠져 있다 | 실행 코드는 `timeout`을 쓰지만 README 요구 사항과 도구 검사 목록에는 없다 | 요구 사항과 설정 조사 · hook의 필요한 도구 검사에 반영한다 |

구현 위치와 주의할 점은 다음과 같다.

- **설정 검증(19):** [`lib.sh`](plugins/cross-review/skills/review/scripts/lib.sh)의 `cfg_value` · `cfg_list`는 `jq` 오류를 호출자에게 전달하지 않는다. 이때 `exclude`도 빈 목록으로 처리될 수 있어, 제외하려던 파일이 리뷰 대상에 포함될 위험이 있다. docs scope는 [`review.sh`](plugins/cross-review/skills/review/scripts/review.sh)에서 `forbidden` · `emailCheck`를 `jq`로 직접 읽는데, 여기서도 실패를 확인하지 않는다. 설정이 깨지면 금지 패턴은 비고 이메일 검사는 꺼진다. 잘못된 설정을 기본값으로 대체하지 않아야 한다.
- **Git 오류 처리(20):** [`review.sh`](plugins/cross-review/skills/review/scripts/review.sh)의 diff 생성과 파일 목록 수집에서 실패를 확인해야 한다. 새 파일이 섞이면 추적 파일의 diff 생성에 실패해도 새 파일만으로 리뷰할 수 있다. Stop hook은 기준점으로 `HEAD`나 조상으로 확인한 세션 시작 커밋만 쓰므로, `INVALID_REF` 같은 오류는 주로 수동 실행에서 생긴다. 다만 첫 커밋 전 저장소에는 `HEAD`가 없어서, Stop hook에서도 스테이징한 파일이 아무 메시지 없이 빠진다. `git diff --no-index`는 차이가 있으면 1을 반환한다. git 2.35에서는 파일에 접근하지 못해 `error: Could not access`를 낼 때도 1을 반환했다. 종료 코드만으로는 둘을 구분할 수 없으므로, stderr를 함께 보거나 diff 전에 파일을 읽을 수 있는지 확인한다. 기존 해결 항목 8은 출력이 비었을 때만 감지하므로, `EMPTY_DIFF`나 일부 변경의 해시가 반환되는 이 경우는 잡지 못한다.
- **문서 검사(21 · 22):** 같은 스크립트의 `HITS` 계산에서는 `awk` 종료 상태를 확인하지 않고 결과 문자열만 본다. 패턴 하나가 잘못되면 `awk` 전체가 멈춰, 다른 패턴과 이메일 검사도 끝까지 실행되지 않는다. 이메일 예외 조건도 개별 주소가 아닌 줄 전체에 적용한다. 예외 정규식의 `[a-z]\.com`은 `a@b.com`이나 `@x.com`에도 걸려서, 같은 줄의 실제 주소를 가린다.
- **캐시 무효화(23):** [`review.sh`](plugins/cross-review/skills/review/scripts/review.sh)의 fingerprint와 [`stop-hook.sh`](plugins/cross-review/skills/review/scripts/stop-hook.sh)의 이전 해시 비교가 대상이다. `forbidden` · `emailCheck`를 강화하거나 `context.md` · 프롬프트를 고쳐도 diff가 같으면 다음 Stop에서 건너뛴다. 상태는 세션마다 따로 저장하고, diff가 조금이라도 바뀌면 다시 검사한다. 영향이 같은 세션에서 diff가 그대로인 동안으로 한정되므로 우선도는 낮음으로 둔다.
- **수동 실행과 도구 안내(25 · 26):** [리뷰 스킬](plugins/cross-review/skills/review/SKILL.md), [`survey.sh`](plugins/cross-review/skills/setup/scripts/survey.sh), 두 hook의 도구 검사 목록을 실제 스크립트의 반환값과 의존성에 맞춘다. Windows에서는 `C:\Windows\System32\timeout.exe`도 PATH에 있어서, GNU `timeout`이 없어도 `command -v timeout`이 성공한다. 도구 검사에서는 `timeout --version` 출력으로 GNU coreutils인지 확인한다.

### 해결한 한계

| # | 한계 | 해결 방법 |
|---|---|---|
| 1 | Codex 실행마다 시간 제한이 없었다. hook이 1800초 제한에 걸리면 이미 끝난 리뷰 결과도 Claude에 전달되지 않았고, 실패한 변경분은 내용이 바뀌기 전까지 다시 리뷰하지 않았다 | Codex 실행마다 `codexTimeout`을 두고, hook 제한 시간 안에 끝나도록 남은 시간에 맞춰 줄인다. 남은 시간이 120초보다 적으면 그 scope는 다음 Stop으로 미룬다. 실패한 변경분은 다음 Stop에서 한 번 더 시도한다 |
| 2 | 기본 프롬프트 파일이 CRLF면 `{{PROJECT_CONTEXT}}` 줄을 찾지 못했다. `context.md`가 빠진 채 리뷰됐다 | 프롬프트를 읽을 때 줄 끝의 CR을 지운다 |
| 6 | 결과 파일 이름을 초 단위 시각과 scope로만 정했다. 두 세션이나 두 저장소의 리뷰가 같은 초에 시작되면 결과를 덮어썼다 | 이름이 이미 있으면 실패하는 방식(noclobber)으로 결과 파일을 만들고, 이름이 겹치면 `-2`부터 번호를 붙인다. `.diff`와 `.err`도 같은 이름을 쓴다 |
| 8 | `review.sh`가 일찍 실패해 해시가 비어도 경고 없이 넘어갔다. 그 턴의 리뷰가 빠진 것을 알 수 없었다 | 해시가 비면 변경분을 계산하지 못했다고 오류 첫 줄과 함께 알리고, 상태는 기록하지 않는다. 리뷰 중 `review.sh`가 결과 경로 없이 끝난 경우도 실패로 보고 한 번 더 시도한다 |
| 9 | 오래된 상태 폴더를 지울 때 폴더의 수정 시각을 봤다. 상태 파일을 덮어써도 이 시각은 바뀌지 않아, 15일 넘게 쉬었던 세션을 이어 하면 첫 Stop에서 자기 상태 폴더를 지웠다 | Stop마다 이 세션의 상태 폴더 시각을 갱신한 뒤 오래된 폴더를 지운다 |
| 10 | 지적이 없어도 결과를 Claude에 넘겨 턴을 이어 가게 했다. 실제 결과의 52%가 "없음"이었다 | 지적이 있는 결과만 Claude에 넘긴다. 지적 없음, 실패, 미룸은 `systemMessage`로 사용자에게만 알린다 |
| 11 | Codex 샌드박스를 스크립트에서 고정하지 않았다. Codex 설정에 다른 `sandbox_mode`가 있으면 리뷰어가 파일을 쓸 수 있었다 | `codex exec -s read-only`로 실행한다. `-s`가 `-c sandbox_mode`보다 우선하는 것은 실제 Codex로 확인했다. 샌드박스를 바꾸거나 끄는 인자가 `codexArgs`에 있으면 실행하지 않는다 |
| 12 | 지적이 없을 때의 알림이 눈에 잘 띄지 않았다. 알림 첫 줄은 "Codex 교차 리뷰"뿐이고 결과는 다음 줄에 있었다 | 알림 첫 줄에 결과를 쓴다. 모두 지적 없음이면 `교차 리뷰: 지적 없음(backend code)`처럼 한 줄로 끝낸다. 실패나 미룸이 섞이면 첫 줄에 종류별 건수를 쓰고 아래에 내용을 쓴다. 리뷰가 답변 뒤 1~2분 걸리는 점은 그대로여서, 알림 자체를 놓칠 수는 있다 |
| 14 | 설정 파일이 있어도 `jq` 같은 필요한 도구가 PATH에 없으면 hook이 아무 메시지 없이 끝났다. 새 PC에서 jq를 설치하기 전에 띄운 Claude Code는 바뀐 PATH를 물려받지 못해 리뷰가 한 번도 실행되지 않았는데, 알림이 없어 원인을 찾기 어려웠다 | 설정 파일이 있으면 SessionStart hook과 Stop hook이 먼저 도구를 확인하고, 없는 도구를 `systemMessage`로 알린다. jq가 없어도 알릴 수 있도록 JSON을 직접 만든다. codex가 없으면 code · design 리뷰를 실패로 알리되 해시를 기록하지 않아, 설치한 뒤 다음 Stop에서 그 변경분을 리뷰한다 |
| 15 | Codex 승인 정책을 스크립트에서 고정하지 않았다. Codex 기본값(`on-request`)인 PC에서는 `codex exec`가 승인 요청을 받는 즉시 거절한다는 경고를 `.err`마다 남겼고, 승인 처리 방식이 PC마다 Codex 설정에 따라 달랐다. `codexArgs`의 `--approve-for-me`는 샌드박스를 `workspace-write`로 바꾸는데도 막지 않았다 | `codex exec -s read-only -c approval_policy="never"`로 실행한다. 실제 Codex에서 `approval: never`로 실행되고 경고가 사라지는 것을 확인했다. 승인 정책을 바꾸는 인자와 `--approve-for-me`가 `codexArgs`에 있으면 실행하지 않는다 |
| 16 | 이 세션이 고친 파일만 고를 때 `grep -Fxif`를 썼다. Git for Windows 2.45.1에 들어 있는 grep 3.0은 C 로캘에서 `-F`와 `-i`를 함께 쓰면 비정상 종료한다. `LANG`이 비어 있는 환경에서는 대상 파일이 모두 빠져 변경분이 없는 것으로 처리됐고, 리뷰가 아무 메시지 없이 건너뛰어졌다. 저장소 루트에는 `grep.exe.stackdump`가 남았다 | C 로캘의 `awk`로 비교한다. `map_to_repos`처럼 ASCII만 소문자로 바꾸고 한글 경로는 바이트 단위로 비교한다. 같은 PC에서 `LANG` 없이 한글 · 공백 경로, 대소문자, CRLF 목록을 시험했다 |
| 17 | 설정 파일이 없는 프로젝트에서도 hook이 끝나는 데 시간이 걸렸다. Stop hook은 설정을 찾기 전에 jq를 실행했고(Windows에서 한 번에 수백 ms), 설정을 찾을 때 상위 폴더마다 `dirname` 프로세스를 띄웠고, worktree가 아니어도 git을 실행했다. Windows 11과 Git Bash에서 Stop hook은 약 0.4초, SessionStart hook은 약 0.3~0.4초 걸렸다. user 스코프로 설치하면 모든 프로젝트에서 응답마다 이 시간이 더해진다 | 설정 파일을 jq보다 먼저 찾는다. 상위 폴더는 문자열로 구하고, 본 작업 트리는 올라오는 길에 `.git` 파일(worktree 표시)을 지났을 때만 git에 묻는다. 설정이 없으면 두 hook 모두 약 0.15초(worktree는 약 0.19초)에 끝난다. 일반 저장소, 하위 폴더, worktree, 한글 · 공백 경로, 상위 폴더 설정을 포함한 15개 경로에서 설정 탐색 결과가 수정 전과 같았다 |
| 18 | README가 특정 프로젝트에만 설치하는 방법으로 `--scope local`을 안내했다. local 스코프는 그 폴더의 `.claude/settings.local.json`에서만 플러그인을 켜는데, git이 추적하지 않는 이 파일은 worktree에 없다. worktree에서 연 세션(옆 폴더와 `.claude/worktrees/` 아래 모두)에서는 플러그인이 로드되지 않아, 본 작업 트리의 설정을 찾는 기능이 쓰일 수 없었다. 프로젝트마다 `marketplace add`를 빠뜨려도 다른 프로젝트에서 받아 둔 사본으로 설치가 성공해, 새 PC에서야 실패가 드러났다 | user 스코프로 PC마다 한 번 설치하도록 안내한다. 어느 프로젝트를 리뷰할지는 설정 파일로 정한다. 설치 확인(`claude plugin details`), 갱신 명령, 새 PC에서 시작하는 순서를 README에 적었다 |

### 로드맵

2026-12-07 점검 기준으로는 아래 기존 단계의 번호를 유지하되, 다음 순서로 먼저 진행하기를 권한다: **오류 처리와 설정 검증(19~22) → 회귀 테스트(24) → 리뷰 누락 방지(4 · 5 · 23)**. 수동 실행 안내와 도구 점검(25 · 26)도 함께 보완한다. 지난 판정 전달이나 리뷰어 추가는 이 동작의 신뢰성을 확보한 뒤 진행한다.

1. **Stop hook 출력 정리(완료):** 지적이 없으면 턴을 이어 가지 않고 사용자에게만 알린다(10). Codex 실행마다 시간 제한을 두고, 실패한 변경분은 다음 Stop에서 한 번 더 시도한다(1).
2. **작은 수정(완료):** 샌드박스를 `read-only`로 고정한다(11). 프롬프트 줄 끝의 CR을 지운다(2). Stop마다 상태 폴더의 시각을 갱신한다(9). 해시가 비면 경고를 남긴다(8). 결과 파일 이름이 겹치지 않게 한다(6). 알림 첫 줄에 결과를 쓴다(12).
3. **지난 판정 넘기기:** Claude가 판정 표를 결과 파일 옆에 저장하고, 다음 리뷰 프롬프트에 붙인다(3).
4. **`base: session` 보강:** 세션을 시작할 때 브랜치 이름도 기록해, 같은 브랜치에서 이력만 바뀐 경우에는 merge-base와 비교한다(5). 이 세션이 고친 파일과 같은 폴더에서 지우거나 이름을 바꾼 파일을 대상에 추가한다(4).
5. **diff 크기 상한:** 상한을 넘으면 큰 파일부터 빼고, 뺐다는 사실을 프롬프트에 적는다(7).
6. **리뷰어 분리와 이름 정리:** config에서 리뷰어를 고르고, 리뷰어마다 실행 명령 · 인자 · 시간 제한을 따로 둔다(13). 붙일 CLI는 대화 없이 한 번 실행되고, 프롬프트를 stdin으로 받고, 최종 답만 stdout으로 내보내야 한다. 읽기 전용을 보장하는 방법은 CLI마다 다르다. 그래서 리뷰어마다 파일 쓰기와 명령 실행을 막는 인자를 고정하고, 그 설정을 바꾸는 인자는 거부한다. 리뷰어를 둘 이상 쓰면 hook 시간 예산 안에 끝나도록 병렬로 실행하고 결과 파일도 리뷰어별로 나눈다. 겹치는 지적은 판정 단계에서 하나로 합친다. 설정 키 이름에서도 Codex를 뺀다. 플러그인 · 스킬 · 설정 폴더 이름은 다른 프로젝트에 설치하기 전에 `cross-review`로 바꿨다(0.2.0).

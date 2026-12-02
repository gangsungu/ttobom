# work_claude_kit

여러 프로젝트에서 같이 쓰는 Claude Code 플러그인을 모은 marketplace 저장소다.

| 플러그인 | 하는 일 |
|---|---|
| `codex-review` | Claude Code가 고친 파일을 Codex CLI로 교차 리뷰한다 |

## 설치

```bash
# <경로>: 이 저장소를 받은 로컬 경로, 또는 GitHub의 owner/repo
claude plugin marketplace add <경로>
claude plugin install codex-review@claude-kit
```

모든 프로젝트에 설치해도 설정 파일(`.claude/codex-review/config.json`)이 없는 프로젝트에서는 hook이 실행되지 않는다.
특정 프로젝트에만 설치하려면 그 프로젝트 폴더에서 두 명령에 `--scope local`을 붙인다.

## codex-review

Claude가 작성한 코드를 다른 모델인 Codex가 한 번 더 리뷰한다.
bash 4 이상, `jq`, 로그인한 Codex CLI가 필요하다. Windows에서는 Git Bash로 실행한다.

### 사용법

Claude가 응답을 마칠 때마다 Stop hook이 이번 세션에서 Edit · Write · NotebookEdit로 고친 파일을 리뷰한다.
지적이 있으면 Claude가 결과 파일을 읽고 지적마다 수용 · 반박 · 보류를 판정해 보고한다. 코드는 사용자가 승인한 항목만 다음 턴에 고친다.

직접 실행하려면 `/codex-review:review [--scope code|design|plan|docs] [base-ref]`를 입력한다.

### 동작 방식

1. 세션 기록에서 편집 도구로 고친 파일을 추출해 git 저장소별로 나눈다. 같은 폴더에서 다른 세션이 고친 파일은 대상에서 빠진다.
2. scope마다 그 파일들의 diff를 만들고, 해시를 직전 리뷰와 비교한다. 변경분이 달라진 scope만 리뷰한다.
3. 프롬프트와 diff를 `codex exec`에 넘기고 결과를 `<output>/YYYY-MM/DD/HHMMSS.md`에 저장한다. 같은 이름으로 리뷰 근거인 `.diff`와 실행 로그인 `.err`도 남긴다.
4. Stop hook이 `decision: block`으로 결과 파일 목록을 Claude에 넘긴다. Claude는 같은 턴을 이어 가며 결과를 정리한다.

| scope | 대상 | 점검 방법 |
|---|---|---|
| `code` | 코드(`*.md` · `docs/` 제외) | Codex 리뷰 |
| `design` | `paths.design` | Codex가 문서의 서술을 코드와 대조한다 |
| `plan` | `paths.plan` | Codex가 계획서를 코드 · 설계 문서 · git 이력과 대조한다. 수동으로만 실행한다 |
| `docs` | 그 밖의 문서 | 금지 패턴과 이메일 주소를 grep한다. Codex를 호출하지 않는다 |

### 설정: `.claude/codex-review/config.json`

모든 키를 생략할 수 있으며, 빈 객체 `{}`만 두어도 기본값으로 동작한다.

| 키 | 기본값 | 설명 |
|---|---|---|
| `repos` | 바로 아래 저장소 전부 | 세션 폴더가 git 저장소가 아닐 때(BE · FE 저장소 분리 등) 리뷰할 하위 저장소 |
| `stopScopes` | `["code"]` | Stop hook이 실행할 scope. `code` · `design` · `docs` 중에서 고른다 |
| `base` | `"head"` | `head`는 커밋 전 변경만 리뷰한다. `session`은 세션을 시작한 커밋부터 리뷰하므로, Claude가 세션 중에 커밋하는 프로젝트에 맞다 |
| `output` | `".claude/codex-reviews"` | 결과 폴더(프로젝트 기준). 저장소 안에 있으면 `.gitignore`(`*`)를 만든다 |
| `exclude` | `[]` | 모든 scope에서 제외할 pathspec. 예: `"lms"`, `"*.properties"` |
| `paths.design` · `paths.plan` | `docs/design` · `docs/plan` | 설계 문서와 계획서 경로 |
| `forbidden` | `[]` | `docs` scope에서 찾을 금지 패턴. `{ "label": "…", "pattern": "awk 정규식" }` |
| `emailCheck` | `true` | `docs` scope에서 예시가 아닌 이메일 주소를 찾는다 |
| `codexArgs` | `[]` | `codex exec`에 넘길 인자. 예: `["-c", "model_reasoning_effort=high"]` |

### 프롬프트

프롬프트 파일은 설정 파일과 같은 폴더(`.claude/codex-review/`)에 둔다.

- `context.md`: 스택 · 도메인 규칙처럼 Codex가 알아야 할 프로젝트 정보. 모든 scope의 기본 프롬프트에 들어간다. `context-<scope>.md`는 해당 scope에만 들어간다.
- `prompt-<scope>.md`: 이 파일이 있으면 기본 프롬프트(`plugins/codex-review/skills/review/prompts/`) 대신 그대로 쓴다.

조합된 프롬프트는 저장소 루트에서 확인할 수 있다.

```bash
bash <플러그인 경로>/skills/review/scripts/review.sh --print-prompt --scope code
```

### 동작 확인

`CODEX_REVIEW_DRY_RUN=1`을 주면 Codex를 호출하지 않고 대상 파일과 변경분 해시만 출력한다.

```bash
echo '{"session_id":"x","transcript_path":"<세션 기록 jsonl>","cwd":"<프로젝트 폴더>"}' \
  | CODEX_REVIEW_DRY_RUN=1 bash plugins/codex-review/skills/review/scripts/stop-hook.sh
```

### 주의할 점

- Codex CLI는 프롬프트와 diff를 OpenAI로 보낸다. 맥락을 파악하려고 저장소의 다른 파일도 읽을 수 있다(읽기 전용 샌드박스). 외부로 보내면 안 되는 코드가 있는 프로젝트에는 설정 파일을 두지 않는다.
- 자동 리뷰는 편집 도구로 고친 파일만 대상으로 한다. Bash로 고친 파일은 수동으로 리뷰한다.
- `base`가 `session`이어도 세션 중에 브랜치를 바꾸면 커밋 전 변경만 리뷰한다.
- Windows(Git Bash)에서 시험했다. macOS 기본 bash(3.2)에는 `mapfile`이 없고 `sha1sum` · `sha256sum`도 없어서 그대로는 동작하지 않는다.

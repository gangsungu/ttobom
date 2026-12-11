# 설정

`/cross-review:setup [프로젝트 폴더]`를 입력하면 Claude가 프로젝트를 조사해 `config.json`과 `context.md` 초안을 만든다. 키마다 근거를 붙여 초안을 보여 주고, 사용자가 확인하면 파일을 쓴다. 설정이 이미 있으면 새로 만들지 않고 무엇을 바꿀지 묻는다.
조사는 [`survey.sh`](../plugins/cross-review/skills/setup/scripts/survey.sh)가 맡는다. 저장소 구성과 `Co-Authored-By: Claude` 꼬리말이 붙은 커밋 수를 확인하고, 비밀 값이 있을 수 있는 파일, 저장소에 커밋된 빌드 결과물, 규칙 문서, 백로그로 보이는 파일을 찾는다. 비밀 값은 출력하지 않고 값으로 보이는 줄의 개수만 센다.
hook이 쓰는 도구(`jq` · `sha1sum` · `sha256sum` · `codex` · `timeout`)가 PATH에 있는지도 확인한다. `timeout`은 실행해 보고, 이름만 같은 다른 명령이면 쓸 수 없다고 적는다. 새 PC에 설치했을 때 빠진 도구를 설정 단계에서 알 수 있다.
서비스의 목적이나 다른 시스템과 같이 쓰는 DB 같은 업무 맥락은 코드로 알 수 없으므로 Claude가 사용자에게 묻는다.

직접 만들려면 다음 순서를 따른다.

1. 프로젝트 루트에 `.claude/cross-review/` 폴더를 만든다.
2. [`config.example.json`](../plugins/cross-review/examples/config.example.json)을 `config.json`으로, [`context.example.md`](../plugins/cross-review/examples/context.example.md)를 `context.md`로 복사한 뒤 프로젝트에 맞게 고친다.
   예시는 한 저장소 안에 `backend/`(Spring Boot)와 `frontend/`(React)를 둔 구성이다.
3. 결과 폴더가 저장소 안에 있으면 스크립트가 그 안에 `.gitignore`(`*`)를 만든다.

## `config.json`

모든 키를 생략할 수 있다. 빈 객체 `{}`만 두어도 기본값으로 동작한다.

hook과 `/cross-review:review`는 실행할 때마다 설정 파일을 먼저 검사한다. JSON 문법이 틀렸거나, 파일이 비었거나, 값의 형식이 아래 표와 다르면 리뷰하지 않고 틀린 키와 지금 값을 알린다. 예를 들어 `exclude`에 배열 대신 문자열을 적거나 `base`에 `"sesion"`처럼 없는 값을 적으면 걸린다. `forbidden`의 `pattern`을 awk가 정규식으로 읽지 못할 때(닫지 않은 `[`나 `(` 등)도 걸린다. 표에 없는 키는 검사하지 않는다.

| 키 | 기본값 | 설명 |
|---|---|---|
| `repos` | 바로 아래 저장소 전부 | 세션 폴더가 git 저장소가 아닐 때 리뷰할 하위 저장소. 백엔드와 프런트엔드를 별도 저장소로 둔 경우에 쓴다 |
| `stopScopes` | `["code"]` | Stop hook이 실행할 scope. `code` · `design` · `docs` 중에서 고른다 |
| `base` | `"head"` | `head`는 커밋 전 변경만 리뷰한다. `session`은 세션을 시작한 커밋부터 리뷰하므로, Claude가 세션 중에 커밋하는 프로젝트에 맞다 |
| `output` | `".claude/cross-reviews"` | 결과 폴더. 상대 경로는 프로젝트 루트 기준이다. 결과 파일 이름은 `YYYY-MM/DD/HHMMSS.md`이고, code 외의 scope는 `HHMMSS-<scope>.md`다. 같은 이름이 이미 있으면 `HHMMSS-2.md`처럼 번호를 붙인다 |
| `backlog` | 없음 | 보류한 작업을 적어 두는 파일. 상대 경로는 프로젝트 루트 기준이다. 판정 표에서 `[보류] 백로그`로 표시한 항목을 `/cross-review:backlog`가 이 파일로 옮긴다. 이 키가 없으면 그 스킬을 쓸 수 없다. 어디까지 정리했는지는 결과 폴더의 `.backlog/<세션 ID>`에 남긴다 |
| `exclude` | `[]` | 모든 scope의 diff에서 제외할 pathspec |
| `paths.design` · `paths.plan` | `["docs/design"]` · `["docs/plan"]` | 설계 문서와 계획서 경로. 배열로 적는다 |
| `forbidden` | `[]` | `docs` scope에서 찾을 금지 패턴. `label`과 `pattern`(awk 정규식)을 적는다 |
| `emailCheck` | `true` | `docs` scope에서 예시가 아닌 이메일 주소를 찾는다. 주소마다 따로 보고, `example.`로 시작하는 도메인과 `a@b.com`처럼 한 글자 도메인만 예시로 본다 |
| `codexArgs` | `[]` | `codex exec`에 넘길 인자. 예시 파일은 추론 강도를 높이는 값을 넣었다. 샌드박스를 바꾸는 인자(`-s` · `--sandbox` · `--full-auto` · `--approve-for-me` 등)나 승인 정책을 바꾸는 인자(`-c approval_policy=…`)가 있으면 리뷰를 실행하지 않고 실패로 알린다 |
| `codexTimeout` | `600` | Codex 실행 한 번의 시간 제한(초). Stop hook은 hook 제한 시간(1800초) 안에 끝나도록 남은 시간에 맞춰 이 값을 더 줄인다 |

## 프롬프트

프롬프트 파일은 설정 파일과 같은 폴더에 둔다.

- `context.md`: 스택, 규칙, 심각도 기준처럼 Codex가 알아야 할 프로젝트 정보다. 모든 scope의 기본 프롬프트에 들어간다. `context-<scope>.md`는 해당 scope에만 들어간다.
- `prompt-<scope>.md`: 이 파일이 있으면 기본 프롬프트(`plugins/cross-review/skills/review/prompts/`) 대신 그대로 쓴다. 이 파일을 두면 플러그인을 갱신해도 기본 프롬프트의 바뀐 내용이 들어가지 않으므로, 프로젝트 정보는 `context.md`에 적는다. `/cross-review:setup`을 다시 실행하면 프로젝트 정보만 덧붙인 `prompt-<scope>.md`를 `context.md`로 옮기자고 제안한다.

조합된 프롬프트는 저장소 루트에서 확인할 수 있다.

```bash
bash <플러그인 경로>/skills/review/scripts/review.sh --print-prompt --scope code
```

## 동작 확인

`CROSS_REVIEW_DRY_RUN=1`을 주면 Codex를 호출하지 않고 프롬프트에 붙일 지난 판정의 행 수, 대상 파일, 변경분 해시만 출력한다.

```bash
echo '{"session_id":"x","transcript_path":"<세션 기록 jsonl>","cwd":"<프로젝트 폴더>"}' \
  | CROSS_REVIEW_DRY_RUN=1 bash plugins/cross-review/skills/review/scripts/stop-hook.sh
```

# 테스트

`tests/cross-review/`의 bats 테스트로 교차 리뷰 플러그인의 스크립트를 확인한다. Codex는 호출하지 않는다. Codex를 실행하는 경로는 `tests/cross-review/fakes/`의 가짜 `codex`로 돌린다. git 오류는 가짜 `git`으로, 같은 초에 시작한 리뷰는 가짜 `date`로, Windows의 `System32\timeout.exe`처럼 이름만 같은 명령은 가짜 `timeout`으로 만든다.

## 실행

bash 4.4 이상, git 2.32 이상, jq, [bats-core](https://github.com/bats-core/bats-core) 1.5 이상이 필요하다. Windows에서는 Git Bash에서 실행한다. macOS의 기본 bash는 3.2이고 `timeout`이 없으므로 `brew install bash coreutils`로 설치한 뒤 실행한다.

```bash
git clone --depth 1 --branch v1.14.0 https://github.com/bats-core/bats-core.git ../bats-core
../bats-core/bin/bats tests/cross-review
```

파일 하나만 실행하려면 `../bats-core/bin/bats tests/cross-review/hooks.bats`처럼 파일 경로를 준다. 테스트는 임시 폴더에 저장소를 만든다. PC의 git 설정과 플러그인 데이터 폴더는 쓰지 않는다.

## 범위

| 파일 | 확인하는 것 |
|---|---|
| `config.bats` | 설정 파일 검사. 깨진 JSON, 빈 파일, 형식이 틀린 키, awk가 읽지 못하는 금지 패턴 |
| `diff.bats` | 리뷰할 변경분 고르기(새 파일, `--only`, 한글 · 공백 경로, 제외 규칙, scope), 여러 scope의 해시를 한 번에 구하기, git 오류 처리 |
| `review.bats` | Codex 호출 인자(읽기 전용 샌드박스, 승인 정책), 실패 · 시간 초과, 결과 파일 이름, 프롬프트 조립, 세션 ID로 지난 판정 찾기(`--session`), docs scope 검사 |
| `hooks.bats` | Stop · SessionStart hook의 알림, 같은 변경분 건너뛰기, 지난 성공 리뷰 뒤에 바뀐 부분만 보내기(실패한 리뷰, 커밋, base에서 바뀐 파일, 기록 손상, worktree, 수동 리뷰와 분리, 인덱스 · object 보존), 실패 재시도, 한 scope만 실패할 때 나머지 scope 점검, 시간 부족 미루기, 이 세션이 고친 파일만 고르기, 지난 판정 전달, `base: session`, worktree 설정 탐색, 오래된 상태 정리, 필요한 도구 확인 |
| `lib.bats` | `lib.sh`의 함수 |
| `backlog.bats` | 백로그 정리(`backlog.sh`): `[보류] 백로그` 행 고르기, 정리한 범위 기록, 설정 · 세션 오류 |
| `plugin.bats` | 스크립트 구문, hook 설정과 매니페스트, 버전 확인, 설정 조사 스크립트, 리뷰 스킬이 `review.sh`의 결과를 모두 안내하는지 |

읽기 권한이 없는 새 파일을 다루는 테스트는 Windows와 root 계정에서 건너뛴다. 이 환경에서는 `chmod 000`으로 읽기를 막을 수 없다.

## CI

`.github/workflows/test.yml`이 PR, `main`에 push, 수동 실행 때마다 `ubuntu-latest` · `windows-latest` · `macos-latest` 러너에서 테스트를 실행한다.

macOS에서는 bash와 coreutils만 Homebrew로 설치하고, sed · awk · touch 같은 나머지 명령은 macOS 기본(BSD) 명령으로 테스트한다. 테스트에는 GNU에만 있는 옵션(`sed -i`, `touch -d` 등)을 쓰지 않는다.

Windows용 테스트를 쓸 때는 다음을 지킨다.

- jq는 `-r` 출력의 줄바꿈을 CRLF로 낸다. hook 출력의 값은 `helpers.bash`의 `field`로 꺼내 CR을 지운 뒤 비교한다.
- 테스트가 만든 경로와 git이 내는 경로가 다를 수 있다(짧은 이름 `RUNNER~1`). 세션 기록에 적을 저장소 경로는 `top`으로 git에서 받는다.
- 프로세스를 띄우는 비용이 커서 Linux보다 몇 배 느리다. `git config`처럼 파일 한 번 쓰기로 대신할 수 있는 명령은 실행하지 않는다.

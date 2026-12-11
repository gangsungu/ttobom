# 설치

설치와 설정은 따로 한다. 설치는 PC마다 한 번 하고, 설정(`/cross-review:setup`)은 리뷰할 프로젝트마다 한다. 설정은 [설정 문서](configuration.md)에 있다.

## 요구 사항

- Claude Code(플러그인과 hook을 지원하는 버전)
- bash 4 이상, git, `jq`, `sha1sum` · `sha256sum`, coreutils의 `timeout`. Windows에서는 Git Bash로 실행한다.
  Codex 리뷰 시간을 제한하는 `timeout`은 Git for Windows와 대부분의 Linux에 들어 있고, macOS에서는 `brew install coreutils`로 설치한다.
  Windows에는 이름만 같은 `C:\Windows\System32\timeout.exe`도 있다. PATH에서 `System32`가 Git for Windows의 `usr\bin`보다 앞에 있으면 이 명령이 먼저 잡혀, setup 조사와 hook이 `timeout`을 쓸 수 없다고 알린다. 그때는 `usr\bin`을 `System32`보다 앞으로 옮긴다.
- 로그인까지 마친 Codex CLI

hook은 Claude Code 프로세스의 PATH로 실행된다. 이미 떠 있는 프로세스는 바뀐 PATH를 물려받지 못하므로, 도구를 새로 설치했으면 Claude Code를 다시 시작해야 hook이 그 도구를 찾는다.
Windows에서 `winget install jqlang.jq`로 설치하면 사용자 PATH가 바뀌지만, 이 값은 새로 시작한 프로세스에만 적용된다. Claude Code를 띄운 터미널 앱(Windows Terminal · VS Code · IntelliJ 등)의 창을 모두 닫았다 다시 연다. 앱에 따라 새 탭이나 새 창은 예전 PATH를 그대로 물려받는다.
설치한 뒤에는 Claude Code에서 `! jq --version`을 입력해 hook과 같은 PATH에서 찾는지 확인한다. `/cross-review:setup`의 조사 결과에도 도구마다 찾은 경로가 나온다.

Windows 10과 Git Bash에서 시험했다. macOS 기본 bash(3.2)에는 `mapfile`이 없고 `sha1sum` · `sha256sum`도 없어서 그대로는 동작하지 않는다. Linux에서는 아직 시험하지 않았다.

## 설치하기

```bash
claude plugin marketplace add gangsungu/claude-kit
claude plugin install cross-review@claude-kit
```

marketplace는 GitHub 저장소로 등록한다. 비공개 저장소이므로 PC에 이 저장소를 받을 수 있는 git 인증이 있어야 한다.
이 저장소를 받은 로컬 폴더는 marketplace로 등록하지 않는다. 로컬 폴더를 등록하면 세션이 스킬을 캐시가 아니라 그 폴더에서 바로 불러온다. 그 폴더에서 작업 브랜치로 바꾸면, 다른 프로젝트의 세션도 갱신 없이 작업 중인 코드를 쓴다([해결한 한계 30](limitations.md#해결한-한계)).

두 명령은 user 스코프(기본값)로 실행한다. hook은 모든 프로젝트에서 실행되지만, 설정 파일을 찾지 못하면 jq도 부르지 않고 바로 끝난다. Windows 11과 Git Bash에서 hook 한 번에 약 0.15초, worktree에서는 약 0.19초 걸렸다.
설치한 뒤 Claude Code를 다시 시작하고, 프로젝트 폴더에서 플러그인이 켜졌는지 확인한다. 켜져 있으면 플러그인 정보가, 아니면 `not found`가 나온다.

```bash
claude plugin details cross-review@claude-kit
```

`--scope local`은 권장하지 않는다. local 스코프는 그 폴더의 `.claude/settings.local.json`에서만 플러그인을 켠다.

- 이 파일은 git이 추적하지 않아 git worktree에는 없다. worktree에서 연 세션에서는 플러그인이 로드되지 않으므로, 본 작업 트리의 설정을 찾는 기능도 쓸 수 없다.
- 설치 명령 두 개를 프로젝트마다, PC마다 다시 실행해야 한다. `marketplace add`를 빠뜨려도 다른 프로젝트에서 받아 둔 marketplace 사본이 있으면 `install`이 성공해서, 빠뜨린 것을 새 PC에서야 알게 된다.
- `claude plugin list`는 프로젝트마다 설치한 기록을 경로 없이 같은 이름으로 나열한다. 어느 프로젝트의 기록인지는 `claude plugin list --json`의 `projectPath`로 확인한다.

설치한 뒤 리뷰할 프로젝트에서 `/cross-review:setup`을 입력해 설정 파일을 만든다. 그다음부터 Claude가 응답을 마칠 때마다 리뷰가 자동으로 실행된다. 지적이 있으면 Claude가 판정 표를 쓰고, 지적이 없거나 Codex 실행이 실패하면 사용자에게만 알린다. 직접 실행하려면 `/cross-review:review [--scope code|design|plan|docs] [base-ref]`를 입력한다.
판정 표에서 `[보류] 백로그`로 표시한 항목은 세션을 마칠 때 `/cross-review:backlog`로 백로그 파일에 옮긴다. 설정에 `backlog` 키가 있어야 한다.

## 갱신

플러그인은 설치할 때 Claude Code의 플러그인 캐시로 복사되고, 세션은 그 사본을 불러온다. 갱신하면 GitHub의 main을 다시 받으므로, PR을 머지한 뒤에 갱신한다. 갱신한 뒤에는 Claude Code를 다시 시작한다.

```bash
claude plugin marketplace update claude-kit
claude plugin update cross-review@claude-kit
```

다시 시작한 뒤 Claude Code에서 `/cross-review:version`을 입력해 새 버전이 나오는지 확인한다. 이 커맨드는 지금 세션이 불러온 플러그인 사본의 버전과 설치 경로를 출력한다. jq가 없어도 동작한다. 설치 경로가 플러그인 캐시(`~/.claude/plugins/cache/claude-kit/cross-review/<버전>`)가 아니면 marketplace를 로컬 폴더로 등록한 것이다.

## 머지 전에 시험하기

머지하기 전에 바꾼 내용을 시험할 때는 시험용 세션 하나만 이 저장소의 작업 폴더로 띄운다. 그 세션에서는 설치한 사본 대신 작업 폴더의 플러그인을 불러오고, 다른 세션은 설치한 사본을 계속 쓴다.

```bash
claude --plugin-dir <이 저장소를 받은 경로>/plugins/cross-review
```

## 로컬 폴더로 등록했던 PC 옮기기

로컬 폴더를 marketplace로 등록했던 PC는 marketplace를 지우고 GitHub로 다시 등록한 뒤 플러그인을 다시 설치한다. marketplace를 지우면 거기서 설치한 기록과 플러그인 데이터 폴더(`~/.claude/plugins/data/cross-review-claude-kit`, 세션 상태)도 함께 지워진다. 프로젝트의 `.claude/settings.local.json`에 로컬 폴더를 가리키는 `extraKnownMarketplaces.claude-kit`이 남아 있으면 그 항목도 지운다. marketplace를 지운 뒤에는 `claude plugin marketplace remove --scope local`이 이 선언을 찾지 못하므로 파일에서 직접 지운다.

```bash
claude plugin marketplace remove claude-kit
claude plugin marketplace add gangsungu/claude-kit
claude plugin install cross-review@claude-kit
```

## 새 PC에서 시작하기

1. [요구 사항](#요구-사항)의 도구를 설치하고 Codex CLI에 로그인한다. 이 저장소는 비공개이므로 GitHub에 접근할 git 인증도 설정한다. 도구를 새로 설치했으면 Claude Code를 띄울 터미널 앱을 완전히 닫았다 다시 연다.
2. [설치하기](#설치하기)의 두 명령으로 플러그인을 설치하고, Claude Code를 시작해 `claude plugin details cross-review@claude-kit`로 확인한다. Claude Code 안에서는 `/cross-review:version`으로 버전을 확인한다.
3. 리뷰할 프로젝트마다 `/cross-review:setup`을 실행한다. 설정 파일을 `.gitignore`에 넣은 프로젝트는 설정이 다른 PC로 옮겨지지 않으므로 PC마다 다시 만든다. 설정을 커밋한 프로젝트는 저장소를 받으면 설정도 함께 온다.

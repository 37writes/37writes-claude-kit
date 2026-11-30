검증자: Codex · 실제 모델 ID: `global.openai.gpt-6.2-astra` (Orca Dispatch `ctx_66d437b444ed`의 `projection.provider`)

# guard 완화 S4 독립 검증

**판정: 지정 회귀 검사는 모두 통과했다. S5 실배포 전에는 평시 배포의 검사 계약을 보완해야 한다.** 특히 프로필의 테스트를 실행하지 않은 경우도 성공한 단계로 기록하며, 모드 재확인과 배포 시작 사이에는 전체 assembly를 읽는 시간이 남는다. 아래에서 실행 관측과 정적 검토를 구분했다.

## 재실행과 범위

`git log --oneline main..HEAD`의 대상은 `d8cc7d0`, `7fb9ce6`, `03189e1`, `fb8a154`다. 테스트의 HOME·TMPDIR을 이 worktree 아래에 두고, Python 바이트코드 쓰기를 끄고 Git 전송은 로컬 파일로 제한했다. `test_deploy_gate.sh`가 만드는 원격은 임시 bare 저장소다. 프로젝트 원격 push, AWS 호출, 실제 CDK 설치·배포는 하지 않았다.

| 명령 | exit | 관측 |
|---|---:|---|
| `sh scripts/test_guard.sh` | 0 | 201건 |
| `sh scripts/test_deploy_gate.sh` | 0 | 56건 |
| `sh scripts/test_plans.sh` | 0 | 32건 |
| `sh scripts/test_profile_check.sh` | 0 | 19건 |
| `env -u ORCA_STRUCTURED_SESSION -u ORCA_AGENT_SESSION_ID sh scripts/test_away.sh` | 0 | 245건 |
| `sh scripts/test_away_deploy.sh` | 0 | 232건 |
| `claude plugin validate .` | 0 | `Validation passed with warnings`. 루트 CLAUDE.md 로드 경고와 배포 디렉터리 별도 진단(LICENSE·아이콘)이 있다. |
| `wc -l skills/harness/SKILL.md` | 0 | 163줄 ≤ 170 |

`git diff --stat main...HEAD`: 15파일, +771/−60. `.claude-plugin` 매니페스트 2개, CLAUDE.md·README.md, 계획과 반박 보고서, scripts의 구현 3개와 지정 테스트 3개, harness·init·release만 변경됐다. `git diff --quiet main...HEAD -- hooks/hooks.json macos`는 0. 지정한 `git diff main...HEAD | grep -nE 'AKIA|secret|api[_-]?key|BEGIN .*PRIVATE'`는 일치 0줄(grep 1). 이 결과는 지정 패턴에 한정한다.

## 기존 계약

- **guard**: `git show main:scripts/test_guard.sh`의 원본을 격리 폴더에 복사해 main 구현과 HEAD 구현에 각각 실행했다. `hooks.json`은 동일 파일을 사용했다. 양쪽 모두 175/175, exit 0. 기존 예상 판정을 변경한 사례가 없었다.
- **티켓**: 같은 방법으로 main의 `test_away_deploy.sh`를 양쪽에 실행했다. 양쪽 102/102, exit 0. `finish`의 정상 응답 키 `ok,result,stack,message,steps,diff,log`와 예외 응답 `ok,error,message`가 유지된다. 티켓 결과는 `deployed`·`no_changes`(0), `refused`(3), `blocked`(4), `failed`(5); 인자 오류 2, 그 밖의 예외 1이다. 새 `blocked_diff`와 `check_failed`를 유효 티켓 경로의 4에 섞지 않는다. 티켓의 Custom Resource 차단은 공용 검사기가 더 엄격해진 동작이고, 기존 입력·출력 모양이 바뀐 것은 아니다.
- **`away.active()`**: 격리 상태 파일로 main과 HEAD의 `active(100)`을 대조했다. 파일 없음·깨진 JSON·잘못된 타입·만료 경계·정상 활성·최대 기간 초과는 같은 결과였다. 다만 함수 본문이 같아도 로더 변경으로 **모든 입력에서 불변은 아니다**. F9 참조.

## 결함 (심각도순)

1. **F1 높음 — 테스트가 있는지 모르는 상태를 ‘테스트 통과’로 취급한다.** 확인 명령: `sed -n '388,405p' scripts/away.py; sed -n '249,268p' scripts/away_deploy.py`. 기대: 프로필 테스트가 미정이거나 줄을 읽지 못하면 `check_failed`로 중단하고, `없음 (확인함)`은 별도 정책으로 다룬다. 실제(정적): 테스트 줄 누락·빈 값·`미정`은 빈 명령 목록이다. 실행기는 이를 `ok: True`로 기록하고 synth로 간다. 테스트 줄도 kit 블록 내부로 한정하지 않고 문서 전체의 첫 일치에서 읽는다. 티켓에서 쓰던 파서를 평시 승인 경로에 재사용한 결과다.
2. **F2 높음 — 최종 모드 확인과 배포 시작이 분리돼 있다.** 확인 명령: `sed -n '297,319p' scripts/away_deploy.py`. 기대: 검사 중 자리 비움으로 전환하면 티켓 없는 배포를 시작하지 않는다. 실제(정적): 잠금은 모드를 읽은 직후 풀린다. 이후 프로필을 Git에서 다시 읽고 assembly 전체를 해싱한 뒤 모드를 다시 읽지 않고 배포를 시작한다. 대형 자산에서는 이 구간이 길어진다. 기존 테스트는 diff 대기 중 모드를 바꾸므로 이 구간의 보장이 아니다. 실제 동시 배포는 실행하지 않았다.
3. **F3 높음·조건부 — assembly 검증 범위가 파일을 읽는 쪽의 범위와 같다고 보장하지 못한다.** 확인 명령: `sed -n '194,214p;308,319p' scripts/away_deploy.py`. 기대: 최종 소비되는 입력 바이트가 같거나, 고정할 수 없는 입력은 거절한다. 실제(정적): 일반 파일은 내용까지 해시하지만 링크는 대상 경로 문자열만 해시하며, assembly 밖 참조를 독립적으로 검증하지 않는다. 실제 CDK가 이 프로젝트에서 그런 자산을 생성하거나 소비하는지는 미확인이다. S5 전 self-contained assembly만 받는 조건을 정하는 것이 좋다.
4. **F4 높음 — ‘모르는 diff 줄이면 중단’이 모든 줄에 적용되지 않는다.** 확인 명령: `sed -n '95,137p' scripts/away_deploy.py`. 기대: 변경 아래 상세 줄이라도 해석하지 못하면 `unknown`이어야 한다. 실제(정적): 변경에 딸린 들여쓴 줄은 별도의 문법 검증이 없다. 전역 위험 패턴 검사는 남지만, 알려진 위험 단어가 없다는 것이 그 줄의 의미를 해석했다는 증거는 아니다. 이는 기존 공용 검사기의 한계로, 이 브랜치에서 평시 무확인 경로에도 적용된다. 실제 위험 변경이 배포됐다는 관측은 없다.
5. **F5 중간 — init이 안내한 폴더별 테스트 표기를 실행기가 거절한다.** 독립 시나리오 A 참조. 정상 프로필인데 테스트조차 실행되지 않아 `4/check_failed`가 된다.
6. **F6 중간 — 추가하는 리소스 이름을 삭제 동작으로 오인한다.** 독립 시나리오 B 참조. 추가만 있는 diff에서 `4/blocked_diff`가 발생한다. 직접 배포 확인 창으로 돌아가야 해서 완화의 목적을 충족하지 못한다.
7. **F7 중간 — 프로필 줄을 누가 넣을 수 있는지 문서가 다르다.** 재현: `rg -n '에이전트는 넣거나 고치지|사용자가 직접 적어 달라고' skills/{harness,init}/SKILL.md`. 기대: 누가 명시적으로 어떤 값을 입력해야 하는지 한 규칙이어야 한다. 실제: harness:72는 에이전트의 삽입·편집을 금지하지만 init:80은 사용자 요청과 값이 있으면 넣으라고 한다. 기본 블록 예시(init:69)도 그대로 파싱되는 opt-in 줄이다.
8. **F8 낮음 — README의 실행 예시는 그대로 실행되지 않는다.** 재현(배포 없음): `PATH="$PWD/scripts:$PATH" sh -c 'away_deploy.py run --help'`와 `sh scripts/py.sh scripts/away_deploy.py run --help`. 기대: 설치 경로만 지정하면 도움말 출력. 실제: 첫 명령은 126(파일 모드 100644), 두 번째는 0. README:92도 harness·release와 같은 래퍼 표기가 필요하다.
9. **F9 낮음 — 비정상 숫자에서 `active()` 호환성 예외.** 재현: 격리된 파일에 `{"started":1e309,"until":1e309}`를 쓰고 양 버전의 `away.STATE`를 그 파일로 지정해 `away.active(100) is not None`을 비교한다. 기대(불변 계약): 동일 판정. 실제: main `True`, HEAD `False`, HEAD `mode_now(100)`은 `unknown`. 무한대로 변환된 두 수의 차가 NaN이어서 기간의 `>`와 `<=`가 논리적 보수가 되지 않는다. HEAD가 안전한 쪽이므로 복원보다 호환성 설명을 정정하는 편이 적절하다. 정상적으로 발행된 티켓에서 차이를 관측하지 않았다.

## 독립 시나리오 세 가지

실행기 시나리오는 격리 HOME의 새 Git fixture에 `Canary` 허용 줄을 커밋하고 `away_deploy.main(["run","--stack","Canary","--cwd",infra,"--json"])`을 호출했다. 외부 명령 경계 `run_logged`만 가짜로 바꿔 synth는 허용 계정·리전의 manifest를 쓰고, diff는 주어진 텍스트만 돌려줬다. 아래는 각 판정을 더 짧게 반복하는 명령이다. 저장소 루트에서 다음 환경을 먼저 만든다.

```sh
s4=$(mktemp -d "$PWD/.s4-check.XXXXXX")
mkdir -p "$s4/home" "$s4/tmp"
export HOME="$s4/home" TMPDIR="$s4/tmp" PYTHONPATH="$PWD/scripts" PYTHONDONTWRITEBYTECODE=1
trap 'rm -rf "$s4"' EXIT
```

**A. 여러 폴더의 테스트가 있는 정상 프로젝트(F5).** 선택 이유: 단일 테스트만 도는 fixture로는 init 형식과 실행기 파서가 호환되는지 알 수 없다.

```sh
printf '%s\n' '- **테스트**: `web: true · tools: true`' > "$s4/CLAUDE.md"
python3 -c 'import away,sys; print(away.profile_tests(sys.argv[1]))' "$s4"
```

기대: `web`, `tools`에서 `true`를 각 1회 수행. 실제: 파서가 `None`과 “명령을 읽지 못했습니다”를 반환했다. 실행기에서도 `4/check_failed`, 가짜 synth·diff·deploy 모두 0회. 미검증: 실제 패키지 매니저 명령은 실행하지 않았다.

**B. 이름이 `Destroy`인 Lambda 리소스를 추가(F6).** 선택 이유: 위험 동작과 리소스 식별자를 구별하는지 확인하려고, 삭제·교체가 전혀 없는 추가 한 줄을 골랐다.

```sh
python3 -c 'import away_deploy as d; print(d.inspect_diff("Stack Canary\nResources\n[+] AWS::Lambda::Function Destroy\n"))'
```

기대: `ok`, 추가 1, 수정 0. 실제: `danger`, `리소스 삭제`, 추가 1, 수정 0. 실행기는 synth·diff 각 1회 후 `4/blocked_diff`, deploy 0회였다. 미검증: 실사용 스택에서 이 이름이 나오는 빈도 및 CDK 버전별 표시 형식.

**C. 공백이 있는 한글 문서명·한글 인용 구분자 뒤에 일반 명령이 이어짐.** 선택 이유: 문서 본문만 제외하고 다음 줄부터 명령 경계를 복구하는지 확인했다.

```sh
python3 -c 'import guard,sys; q=chr(39); cmd="\n".join(["cat > "+q+"설계 초안.md"+q+" <<"+q+"자료"+q,"상태 목록: 37writes-kit/away","예전 기록: 37writes-kit/deploy","자료","wc -l "+q+"설계 초안.md"+q]); print(guard.all_reasons(cmd,sys.argv[1]))' "$s4"
```

기대·실제: 사유 `[]`. 일반 파일에 쓸 문구를 거절하지 않았다. 셸 명령 자체를 실행하지 않고 훅의 분류만 확인했다. 다른 셸 문법과 복합 명령 전반의 안전성을 증명하는 결과는 아니다.

## 문서·기획 대조 및 남은 확인

init:69, README:88, 기획의 예시 줄은 글자가 같고 `parse_cdk_line`이 네 필드를 읽었다. harness와 release는 init 형식을 참조한다. CLAUDE.md:33은 별도 프로필을 활성화하지 않고 실행기의 세 모드를 설명한다. 각 스택을 따로 실행하고 `--profile`을 선택적으로 넘기며 `-c`를 지원하지 않는다는 점은 코드와 일치한다. 두 매니페스트의 버전은 0.25.0이다. S3에서 남는 차이는 F7·F8이다.

기획 반박에서 요구한 계정·리전 불일치 및 미확정, diff 중 자리 비움 전환, 깨진 상태, 일반 assembly 파일 변경은 새 회귀 검사에서 중단됐다. 기존·신규 guard 쌍 테스트와 시나리오 C가 문서 오탐 완화에 대한 증거다. 스택을 한 개로 좁혀도 F1–F4가 자동으로 해결되지는 않는다. **미검증:** 실제 newOpen 자산의 재합성 여부, 운영 diff 형식, 실제 대상 계정·리전과 배포 결과, kit·Claude Code 창, AwayBar 화면 및 핵심 기능은 S5 사용자 확인 사항이다. AWS, GUI, 실제 배포, 별도 배포 디렉터리 심사는 이 보고서의 검증 범위가 아니다.

## 재검증 (8d97c23)

**판정: F7·F8은 고쳐졌다. F2는 이 Mac에서는 고쳐졌지만 Windows까지 같은 보장을 하지는 않는다. F1·F3·F5·F6·F9는 원래 사례가 개선됐어도 경계 조건이 남는다.** 특히 F6의 새 이름 예외는 티켓 경로에도 적용된다. S5 전에 R1부터 검토할 것을 권한다. F4는 이번 판정에서 제외했다.

`git show --stat 8d97c23`와 `git diff fb8a154..8d97c23`를 확인했다(10파일, +393/−51). 아래 검사는 격리 HOME·TMPDIR, 로컬 Git 전송만 허용한 환경에서 수행했다. CDK 호출은 가짜 실행기만 사용했다.

| 검사 | 결과 |
|---|---|
| `sh scripts/test_{guard,deploy_gate,plans,profile_check}.sh` 각각 | exit 0, 각각 201·56·32·19건 |
| `env -u ORCA_STRUCTURED_SESSION -u ORCA_AGENT_SESSION_ID sh scripts/test_away.sh` | exit 0, 247건 |
| `sh scripts/test_away_deploy.sh` | exit 0, 323건 |
| `claude plugin validate .` / `wc -l skills/harness/SKILL.md` | exit 0(기존 경고 동반) / 163줄 |
| `git diff --quiet main...8d97c23 -- hooks/hooks.json macos` | exit 0, 두 경로 불변 |
| main의 `test_guard.sh`, `test_away_deploy.sh` 원본을 8d97c23 구현에 실행 | exit 0, 각각 175/175·102/102 |

**원래 재현 결과와 수정 판정.**

| 결함 | 재검증 결과 |
|---|---|
| F1 테스트 미설정 | **덜 고쳐짐.** 블록 밖에만 있는 테스트와 블록 안의 `미정`은 `None`(중단), 정확한 `없음 (확인함)`은 빈 목록. 이 원래 재현은 해결됐다. 값 전체를 검사하지 않는 경우는 R3. |
| F2 모드 확인/시작 | **macOS 고쳐짐, 플랫폼 전체는 덜 고쳐짐.** 해시를 먼저 수행하고 같은 `with away.state_lock()` 안에서 `mode_now`와 `start`→`Popen`을 호출하며, `communicate()`는 잠금 밖이다. 구·신 행동 대조는 아래. Windows 제한은 R4. |
| F3 assembly 밖 입력 | **덜 고쳐짐.** `outside_refs`에 넣은 `sub/../Data`는 내부이므로 허용, `sub/../../elsewhere` 및 절대 경로(안쪽을 가리켜도)는 거절했다. assembly 안에서 링크→링크→일반 파일로 연결하자 최초 검사·해시 모두 거절했다. 이 Mac의 볼륨에서 `Data`/`data`는 같은 내부 파일로 읽혔고 검사도 허용했다. 파일을 찾는 OS 규칙과 목록 파일명을 고르는 Python 문자열 비교는 다르다(R2). |
| F5 폴더별 테스트 | **정상 표기는 고쳐짐, 빈 갈래는 덜 고쳐짐.** 완결된 프로필 블록에 원래의 `` `web: true · tools: true` ``를 넣으면 두 폴더의 명령이 정확히 반환된다. 명시적 `..`와 절대 폴더는 거절했다. 원래 보고서의 짧은 명령처럼 블록 없이 실행하면 이제 거절하는 것이 맞다. 빈 갈래는 R3. |
| F6 이름 오탐 | **오탐은 고쳐짐, 위험 표식 보존은 덜 고쳐짐.** 원래 `Destroy` 추가는 `ok`, 수정 줄의 `(requires replacement)` 및 추가와 `[-]` 삭제가 **별도 줄**로 섞인 경우는 `danger`였다. 다만 추가 줄 자체에서 식별자 뒤 설명까지 없애는 새 동작이 있다(R1). |
| F7 작성 주체 | **고쳐짐.** `rg -n '사용자가 스택·폴더·계정·리전 값을 직접 말해 요청했을 때만' README.md skills/{harness,init}/SKILL.md`로 세 곳이 같은 조건임을 확인했다. init 기본 블록의 활성 예시도 제거됐다. |
| F8 README 실행 | **고쳐짐.** README:92의 명령에 경로를 대입해 `sh scripts/py.sh scripts/away_deploy.py run --help` 실행 시 exit 0, `--stack`, `--cwd`, `--profile` 표시. 실제 배포는 하지 않았다. |
| F9 비정상 숫자 | **원래 사례 설명은 고쳐짐, 일반화는 덜 고쳐짐.** 두 필드 모두 `1e309`인 원래 파일에서 `active(100)`은 `None`, `mode_now(100)`은 `unknown`으로 새 설명과 일치한다. 한 필드만 비유한 값이면 다르다(R6). |

**F2 구버전 대조.** `git show fb8a154:scripts/away_deploy.py`를 격리한 사본에 놓고 새 `test_away_deploy.sh`를 그대로 실행하면 exit 1이다. F2의 세 `late` 사례는 구버전에 `away_deploy.start`가 없어 `AttributeError`로 끝난다. 따라서 이 실패만으로 순서를 검증했다고 할 수 없다. 별도로 양쪽 코드에 공통인 `subprocess.Popen`에서 잠금을 관찰했다. 동일한 `late none` 정상 fixture에서 상태는 계속 off였고, 비차단 `flock`으로 본 가짜 배포 시작 시점은 구버전 **free**(잠금 단언 실패, 테스트 exit 1), 수정본 **held**(exit 0)였다. AST에서도 구버전 잠금 본문은 `mode_now`까지만, 수정본은 `start`까지 포함했다.

**남은 결함과 새 회귀 (심각도순).** 아래 Python 명령은 저장소 루트에서, 격리된 HOME·TMPDIR와 `PYTHONPATH="$PWD/scripts"`, `PYTHONDONTWRITEBYTECODE=1`을 설정하고 실행한다. `p`는 테스트용 레포 폴더다.

1. **R1 높음 · 새 회귀 — 추가 줄에서 이름 뒤의 동작 설명까지 지운다(F6).** 재현: `python3 -c 'from away_deploy import without_names; print(without_names("[+] AWS::Lambda::Function Fn LogicalId LABEL"))'`. 기대는 이름만 제외하고 나머지 표식은 유지하는 것이다. 실제는 `[+] AWS::Lambda::Function`만 남았다. `inspect_diff`가 삭제·교체 단어 검사에 이 결과를 쓰므로 **같은 추가 줄의 뒷부분에만 있는 교체 표식은 검출할 수 없다**. 기존 코드에는 이 삭제 단계가 없었다. 원문을 검사하는 `[-]`, IAM, 보안 그룹, Custom Resource 규칙까지 무효화된다는 뜻은 아니다. `rg -n 'inspect_diff\(out\)' scripts/away_deploy.py`로 프로필·티켓 공용임을 확인했다. 티켓에서도 이 판정만으로 통과할 수 있으므로 무인 경로의 회귀다. 해당 추가 줄 형식이 운영 CDK에서 실제 출력되는지는 미확인이다.
2. **R2 높음·조건부 · 수정 미완 — manifest가 지정한 자산 목록을 항상 읽지 않는다(F3).** 독립 시나리오 ①: 파일 이름이 아니라 manifest 참조를 따라 검사하는지 확인했다. assembly에 정상 빈 JSON인 `assets-list.json`, `Example.assets.json`을 두고 `manifest.json`의 `cdk:asset-manifest` 아티팩트 `properties.file`을 `assets-list.json`으로 지정했다. `outside_refs`를 호출하며 `open`이 읽는 이름을 기록했다(`rg -n 'endswith.*assets.json|directoryName|dockerImages' scripts/away_deploy.py`로도 분기 확인 가능). 기대: 지정한 목록을 열어 source를 검사. 실제: `None`(거절 사유 없음), 읽은 파일은 `manifest.json`, `Example.assets.json`뿐이었다. 해시는 바이트 변경을 감지하지만 목록 안 참조의 의미를 검증하지 않는다. 접미사 비교는 대소문자도 구분한다. 기본 CDK가 이 프로젝트에서 다른 이름을 실제로 생성하는지는 미확인이다.
3. **R3 높음 · 수정 미완 — 테스트 줄 일부만 인식해도 성공으로 처리한다(F1·F5).** 재현: `web`, `tools` 폴더와 정상 프로필 블록을 만들고 테스트 값을 각각 <code>web: `true` · tools: ``</code>, `없음 (확인함) 여부 미정`으로 놓아 `python3 -c 'import away_deploy as d,sys; print(d.profile_tests(sys.argv[1]))' "$p"` 실행. 기대: 빈 명령 또는 불확실한 값으로 전체 줄 거절. 실제: 첫 값은 `web:true` 한 건만 반환하고, 둘째는 **테스트 없음 확인**으로 처리했다. 한 쌍의 백틱 안의 빈 중간 갈래도 파싱 오류가 아니라 `· tools: true`라는 루트 명령으로 반환됐다. `TEST_NONE.match`와 찾은 백틱 구간만 소비하는 파서가 원인이다. `..`·절대 경로는 거절하지만 `isdir`만으로 폴더를 확인하므로 테스트 작업 폴더의 심볼릭 링크 목적지가 레포 안이라는 보장도 없다(정적).
4. **R4 높음·Windows 한정 · 수정 미완 — 잠금 없는 플랫폼에서도 평시 경로를 계속한다(F2).** 재확인 명령: `sed -n '149,173p' scripts/away.py; sed -n '423,439p' scripts/away_deploy.py`. 기대: 배포 시작까지 배타 잠금을 보장하거나 보장 못 하면 중단. 실제(정적): Windows의 `fcntl` import 실패 분기는 잠그지 않고 반환한다. 같은 `with` 블록이라는 사실만으로 Windows의 다른 프로세스와 직렬화되지 않는다. 새 F2 테스트의 관찰 코드도 `fcntl`을 사용한다. Windows 실기 미검증. macOS에서의 F2 수정 판정에는 영향이 없다.
5. **R5 중간 · 새 회귀 — 자식이 출력을 물고 있으면 시간 제한 뒤에도 실행기가 기다린다.** 독립 시나리오 ②: 테스트·CDK 모두 자식 프로세스를 둘 수 있어 `run_logged` 분리 전후를 비교했다. 재현: `python3 -c 'import away_deploy as d,time,tempfile; f=tempfile.NamedTemporaryFile(); t=time.monotonic(); print(d.run_logged(["sh","-c","sleep 1.4 & wait"],".",f.name,.15)[0],round(time.monotonic()-t,2))'`를 각 버전의 모듈로 실행(로그는 격리 TMPDIR). 기대: 제한 0.15초에 맞춰 호출자에게 실패를 반환. 실제: 구버전 `None, 0.15`, 수정본 `None, 1.41`. `proc.kill()` 뒤 두 번째 `communicate()`에 제한이 없어 출력 파이프가 닫힐 때까지 기다린다. 오래 사는 실제 CDK 프로세스로 시험하지는 않았다.
6. **R6 낮음 · 설명 범위 오류 — 무한대가 항상 판정 불가인 것은 아니다(F9).** 재현: `python3 -c 'import away; print(away.valid_state({"started":float("inf"),"until":120}))'`. 기대: 새 docstring대로 `False`; 실제 `True`. 같은 값을 격리 상태 파일에 JSON 숫자 `1e309`로 쓰면 `active(100)`은 유효, `mode_now(100)`은 `away`였다. 유한성 검사 없이 기간 차이의 상한만 비교하기 때문이다. 정상 상태가 새로 잘못 분류됐다는 관측은 아니다.

**`source.executable`에 대한 의견.** 배포 때 명령이 산출물을 정하면 synth 때 해시한 파일만으로 최종 바이트를 고정할 수 없다. 평시 무확인 경로에서 이 입력을 거절하는 선택은 타당하다. 실행할 명령이 없는 표준 파일 자산은 회귀 검사에서 통과했으므로 일반 CDK 앱 전체를 막는 것은 아니다. 반대로 실행형 자산을 정상적으로 사용하는 앱은 이 경로에서 매번 `check_failed`가 된다. newOpen이 어느 쪽인지는 확인되지 않았다. S5 전에 실제 대표 assembly의 아티팩트 종류·참조 파일명·자산 source 종류만 읽어 호환성을 확인할 수 있다.

실제 AWS 계정·리전, CDK가 소비하는 전체 assembly 형식과 운영 diff, 확인 창·AwayBar·사용자 기능은 검증하지 않았다. 이 절만 추가했고 구현·테스트·기존 보고 내용은 수정하지 않았다.

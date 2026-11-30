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

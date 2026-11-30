---
title: guard 완화 (승인한 CDK 배포의 중복 확인 창과 글자 오탐 줄이기)
date: 2026-11-30
status: done
tier: T2               # 여러 프로젝트에 걸리는 훅·실행기의 확인 범위를 바꾼다 (배포 확인 창 일부 제거)
---

# guard 완화

## 목표
사용자가 자리에 있을 때, 이미 대화에서 승인한 CDK 배포를 실행할 때마다 guard 확인 창이 한 번 더 뜨는 중복을 없앤다. 배포 내용 검증(삭제·교체·권한 변경 차단)은 없애지 않는다.
문서·기획서를 쓰는 명령이 글 속 단어 때문에 거절되는 오탐도 없앤다.

## 근거 (측정)
- 지난 대화 기록(`~/.claude/projects/**/*.jsonl`)의 guard 확인 사유: `cdk deploy` 약 95건, `git push` 약 36건(해석 실패 4건 포함), 배포 티켓·away 경로 5건(대부분 글자 오탐), terraform 2건, 삭제·IAM 3건, `git reset --hard` 1건. 같은 사유가 기록에 여러 번 남아 비율로만 읽는다.
- newOpen의 실제 `cdk deploy` 호출 22건(도구 호출 ID로 중복 제거, Codex 집계)은 모두 `--profile`을 썼고 8건은 한 호출에 배포가 여러 개였다. `-c`·`--context`는 없었다.
- 이전 검토(`.hooks-review-codex.md`, `.hooks-review-kimi.md`, 본체에 있고 커밋 안 됨): `deploy`·`apply`를 이름만 보고 통과시키는 것, SHA 고정 검증·diff 검사·완료 판정 제거는 둘 다 반대.

## 범위
- **포함**
  1. **검사 통과 배포는 창 없이** (CDK, 프로필에 적은 스택만): 실행기가 테스트 → `cdk diff` 검사 → 배포를 한 번에 한다. 삭제·교체·IAM·보안 그룹·Custom Resource·모르는 줄이면 배포하지 않는다.
  2. **글자 오탐 제거** (보장 범위를 좁게): 일반 파일에 쓰는 따옴표 heredoc(`cat > 파일 <<'EOF'`)의 본문은 글자로 보고, 보호 규칙은 쓰기 대상(리다이렉트 경로)과 명령 단어로 판정한다.
- **제외**
  - `rm -r` 확장, AWS 삭제 동사·IAM 전역 옵션 누락, 기밀 파일 전송 규칙: 별도 기획 (반박 수용: 두 사용자 문제를 풀지 않고 창이 늘 수 있다. `## 남은 일`에 남긴다).
  - `python3 -c`·`sh <<EOF` 등 실행되는 본문 속의 글자: 계속 검사한다 (임의 코드의 의미는 판정하지 못한다). 문서는 Write·Edit 도구로 쓰라고 거절 이유에 안내한다.
  - push 규칙: 그대로 (프로필 `push: 배포 아님`이면 이미 묻지 않고, 전부 통과시키면 자동 배포 SHA 게이트가 우회된다).
  - terraform·deploy.sh·ampx·amplify, `git reset --hard`류·DB drop: 그대로 묻는다.
  - git pre-commit/pre-push 시크릿 검사, Write·Edit matcher, PostToolUse: 별도 기획.
  - 자리 비움 모드: 그대로 (무인 배포는 티켓이 있어야 한다).
  - harness 승인 규칙: 그대로 (인프라 배포는 T2 계획 승인. 이 기획은 그 뒤의 중복 창만 없앤다).

## 동작
1. 프로필에 한 줄을 둔다 (스택마다 계정·리전까지. 사용자가 스택·폴더·계정·리전 값을 직접 말해 요청했을 때만 init 보완 절차로 그 값 그대로 적고, 에이전트가 스스로 넣거나 넓히지 않는다):
   `- **cdk 배포**: 검사 통과 시 확인 없음 · 스택 ShiP1Tools · 폴더 infra/p1 · 계정 123456789012 · 리전 ap-northeast-2`
2. 에이전트는 계획 승인을 받은 뒤 `away_deploy.py run --stack ShiP1Tools --cwd infra/p1 --profile <이름>`을 부른다. 여러 스택은 스택마다 따로 부른다. `-c`·`--context` 등 다른 인자가 필요한 배포는 실행기가 받지 않는다 → 지금처럼 `cdk deploy` + 확인 창.
3. 실행기는 먼저 모드를 **셋으로** 읽는다: 자리 비움 유효 → 티켓 경로(지금 그대로) / 꺼짐(상태 파일 없음·만료·awake) → 프로필 경로 / 판정 불가(깨진 상태·읽기 오류) → 배포하지 않음.
4. 프로필 경로: 프로필 줄 확인(HEAD의 CLAUDE.md와 작업 폴더의 줄이 같고 스택·폴더가 줄에 있음) → 프로필의 테스트 명령 → 실행 전용 폴더에 `cdk synth` → 그 assembly의 manifest에서 스택의 계정·리전이 줄과 같은지 확인(미확정 `unknown-account`·환경 무관 스택이면 중단) → `cdk diff --app <assembly>` 검사 → **배포 직전에 다시** 프로필 줄·assembly 내용 해시(manifest·템플릿·자산 목록)를 확인하고 맨 마지막에 모드(여전히 꺼짐)를 배포 시작과 같은 잠금 구간에서 확인 → `cdk deploy <스택> --app <같은 assembly> --exclusively --require-approval never --profile <이름>` 한 번.
5. 막힌 결과는 종류를 나눠 돌려준다 (끝 코드 4는 유지하고 `result`로 구분, 앱·기존 계약을 깨지 않게):
   - `blocked_diff`(정상적으로 얻은 diff에 위험·모르는 줄): 요약을 사용자에게 보이고, 사용자가 원하면 `cdk deploy`를 직접 불러 확인 창으로 간다.
   - `check_failed`(테스트 실패·synth/diff 실행 실패·대상 불일치·모드 불명): 중단. 직접 배포를 다시 제시하지 않는다.
6. 줄이 없거나 스택이 줄에 없으면 끝 코드 3 → 지금과 같다. 실패(5)는 재시도·롤백 없이 보고. 실행 기록은 프로필 경로도 남겨 상단바 앱 "실행된 배포"에 보인다.

## 설계
- 변경: `scripts/away_deploy.py` — 모드 3분류(`away.py`에 꺼짐/판정 불가를 가르는 읽기 추가. 기존 `active()`는 그대로이고, 비정상 숫자(무한대·NaN)가 하나라도 있으면 평시 경로는 판정 불가로 읽는다), 프로필 경로(`policy_of(repo)`), 실행 전용 assembly + 해시 재확인, 계정·리전 대조, `Custom::`·`AWS::CloudFormation::CustomResource` 위험 추가, `--profile` 통과, `result` 세분.
- 변경: `scripts/guard.py` — `ticket_reasons`·`away_reasons`·`record_reasons`: 실행기로 들어가지 않는 따옴표 heredoc 본문을 빼고 리다이렉트 대상·명령 단어로 판정. 실행되는 본문에서 걸리면 이유에 "문서는 Write·Edit로" 안내.
- 변경: `scripts/test_guard.sh`, `scripts/test_away_deploy.sh`, `scripts/test_away.sh`(모드 3분류).
- 변경: `skills/harness/SKILL.md`(push와 배포에 3줄 이내), `skills/init/SKILL.md`(줄 형식), `skills/release/SKILL.md`, `README.md`, `CLAUDE.md`, 버전 0.25.0.
- hooks.json은 바꾸지 않는다 (떠 있는 탭도 재시작 없이 새 판정).

## 결정 & 이유
- 배포 창을 이름으로 풀지 않고 실행기 경로로 푼다 → 두 검토의 공통 반대. 훅 15초 안에는 diff를 못 돌린다.
- 새 실행기를 만들지 않고 `away_deploy.py`에 경로를 더한다 → 검사·기록·잠금이 두 벌이 되지 않게.
- 허용은 프로필 줄(레포·스택·계정·리전 opt-in), 사용자가 값을 직접 말해 요청했을 때만 적는다 → 프로필 이름은 자격 증명을 고르는 방법이지 계정 식별자가 아니다 (반박 1).
- 처음에는 스택 하나로 S5 실배포 확인을 거친 뒤에 다른 스택으로 넓힌다 → `--app` 재사용이 자산까지 재합성 없이 배포하는지는 도움말로 증명되지 않는다 (반박 1).
- 자리 비움의 티켓은 유지하고, 검사 도중 자리 비움으로 바뀌면 배포하지 않는다 → 평시 승인이 무인 배포로 이어지지 않게 (반박 2).
- 글자 오탐은 "따옴표 heredoc으로 일반 파일에 쓰기"만 보장한다 → `python3 -c` 본문까지 글자로 보면 실제 쓰기를 놓친다 (반박 3).
- push·삭제류는 그대로 → 측정상 얻는 것이 적다.

## 엣지 케이스 & 리스크
- Lambda 코드 변경이 실행 때 데이터를 지우는 경우는 diff로 알 수 없다 (Custom Resource는 막는다).
- 배포된 스택의 드리프트, 다른 세션의 동시 배포.
- 프로필 줄을 에이전트가 고쳐 커밋하면 통과한다. HEAD 대조는 커밋 안 된 수정만 막고, 사용자가 자리에 있는지·이 실행을 승인했는지는 증명하지 못한다 (best-effort, harness 규칙에 의존).
- 실제 CDK diff 출력이 검사기의 아는 줄 형식과 달라 늘 `blocked_diff`가 되면 창이 줄지 않는다 → S5에서 실제로 그랬다. 실제 출력에는 맨 앞 `AI agent detected` 줄, `Stack <이름> (aws://계정/리전)` 꼴의 제목, 상세 줄의 `[-]`·`[+]`(값 바뀜), 비ASCII 글자가 든 변경을 감췄다는 `Omitted N changes …` 줄이 있다. 4차 수정: 잡음 줄과 제목은 줄 전체가 정해진 모양일 때만 받고, 프로필 경로의 `cdk diff`에 `--strict`를 붙여 감춘 변경을 전부 보며, 그래도 `Omitted … changes`가 나오면 `blocked_diff`다. `--strict`는 `AWS::CDK::Metadata` 변경과 bootstrap 버전 규칙도 보이게 하므로 그쪽에서 모르는 줄이 나오면 다시 막힌다 (다음 실사용에서 확인). 티켓 경로의 diff 인자는 그대로다 (`cdk diff <스택> --exclusively`가 기존 계약·테스트로 고정. 감춘 변경이 있으면 막히는 쪽).
- Bash 훅이 묻지 않아도 Claude Code 자체 권한 창은 따로 뜰 수 있다 (S5에서 구분해 확인).
- 예전 버전 폴더(플러그인 캐시)의 guard·실행기는 예전 동작 그대로다.
- diff 검사는 변경 줄 아래 들여 쓴 상세 줄에서 위험 단어만 찾고 그 줄의 문법은 검증하지 않는다 (S4 F4. 실제 CDK diff 출력을 본 뒤 S5에서 정한다).
- 윈도우는 `state.lock`이 없어(`fcntl` 없음 → 잠금 없이 진행) 모드 확인과 배포 시작 사이를 순서로만 좁힌다 (재검증 R4, 코드는 그대로). 윈도우에서도 `away.py on`은 자리 비움을 켠다: 전원·뚜껑 점검과 `caffeinate`만 macOS 전용이고 상태 파일·거절·보류는 OS와 상관없이 동작한다. 그래서 윈도우에서는 모드 확인 직후 자리 비움이 켜지면 그 배포 1회가 시작될 수 있다. 윈도우 실기는 시험하지 않았다.
- 명령을 실행하는 자산(`source.executable`)이 있는 CDK 앱은 프로필 경로에서 늘 `check_failed`다 (배포 때 만드는 산출물은 해시로 고정할 수 없다) → 예전처럼 `cdk deploy` + 확인 창. newOpen이 해당하는지는 S5에서 확인한다.
- 테스트 줄은 값 전체가 해석될 때만 받으므로, 백틱 뒤에 설명이 붙은 기존 프로필 줄은 `check_failed`가 된다 (줄을 고친 뒤 다시 실행). 백틱 앞에는 `폴더:`나 콜론 없는 이름표(``웹 `명령` ``, 레포 루트에서 실행)만 올 수 있다 (실제 프로필이 쓰는 형식이라 3차 수정에서 받았다. 실패 이유는 명령 글자 없이 갈래 번호만).

## 기획 반박
- 검토자: Codex 워커, 모델 `global.openai.gpt-6.2-astra` (worker-start 영수증과 워커 보고가 일치, `worker-show`의 projection은 정산 뒤 비어 있음), Task `task_bf284b13a4bc`, Dispatch `ctx_33e5d8831634`, 보고서 `docs/plans/2026-11-30-guard-relax/rebuttal-codex.md`
- 반례 1. 스택 이름·assembly 경로가 같아도 승인한 계정·리전이라는 보장이 없고, 실제 호출 22건은 모두 `--profile`인데 기획 예시에 없었다 → **수용**. 프로필 줄에 계정·리전, `--profile` 통과, `-c`는 수동 확인, 스택마다 따로, assembly 해시 재확인, 스택 하나로 먼저 실배포 확인 (동작 1·2·4, 결정).
- 반례 2. 검사 시작 뒤 자리 비움으로 바뀌면 평시 승인이 무인 배포가 되고, 깨진 상태 파일은 "꺼짐"으로 읽힌다 → **수용**. 모드 3분류, 배포 직전 재확인 (동작 3·4, S1 완료 조건).
- 반례 3. 따옴표 heredoc + 티켓 글자는 이미 통과하고(테스트가 회귀를 못 잡음), away 경로 글자와 `python3 -c` 문서 쓰기는 걸린다 → **수용**. 세 입력을 fixture로, 인용/실제 쓰기 짝 비교, 보장 범위를 따옴표 heredoc으로 좁히고 Python은 파일 도구로 안내 (범위 2, S2).
- 그 밖: `rm -r` 확장·AWS 삭제 동사·기밀 전송을 이번에 빼자 → **수용** (남은 일). 끝 코드 4의 원인 구분 → **수용** (`result`로, 끝 코드는 앱 계약이라 유지).

## 작업 단계
- [x] S1. 실행기 프로필 경로 — Coder — `sh scripts/test_away_deploy.sh`·`sh scripts/test_away.sh` 통과. 케이스: 줄 없음·스택 없음·커밋 안 된 줄 → 3 / 삭제·교체·IAM·SG·Custom·모르는 줄 → 4 `blocked_diff`, 가짜 deploy 0회 / 테스트 실패·diff 실패·계정·리전 불일치·미확정 → 4 `check_failed`, deploy 0회 / diff 대기 중 자리 비움으로 전환 → deploy 0회 / 깨진 상태 파일로 시작 → deploy 0회 / 검사 뒤 assembly 변경 → deploy 0회 / 통과 → synth·diff·deploy가 같은 `--app`·`--profile`을 받음 / `-c` 인자 → 2 / 자리 비움 중 티켓 경로는 기존 케이스 불변
  - 결과: `test_away_deploy.sh` 232개(기존 102 + 프로필 경로), `test_away.sh` 245개 통과. 줄은 프로필 블록 안에 스택마다 한 줄, 실행 전용 assembly는 상태 폴더(`~/.config/37writes-kit/away/<스택>-*/cdk.out`)에 만들고 끝나면 지운다. 검사 중 자리 비움으로 바뀌면 3(`refused`) + 아침 목록. 기획과 다르게 한 것: 자리 비움 중 `--profile`은 2(티켓 경로 인자 고정), `away.py` 텍스트 보고와 앱은 새 `result` 이름을 원문 그대로 보인다 (`away.py`·`macos/`는 범위 밖)
- [x] S2. guard 글자 오탐 — Coder — `sh scripts/test_guard.sh` 통과. 짝 케이스: 따옴표 heredoc으로 `note.md`에 쓰는 본문 속 `away.py`+티켓 인자·away 경로·deploy 기록 경로 → none / 같은 heredoc의 쓰기 대상이 보호 폴더 → ask / `sh <<EOF` 속 실제 실행 → ask / `python3 -c` 본문 속 경로 → ask + 안내 문구. 기존 케이스 결과 불변
  - 결과: `test_guard.sh` 201개(기존 175 불변 + 짝 케이스 26) 통과. 해석기가 heredoc 구분자의 따옴표 여부를 기록하고, 세 규칙은 실행기로 들어가지 않는 따옴표 heredoc의 본문을 뺀 글자(명령 단어 + 쓰기 대상)로 판정한다. 따옴표 없는 heredoc은 예전처럼 본문까지 본다(ask). 안내 문구는 실행되는 본문(중첩 실행, 셸·인터프리터 heredoc, `-c`·`-e`)에서 걸렸을 때만 붙고 쓰기 대상이 걸렸을 때는 붙지 않는다
- [x] S3. 문서·버전 (harness, init, release, README, CLAUDE.md, 0.25.0) — Coder — `claude plugin validate .` 통과, harness 170줄 이하, 줄 형식이 문서끼리 같음
  - 결과: `claude plugin validate .` 통과, harness 163줄("push와 배포"에 2줄), 프로필 줄 예시는 기획서·init·README가 같은 글자(실행기 테스트의 줄 형식과 같음). CLAUDE.md 남은 일의 "guard 완화"는 별도 기획 후보로 교체, 버전 0.25.0
- [x] S4. 독립 검증 — Validator (Coder와 다른 모델) — 테스트 6종 재실행, 변경 범위 확인, 직접 고른 실패 시나리오 1~3개
  - 결과: 검증자 Codex `global.openai.gpt-6.2-astra`, Dispatch `ctx_66d437b444ed`, 보고서 `docs/plans/2026-11-30-guard-relax/validation-codex.md`. 지정 테스트는 모두 통과했고 결함 F1~F9 중 F1(테스트 줄 미정을 통과로 침)·F2(모드 확인과 배포 시작 분리)·F3(assembly 밖 입력)·F5(여러 갈래 테스트)·F6(리소스 이름 오탐)·F7(줄을 누가 적는지)·F8(README 실행 예시)·F9(`active()` 호환 설명)를 고쳤다 (`test_away_deploy.sh` 323개, `test_away.sh` 247개). F4(변경 줄 아래 상세 줄의 문법 검증)는 보류: 실제 CDK diff 출력 형식을 모르는 채로 문법을 정하면 늘 `blocked_diff`가 될 수 있어 S5에서 출력을 본 뒤 정한다. 재검증(Dispatch ctx_05b96c87af4d) R1~R6 중 R1·R2·R3·R5·R6 수정, R4 는 한계로 기록 (R1: 추가·수정 줄에서 이름 토큰 둘까지만 빼고 뒤의 글자는 검사, R2: manifest의 `cdk:asset-manifest`가 가리킨 자산 목록을 따라 읽음, R3: 테스트 줄은 값 전체가 해석될 때만·폴더는 realpath가 레포 안, R5: 시간 제한 뒤 기다리지 않음, R6: `mode_now`가 비정상 숫자를 판정 불가로)
- [x] S5. 실사용 확인 — 지휘 세션 (사용자 지시로 대신 실행) — newOpen 프로필에 스택 하나를 적고 추가·수정뿐인 배포 1회: kit 확인 사유가 안 뜨는지, Claude Code 자체 권한 창 여부, 배포된 계정·리전, 앱의 "실행된 배포" 기록. 삭제가 든 diff에서 멈추는지
  - 관측 (2026-11-30, 실제 CDK CLI·실제 스택): 1차 실행은 테스트 실패로 `check_failed`. 2차 실행은 테스트 6갈래·synth·계정 리전 대조를 통과하고 `cdk diff` 검사에서 `blocked_diff` (잡음 줄 `AI agent detected`와 `Omitted N changes` 줄). 4차 수정 커밋(`fix(away): 실제 cdk diff 출력 형식 받기`)으로 고쳤다. 3차 실행(`--strict` 적용 뒤)은 수정 18로 읽혔지만 `Template` 절의 설명 변경 줄(`[~] Description Description: … to …`, 배포된 템플릿의 한글 설명이 `?`로 저장돼 있어 평소에는 감춰지던 변경)을 몰라 다시 `blocked_diff` → 5차 수정 커밋(`fix(away): 템플릿 설명 변경 줄 받기`): Template 절 안의 그 줄만 받고(개수·위험 단어 검사에서 제외) 그 절의 다른 항목은 계속 막는다.
  - 결과 (2026-11-30): 4차 실행에서 `deployed` (추가 0, 수정 17, 프로필 줄의 계정·리전과 같은 스택 ARN, 배포 약 18초). kit 확인 창과 Claude Code 권한 창은 네 번 모두 뜨지 않았다. synth한 assembly를 `--app`으로 다시 써서 자산(Lambda 코드 둘)까지 올라갔고, 실행 기록 4건(`check_failed`·`blocked_diff` 둘·`deployed`)이 `away.py report`에 남았다. 프로필 줄은 사용자가 고른 값으로 대상 레포 작업 브랜치에 커밋했다. 확인하지 않은 것: 삭제가 든 diff는 실제 스택에 돌리지 않고(검사가 놓치면 회사 리소스가 지워진다) 실제 `--strict` 출력에 삭제·교체·IAM 줄을 넣어 `danger` 판정만 확인했다. 상단바 앱 화면, 배포 뒤 핵심 기능 확인(대상 프로젝트 몫)

## 완료 기준
- newOpen에서 프로필에 적은 스택의 추가·수정뿐인 배포가 kit 확인 창 없이 끝나고 상단바 앱 "실행된 배포"에 남는다.
- 삭제·교체·IAM·보안 그룹·Custom Resource가 든 배포, 줄에 없는 스택·계정·리전, terraform·push는 지금처럼 확인 창이 뜨거나 배포되지 않는다.
- `cat > 파일 <<'EOF'`로 기획서·문서를 쓸 때 글 속의 `away.py`·티켓 인자·상태 폴더 경로로 거절되지 않는다.

## 승인 필요
- 바꾸는 것: 프로필에 줄(스택·폴더·계정·리전)이 있는 레포에서 검사를 통과한 `cdk deploy`가 사람 확인 창 없이 실행된다 (자리 비움이 꺼져 있을 때). 그 밖의 확인은 그대로다.
- 미리보기: 실행기는 가짜 `npx` fixture로만 시험한다. 실제 AWS 배포는 S5에서 사용자가 한다.
- 롤백: 프로필 줄을 지우면 예전 동작. 코드 롤백은 `git revert`.

## 남은 일
- diff 검사: 변경 줄 아래 들여 쓴 상세 줄의 문법 검증 (S4 F4). 실제 출력의 상세 줄은 트리 문자 + `[~]`·`[-]`·`[+]` + 속성 이름·값이었다. 지금은 위험 단어만 찾는다
- 삭제가 든 diff를 실제 스택으로 확인 (안전한 시험용 스택이 생기면)
- 자리 비움 티켓 경로의 `cdk diff`에는 `--strict`가 없어 한글이 든 변경이 있으면 `Omitted` 줄로 막힌다 (티켓 인자 계약을 바꾸는 결정 필요)
- 앱·`away.py` 보고가 `blocked_diff`·`check_failed`를 영문 그대로 보인다
- 다른 스택으로 넓히기는 스택마다 프로필 줄을 사용자가 정한다
- 별도 기획 후보: AWS 삭제 동사(`terminate-`·`remove-`·`purge-`)와 전역 옵션이 낀 IAM 명령 누락, 기밀 파일 전송(`curl --data-binary @.env`, `gh gist create .env`, `cat ~/.aws/credentials`), `rm -r` 절대 경로, git 훅 시크릿 검사

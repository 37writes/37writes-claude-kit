#!/bin/sh
# 배포 티켓(away.py on --ticket, away_deploy.py) 테스트: sh scripts/test_away_deploy.sh
# HOME 격리. npx(cdk)·pmset·ioreg·caffeinate는 PATH 앞의 가짜 명령이라 실제 배포·전원 설정을 건드리지 않는다.
S=$(cd "$(dirname "$0")" && pwd)
T=$(cd "$(mktemp -d)" && pwd -P)
export HOME="$T/home" FAKE="$T/fake" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME" "$FAKE" "$T/bin"
A="$HOME/.config/37writes-kit/away"
cleanup() { for p in $(cat "$FAKE/pids" 2>/dev/null); do kill "$p" 2>/dev/null; done; rm -rf "$T"; }
trap cleanup EXIT
fail=0
ok() { echo "ok   $1"; }
no() { echo "FAIL $1"; [ -n "$2" ] && echo "     $2"; fail=1; }
printf '#!/bin/sh\ncase "$2" in batt) echo "Now drawing from '"'"'AC Power'"'"'" ;; esac\nexit 0\n' > "$T/bin/pmset"
printf '#!/bin/sh\necho '"'"'  |   "AppleClamshellState" = No'"'"'\n' > "$T/bin/ioreg"
cat > "$T/bin/caffeinate" <<'FAKE_EOF'
#!/bin/sh
echo "$$" >> "$FAKE/pids"
trap 'kill $c 2>/dev/null; exit 0' TERM
sleep 600 & c=$!
wait
FAKE_EOF
# 가짜 npx: `npx cdk synth|diff|deploy …`만 안다. 부른 인자를 calls에 남긴다.
# synth는 --output 폴더에 manifest(스택 Demo, 환경은 $FAKE/env)와 템플릿을 쓴다. diff는 diff_wait가 있으면 diff_go를 기다리고,
# synth_extra가 있으면 그 셸 조각을 합성 뒤에 읽는다 ($out = assembly 폴더). diff_tamper가 있으면 --app 폴더의 템플릿을 바꾼다 (검사 뒤 합성 결과가 달라진 경우).
cat > "$T/bin/npx" <<'FAKE_EOF'
#!/bin/sh
echo "$*" >> "$FAKE/calls"
[ "$1" = cdk ] || exit 9
out=; app=; prev=
for a in "$@"; do
  [ "$prev" = --output ] && out=$a
  [ "$prev" = --app ] && app=$a
  prev=$a
done
case "$2" in
  synth) [ -f "$FAKE/synth_code" ] && exit "$(cat "$FAKE/synth_code")"
    mkdir -p "$out"
    printf '{"version":"36.0.0","artifacts":{"Tree":{"type":"cdk:tree"},"Demo":{"type":"aws:cloudformation:stack","environment":"%s","properties":{"templateFile":"Demo.template.json"}}}}\n' \
      "$(cat "$FAKE/env" 2>/dev/null || echo aws://123456789012/ap-northeast-2)" > "$out/manifest.json"
    echo '{"Resources":{}}' > "$out/Demo.template.json"
    [ -f "$FAKE/synth_extra" ] && . "$FAKE/synth_extra"; exit 0 ;;
  diff) if [ -f "$FAKE/diff_wait" ]; then touch "$FAKE/diff_started"; while [ ! -f "$FAKE/diff_go" ]; do sleep 0.1; done; fi
    [ -f "$FAKE/diff_link" ] && [ -n "$app" ] && ln -s /etc/hosts "$app/late"
    [ -f "$FAKE/diff_tamper" ] && [ -n "$app" ] && echo '{"Resources":{"Extra":{}}}' > "$app/Demo.template.json"
    cat "$FAKE/diff" >&2; exit "$(cat "$FAKE/diff_code" 2>/dev/null || echo 0)" ;;
  deploy) [ -f "$FAKE/deploy_sleep" ] && sleep 1
    echo "deploying $3"; exit "$(cat "$FAKE/deploy_code" 2>/dev/null || echo 0)" ;;
esac
exit 9
FAKE_EOF
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH"
(caffeinate & sleep 0.3; kill $!) >/dev/null 2>&1; : > "$FAKE/pids"

aw() { sh "$S/py.sh" "$S/away.py" "$@"; }
dp() { sh "$S/py.sh" "$S/away_deploy.py" "$@"; }
j() { python3 -c 'import json,sys
d = json.loads(sys.argv[1])
raise SystemExit(0 if eval(sys.argv[2]) else 1)' "$1" "$2" 2>/dev/null; }
expect() { if j "$2" "$3"; then ok "$1"; else no "$1" "$2"; fi; }
code() { d=$1; want=$2; shift 2; OUT=$("$@" 2>"$T/err"); got=$?
  if [ "$got" = "$want" ]; then ok "$d (끝 코드 $want)"; else no "$d: 끝 코드 want=$want got=$got" "$OUT $(cat "$T/err")"; fi; }
deploys() { n=$(grep -c '^cdk deploy' "$FAKE/calls" 2>/dev/null); echo "${n:-0}"; }
safe_diff() { printf 'Stack Demo\nResources\n[~] AWS::Lambda::Function Fn FnABC\n └─ [~] Code\n[+] AWS::SQS::Queue Q Q123\n\n✨  Number of stacks with differences: 1\n' > "$FAKE/diff"; }
fresh() {  # fresh [on 인자...]: 상태·기록 초기화 뒤 켠다
  aw off >/dev/null 2>&1; rm -rf "$A"; rm -f "$FAKE/calls" "$FAKE/diff_code" "$FAKE/deploy_code" "$FAKE/deploy_sleep" "$FAKE/synth_code" "$FAKE/synth_extra" "$FAKE/env" "$FAKE/diff_wait" "$FAKE/diff_go" "$FAKE/diff_started" "$FAKE/diff_tamper" "$R/ran"; safe_diff
  [ $# -gt 0 ] && aw on --for 1h "$@" >/dev/null
}

# 레포: 프로필 테스트 줄(명령은 백틱), cdk 앱 폴더 infra, 다른 worktree
R="$T/app"; git init -q "$R"; mkdir "$R/infra"
printf -- '- **테스트**: `sh t.sh`\n' > "$R/CLAUDE.md"
printf 'touch ran; exit "$(cat code 2>/dev/null || echo 0)"\n' > "$R/t.sh"
git -C "$R" add -A; git -C "$R" -c user.name=t -c user.email=t@t commit -qm init
git -C "$R" worktree add -q "$T/wt" -b wt 2>/dev/null; mkdir -p "$T/wt/infra"
O="$T/other"; git init -q "$O"

# ── 티켓 만들기 ──
fresh
code "형식이 틀린 티켓" 2 aw on --for 1h --ticket "$R" --json
expect "bad_ticket" "$OUT" 'd["error"] == "bad_ticket"'
code "없는 폴더" 2 aw on --for 1h --ticket "$T/nope::Demo" --json
code "횟수 4" 2 aw on --for 1h --ticket "$R::Demo::4" --json
code "횟수 0" 2 aw on --for 1h --ticket "$R::Demo::0" --json
code "스택 이름에 공백·옵션" 2 aw on --for 1h --ticket "$R::Demo --force" --json
code "같은 티켓 두 번" 2 aw on --for 1h --ticket "$R::Demo" --ticket "$R/infra::Demo" --json
printf -- '- **테스트**: 손으로 화면을 눌러 본다\n' > "$O/CLAUDE.md"
code "테스트 줄을 읽지 못하는 레포" 2 aw on --for 1h --ticket "$O::Demo" --json
[ ! -e "$A/state.json" ] && ok "티켓 오류에서는 켜지지 않음" || no "티켓 오류인데 상태가 생김"
printf -- '- **테스트**: 미정\n' > "$O/CLAUDE.md"
code "on --ticket 둘" 0 aw on --for 1h --ticket "$R::Demo" --ticket "$O::Other::2" --json
expect "status tickets" "$OUT" '[(t["stack"], t["limit"], t["used"], t["locked"], t["tests"]) for t in d["tickets"]] == [("Demo", 1, 0, False, ["sh t.sh"]), ("Other", 2, 0, False, [])] and set(d["tickets"][0]) == {"id","repo","stack","limit","used","locked","note","tests"}'
OUT=$(echo '{"hook_event_name":"SessionStart","session_id":"s"}' | aw hook)
expect "모드 알림에 티켓과 실행기 안내" "$OUT" '"배포 티켓" in d["hookSpecificOutput"]["additionalContext"] and "away_deploy.py" in d["hookSpecificOutput"]["additionalContext"] and "run --stack Demo" in d["hookSpecificOutput"]["additionalContext"]'
aw off >/dev/null
expect "끄면 티켓도 사라짐" "$(aw status --json)" 'd["tickets"] == []'

# ── 정상: 테스트 → diff → 배포 1회 ──
fresh --ticket "$R::Demo"
code "티켓 일치 배포" 0 dp run --stack Demo --cwd "$R/infra" --json
expect "deployed + 단계" "$OUT" 'd["ok"] and d["result"] == "deployed" and [s["name"] for s in d["steps"]] == ["티켓","테스트","cdk diff","cdk deploy"] and all(s["ok"] for s in d["steps"]) and d["diff"] == {"added": 1, "changed": 1}'
[ "$(deploys)" = 1 ] && grep -q '^cdk deploy Demo --exclusively --require-approval never$' "$FAKE/calls" && grep -q '^cdk diff Demo --exclusively$' "$FAKE/calls" && ok "cdk diff 뒤 deploy 정확히 1회 (인자 고정)" || no "cdk 호출" "$(cat "$FAKE/calls")"
[ -e "$R/ran" ] && ok "배포 전에 프로필 테스트 실행" || no "테스트를 실행하지 않음"
expect "티켓 사용 1/1" "$(aw status --json)" 'd["tickets"][0]["used"] == 1'
code "횟수 초과" 3 dp run --stack Demo --cwd "$R/infra" --json
[ "$(deploys)" = 1 ] && ok "초과 요청은 배포 0회 추가" || no "초과인데 배포"
expect "report runs: 배포됨 + 거절, 아침 목록에 거절 1건" "$(aw report --json)" '[r["result"] for r in d["runs"]] == ["deployed", "refused"] and d["count"] == 1 and set(d["runs"][0]) == {"ts","repo","stack","result","code","steps","diff","log"}'
[ "$(stat -f %Lp "$A"/logs/*.log | sort -u)" = 600 ] && ok "로그 0600" || no "로그 권한"
aw report | grep -q "티켓 배포 기록 2건" && ok "report 텍스트에 배포 기록" || no "report 텍스트" "$(aw report)"

# ── 티켓 밖 ──
fresh --ticket "$R::Demo"
code "다른 스택" 3 dp run --stack Other --cwd "$R/infra" --json
code "다른 레포" 3 dp run --stack Demo --cwd "$O" --json
code "스택 둘·추가 인자" 2 dp run --stack "Demo Other" --cwd "$R/infra" --json
code "destroy 같은 다른 명령" 2 dp destroy --stack Demo --json
code "스택 없음" 2 dp run --json
[ "$(deploys)" = 0 ] && [ ! -e "$R/ran" ] && ok "티켓 밖 요청은 테스트·배포 0회" || no "티켓 밖인데 실행"
code "다른 worktree의 같은 레포는 같은 티켓" 0 dp run --stack Demo --cwd "$T/wt/infra" --json
fresh
code "모드가 꺼져 있으면 (프로필에 cdk 배포 줄 없음)" 3 dp run --stack Demo --cwd "$R/infra" --json
expect "꺼짐 + 줄 없음: refused, 평소처럼 확인 창으로" "$OUT" 'd["result"] == "refused" and "cdk 배포" in d["message"] and "확인 창" in d["message"]'
[ ! -e "$A/runs.jsonl" ] && [ ! -e "$A/queue.jsonl" ] && ok "꺼져 있으면 기록도 남기지 않음" || no "꺼진 상태에서 기록"
mkdir -p "$A"; python3 -c 'import json,sys,time
t = time.time(); json.dump({"version": 1, "id": "x", "started": t - 7200, "until": t - 60, "tickets": [{"id": "t1", "repo": sys.argv[2], "repo_key": sys.argv[3], "stack": "Demo", "limit": 1, "used": 0, "locked": False, "tests": []}]}, open(sys.argv[1], "w"))' "$A/state.json" "$R" "$(git -C "$R" rev-parse --path-format=absolute --git-common-dir)"
code "만료된 티켓" 3 dp run --stack Demo --cwd "$R/infra" --json
[ "$(deploys)" = 0 ] && ok "만료·꺼짐은 배포 0회" || no "만료인데 배포"

# ── 검사에서 막힘 (배포 0회, 횟수 안 씀) ──
blocked() {  # blocked <설명> <diff 내용> [기대 글자]
  fresh --ticket "$R::Demo"; printf '%b' "$2" > "$FAKE/diff"
  code "$1" 4 dp run --stack Demo --cwd "$R/infra" --json
  [ "$(deploys)" = 0 ] && j "$OUT" 'd["result"] == "blocked"' && j "$(aw status --json)" 'd["tickets"][0]["used"] == 0 and d["tickets"][0]["locked"] is False' && ok "$1: 배포 0회, 횟수 그대로" || no "$1: 배포됨 또는 횟수 소비" "$OUT"
  [ -z "$3" ] || { j "$OUT" "'$3' in d['message']" && ok "$1: 이유 '$3'" || no "$1: 이유" "$OUT"; }
}
blocked "삭제 diff" 'Stack Demo\nResources\n[-] AWS::DynamoDB::Table Users UsersABC destroy\n' "리소스 삭제"
blocked "교체 diff" 'Stack Demo\nResources\n[~] AWS::RDS::DBInstance Db DbABC replace\n └─ [~] Engine (requires replacement)\n' "리소스 교체"
blocked "may be replaced" 'Stack Demo\nResources\n[~] AWS::S3::Bucket B B1 may be replaced\n' "리소스 교체"
blocked "IAM 표" 'Stack Demo\nIAM Statement Changes\n┌───┬──────┐\n│ + │ ${Fn.Arn} │\nResources\n[+] AWS::Lambda::Function Fn\n' "IAM 변경"
blocked "IAM 리소스 추가" 'Stack Demo\nResources\n[+] AWS::IAM::Role Role RoleABC\n' "IAM 변경"
blocked "보안 그룹" 'Stack Demo\nSecurity Group Changes\nResources\n[~] AWS::EC2::SecurityGroup SG\n' "보안 그룹 변경"
blocked "모르는 출력 형식" 'something unexpected\n' ""
blocked "빈 출력" '' ""
blocked "Custom Resource (티켓 경로에서도 막음)" 'Stack Demo\nResources\n[+] Custom::S3AutoDeleteObjects Auto AutoABC\n' "Custom Resource 변경"
fresh --ticket "$R::Demo"; echo 1 > "$FAKE/diff_code"
code "cdk diff 실패" 4 dp run --stack Demo --cwd "$R/infra" --json
[ "$(deploys)" = 0 ] && ok "diff 실패: 배포 0회" || no "diff 실패인데 배포"
fresh --ticket "$R::Demo"; echo 1 > "$R/code"
code "테스트 실패" 4 dp run --stack Demo --cwd "$R/infra" --json
[ "$(deploys)" = 0 ] && ! grep -q '^cdk diff' "$FAKE/calls" 2>/dev/null && ok "테스트 실패: diff·배포 0회" || no "테스트 실패인데 진행"
rm -f "$R/code"
fresh --ticket "$R::Demo"; printf 'Stack Demo\nThere were no differences\n\n✨  Number of stacks with differences: 0\n' > "$FAKE/diff"
code "변경 없음" 0 dp run --stack Demo --cwd "$R/infra" --json
expect "no_changes: 배포 안 함, 횟수 그대로" "$OUT" 'd["result"] == "no_changes"'
[ "$(deploys)" = 0 ] && j "$(aw status --json)" 'd["tickets"][0]["used"] == 0' && ok "변경 없음: 배포 0회" || no "변경 없음인데 배포·소비"

# ── 배포 실패 → 잠금, 재시도 없음 ──
fresh --ticket "$R::Demo::3"; echo 1 > "$FAKE/deploy_code"
code "배포 실패" 5 dp run --stack Demo --cwd "$R/infra" --json
expect "failed" "$OUT" 'd["result"] == "failed" and "다시 시도" in d["message"]'
expect "티켓 잠김 (횟수는 1 소비)" "$(aw status --json)" 'd["tickets"][0]["locked"] is True and d["tickets"][0]["used"] == 1'
rm -f "$FAKE/deploy_code"
code "잠긴 티켓 (횟수가 남아도)" 3 dp run --stack Demo --cwd "$R/infra" --json
[ "$(deploys)" = 1 ] && ok "실패 뒤 재배포 0회" || no "잠긴 뒤 배포: $(deploys)"

# ── 두 탭이 동시에 (횟수 1) ──
fresh --ticket "$R::Demo"; touch "$FAKE/deploy_sleep"
dp run --stack Demo --cwd "$R/infra" >/dev/null 2>&1 & dp run --stack Demo --cwd "$T/wt/infra" >/dev/null 2>&1 & wait
[ "$(deploys)" = 1 ] && ok "동시에 두 번 불러도 배포 1회" || no "동시 실행 배포 수: $(deploys)"

# ── S2+S3 검증(F1~F3): 발급 건 대조, 섞인 diff, 값 가림 ──
# F1: 검사하는 동안 끄고 같은 대상에 새 티켓을 내면 이전 검사로 새 티켓을 쓰지 않는다
fresh --ticket "$R::Demo"
printf 'sleep 2; exit 0\n' > "$R/t.sh"
dp run --stack Demo --cwd "$R/infra" --json > "$T/f1.out" 2>/dev/null & F1=$!
sleep 0.7; aw off >/dev/null 2>&1; aw on --for 1h --ticket "$R::Demo" >/dev/null
wait $F1; got=$?
printf 'touch ran; exit "$(cat code 2>/dev/null || echo 0)"\n' > "$R/t.sh"
[ "$got" = 3 ] && ok "재발급된 티켓: 이전 검사는 거절 (끝 코드 3)" || no "재발급 뒤 끝 코드 $got" "$(cat "$T/f1.out")"
[ "$(deploys)" = 0 ] && ok "재발급된 티켓: 배포 0회" || no "재발급된 티켓으로 배포됨"
expect "새 티켓 횟수 그대로·잠기지 않음" "$(aw status --json)" 'd["tickets"][0]["used"] == 0 and not d["tickets"][0]["locked"]'
# F2: 아는 변경 줄과 모르는 변경 줄이 섞이면 배포하지 않는다
for line in '[*] AWS::SQS::Queue Odd Odd1' '[~] Something Else X' 'Strange Changes' '[+] Unknown thing' \
  'removing table Users' 'strange lowercase: thing' '┌───┬───┐'; do  # 뒤의 넷은 S5 검증 D1: 표식 없는 줄
  fresh --ticket "$R::Demo"
  printf 'Stack Demo\nResources\n[+] AWS::SQS::Queue Q Q123\n%s\n' "$line" > "$FAKE/diff"
  code "섞인 diff: $line" 4 dp run --stack Demo --cwd "$R/infra" --json
  [ "$(deploys)" = 0 ] && ok "섞인 diff: 배포 0회" || no "섞인 diff인데 배포됨: $line"
done
fresh --ticket "$R::Demo"   # 변경 줄 아래가 아닌 들여 쓴 줄
printf 'Stack Demo\nResources\n   orphan indented line\n[+] AWS::SQS::Queue Q Q123\n' > "$FAKE/diff"
code "섞인 diff: 변경 줄 밖의 들여 쓴 줄" 4 dp run --stack Demo --cwd "$R/infra" --json
[ "$(deploys)" = 0 ] && ok "섞인 diff: 배포 0회" || no "들여 쓴 줄이 섞였는데 배포됨"
fresh --ticket "$R::Demo"
printf '[Warning at /Demo/Fn] deprecated\nStack Demo\nParameters\n[+] Parameter BootstrapVersion BootstrapVersion: {"Type":"String"}\nResources\n[~] AWS::Lambda::Function Fn FnABC\n └─ [~] Code\n     ├─ [-] old\n     └─ [+] new\nOutputs\n[+] Output Url Url: {"Value":"x"}\n\n✨  Number of stacks with differences: 1\n' > "$FAKE/diff"
code "경고·매개변수·출력·하위 속성 줄이 있는 정상 diff" 0 dp run --stack Demo --cwd "$R/infra" --json
# F3: 테스트 명령의 값이 실행 기록·보고·로그·상태에 남지 않는다
printf -- '- **테스트**: `DEMO=RUN_MARKER sh t.sh`\n' > "$R/CLAUDE.md"; echo 1 > "$R/code"
fresh --ticket "$R::Demo"
code "값이 든 테스트 명령 실패" 4 dp run --stack Demo --cwd "$R/infra" --json
if printf '%s' "$OUT" | grep -q RUN_MARKER || grep -rq RUN_MARKER "$A/runs.jsonl" "$A/logs" || aw report --json | grep -q RUN_MARKER || aw report | grep -q RUN_MARKER || aw status --json | grep -q RUN_MARKER; then
  no "테스트 명령의 값이 남음"; else ok "출력·runs·로그·report·status에 RUN_MARKER 없음"; fi
[ -f "$R/ran" ] && ok "가려도 실제 명령은 그대로 실행" || no "테스트가 실행되지 않음"
printf -- '- **테스트**: `sh t.sh`\n' > "$R/CLAUDE.md"; rm -f "$R/code"

# ── 후보 (권한 아님) ──
fresh
code "request" 0 aw request --stack Demo --note "가입 시험에 필요 --token REQ_MARKER" --cwd "$R/infra" --json
code "request 잘못된 스택" 2 aw request --stack "a b" --json
python3 - "$S" "$R" <<'PY_EOF'
import sys
sys.path.insert(0, sys.argv[1])
import away
away.queue_add(sys.argv[2], ["CDK"], "cd infra && npx cdk deploy ShiTools --exclusively && npx cdk deploy ShiAgent --profile default", "s")
PY_EOF
expect "ticket_candidates: request + 거절된 cdk deploy" "$(aw status --json)" '{(c["stack"], c["source"]) for c in d["ticket_candidates"]} == {("Demo","request"), ("ShiTools","queue"), ("ShiAgent","queue")} and set(d["ticket_candidates"][0]) == {"repo","stack","source","note"} and d["tickets"] == []'
grep -q REQ_MARKER "$A/requests.jsonl" && no "후보 메모 가림 실패" || ok "후보 메모에 REQ_MARKER 없음"
aw on --for 1h >/dev/null
code "후보만 있고 티켓이 없으면 거절" 3 dp run --stack Demo --cwd "$R/infra" --json
[ "$(deploys)" = 0 ] && ok "후보는 권한이 아님 (배포 0회)" || no "후보로 배포됨"
aw off >/dev/null
code "report --clear" 0 aw report --clear --json
expect "clear 뒤 runs·후보·로그 없음" "$(aw report --json)" 'd["runs"] == [] and d["count"] == 0'
expect "clear 뒤 후보 없음" "$(aw status --json)" 'd["ticket_candidates"] == []'
[ ! -e "$A/logs" ] && ok "clear가 로그 폴더도 지움" || no "로그가 남음"
# ══ 프로필 경로 (0.25.0): 자리 비움이 꺼져 있을 때, 프로필의 `cdk 배포` 줄이 허용한 스택만 ══
P="$T/prof"; git init -q "$P"; mkdir -p "$P/infra" "$P/other"
LINE='- **cdk 배포**: 검사 통과 시 확인 없음 · 스택 Demo · 폴더 infra · 계정 123456789012 · 리전 ap-northeast-2'
profile_md() {  # profile_md [블록 안에 넣을 줄...]: 프로필 블록이 있는 CLAUDE.md를 쓴다 (커밋은 따로)
  { echo '# app'; echo '<!-- 37writes-kit:profile:start -->'; echo '- **테스트**: `sh t.sh`'
    for l in "$@"; do printf '%s\n' "$l"; done; echo '<!-- 37writes-kit:profile:end -->'; } > "$P/CLAUDE.md"
}
commit_p() { git -C "$P" add -A; git -C "$P" -c user.name=t -c user.email=t@t commit -qm "$1"; }
printf 'touch ran; exit "$(cat code 2>/dev/null || echo 0)"\n' > "$P/t.sh"
profile_md "$LINE"; commit_p init
calls() { n=$(grep -c "^cdk $1" "$FAKE/calls" 2>/dev/null); echo "${n:-0}"; }
pfresh() {  # 꺼진 상태 + 커밋된 프로필 줄로 되돌린다
  fresh; rm -f "$P/ran" "$P/code"; profile_md "$LINE"
  git -C "$P" diff --quiet || commit_p restore
  [ $# -gt 0 ] && aw on --for 1h "$@" >/dev/null
}
pdp() { dp run --stack Demo --cwd "$P/infra" --profile dev --json; }
arg_after() { sed -n "s/^cdk $1 .*$2 \\([^ ]*\\).*/\\1/p" "$FAKE/calls"; }  # arg_after <명령> <옵션> → 그 옵션의 값
none_run() {  # none_run <설명>: 검사·배포를 하나도 부르지 않았고 기록도 없다
  [ ! -e "$FAKE/calls" ] && [ ! -e "$P/ran" ] && [ ! -e "$A/runs.jsonl" ] && ok "$1: 테스트·synth·diff·deploy 0회, 기록 없음" || no "$1: 실행 또는 기록이 생김" "$(cat "$FAKE/calls" 2>/dev/null)"
}

# ── 통과: 테스트 → synth → 대상 → diff → 재확인 → deploy 1회 ──
pfresh
code "프로필 경로 배포" 0 pdp
expect "deployed + 단계" "$OUT" 'd["ok"] and d["result"] == "deployed" and [s["name"] for s in d["steps"]] == ["프로필","테스트","cdk synth","대상","cdk diff","재확인","cdk deploy"] and all(s["ok"] for s in d["steps"]) and d["diff"] == {"added": 1, "changed": 1} and set(d) == {"ok","result","stack","message","steps","diff","log"}'
APP=$(arg_after synth --output)
[ -n "$APP" ] && [ "$(arg_after diff --app)" = "$APP" ] && [ "$(arg_after deploy --app)" = "$APP" ] && ok "synth·diff·deploy가 같은 assembly 경로" || no "assembly 경로가 다름" "$(cat "$FAKE/calls")"
[ "$(calls synth)" = 1 ] && [ "$(calls diff)" = 1 ] && [ "$(deploys)" = 1 ] && [ "$(grep -c -- '--profile dev$' "$FAKE/calls")" = 3 ] && ok "synth·diff·deploy 각 1회, 모두 --profile dev" || no "호출 수·--profile" "$(cat "$FAKE/calls")"
grep -q "^cdk synth --quiet --output $APP --profile dev\$" "$FAKE/calls" && grep -q "^cdk diff Demo --app $APP --exclusively --strict --profile dev\$" "$FAKE/calls" \
  && grep -q "^cdk deploy Demo --app $APP --exclusively --require-approval never --profile dev\$" "$FAKE/calls" && ok "cdk 인자 고정" || no "cdk 인자" "$(cat "$FAKE/calls")"
case "$APP" in "$A"/*) ok "assembly는 실행 전용 폴더(상태 폴더 안)";; *) no "assembly 위치: $APP";; esac
[ ! -e "$APP" ] && [ -z "$(ls "$A" | grep '^Demo-')" ] && ok "끝나면 실행 전용 폴더 삭제" || no "assembly 폴더가 남음" "$(ls "$A")"
[ -e "$P/ran" ] && ok "배포 전에 프로필 테스트 실행" || no "테스트를 실행하지 않음"
expect "실행 기록에 남음 (앱 '실행된 배포')" "$(aw report --json)" '[(r["result"], r["stack"], r["code"]) for r in d["runs"]] == [("deployed", "Demo", 0)] and d["runs"][0]["repo"].endswith("/prof") and set(d["runs"][0]) == {"ts","repo","stack","result","code","steps","diff","log"} and d["count"] == 0'
[ ! -e "$A/state.json" ] && ok "프로필 경로는 자리 비움 상태를 만들지 않음" || no "상태 파일이 생김"
pfresh
code "--profile 없이" 0 dp run --stack Demo --cwd "$P/infra" --json
[ "$(deploys)" = 1 ] && ! grep -q -- '--profile' "$FAKE/calls" && ok "--profile을 안 주면 붙이지 않음" || no "--profile 없는 호출" "$(cat "$FAKE/calls")"
pfresh; aw on --for 1h --mode awake >/dev/null
code "잠자기만 막기(awake)는 꺼짐과 같다" 0 pdp
[ "$(deploys)" = 1 ] && ok "awake: 프로필 경로로 배포 1회" || no "awake 배포 수: $(deploys)"
pfresh; mkdir -p "$A"; python3 -c 'import json,sys,time
t = time.time(); json.dump({"version": 1, "id": "x", "started": t - 7200, "until": t - 60}, open(sys.argv[1], "w"))' "$A/state.json"
code "만료된 자리 비움은 꺼짐" 0 pdp
pfresh; printf 'Stack Demo\nThere were no differences\n\n✨  Number of stacks with differences: 0\n' > "$FAKE/diff"
code "변경 없음" 0 pdp
[ "$(deploys)" = 0 ] && j "$OUT" 'd["result"] == "no_changes"' && ok "no_changes: 배포 0회" || no "변경 없음인데 배포" "$OUT"

# ── 허용 근거 없음 → 3 (지금과 같다: 검사·기록 없음) ──
pfresh; profile_md; commit_p "줄 없음"
code "프로필에 줄 없음" 3 pdp; none_run "줄 없음"
pfresh
code "줄에 없는 스택" 3 dp run --stack Other --cwd "$P/infra" --profile dev --json; none_run "스택 없음"
code "줄과 다른 폴더" 3 dp run --stack Demo --cwd "$P/other" --profile dev --json; none_run "폴더 다름"
pfresh; profile_md "$LINE" '- **cdk 배포**: 검사 통과 시 확인 없음 · 스택 Other · 폴더 infra · 계정 123456789012 · 리전 ap-northeast-2'
code "커밋 안 된 줄 (작업 폴더에서 스택 추가)" 3 dp run --stack Other --cwd "$P/infra" --profile dev --json; none_run "커밋 안 된 줄"
code "커밋 안 된 줄이 있으면 커밋된 스택도" 3 pdp; none_run "줄이 HEAD와 다름"
expect "이유에 HEAD" "$OUT" '"HEAD" in d["message"] and d["result"] == "refused"'
pfresh; profile_md; commit_p "줄 삭제"; profile_md "$LINE"
code "커밋 안 된 줄 (HEAD에는 없음)" 3 pdp; none_run "HEAD에 없는 줄"
for bad in '- **cdk 배포**: 검사 통과 시 확인 없음 · 스택 Demo · 폴더 infra · 계정 12345678901 · 리전 ap-northeast-2' \
  '- **cdk 배포**: 검사 통과 시 확인 없음 · 스택 Demo · 폴더 infra · 리전 ap-northeast-2' \
  '- **cdk 배포**: 허용 · 스택 Demo · 폴더 infra · 계정 123456789012 · 리전 ap-northeast-2' \
  '- **cdk 배포**: 검사 통과 시 확인 없음 · 스택 Demo · 폴더 ../infra · 계정 123456789012 · 리전 ap-northeast-2' \
  '- **cdk 배포**: 검사 통과 시 확인 없음 · 스택 Demo · 폴더 infra · 계정 123456789012 · 리전 ap-northeast-2 · 인자 -c'; do
  pfresh; profile_md "$bad"; commit_p "틀린 줄"
  code "형식이 틀린 줄: ${bad#*확인 없음}" 3 pdp; none_run "틀린 줄"
done
pfresh; { echo "$LINE"; cat "$P/CLAUDE.md" | grep -v 'cdk 배포'; } > "$P/x"; mv "$P/x" "$P/CLAUDE.md"; commit_p "블록 밖"
code "프로필 블록 밖의 줄" 3 pdp; none_run "블록 밖"

# ── 인자 ──
pfresh
code "-c 인자는 받지 않음" 2 dp run --stack Demo --cwd "$P/infra" --profile dev -c env=prod --json
code "--context 인자는 받지 않음" 2 dp run --stack Demo --cwd "$P/infra" --context env=prod --json
code "--profile 값이 옵션 모양" 2 dp run --stack Demo --cwd "$P/infra" --profile=--force --json
[ ! -e "$FAKE/calls" ] && ok "인자 오류: cdk 0회" || no "인자 오류인데 cdk 호출"

# ── diff에 위험·모르는 줄 → 4 blocked_diff, 배포 0회 ──
pblocked() {  # pblocked <설명> <diff 내용> [기대 글자]
  pfresh; printf '%b' "$2" > "$FAKE/diff"
  code "프로필: $1" 4 pdp
  [ "$(deploys)" = 0 ] && j "$OUT" 'd["result"] == "blocked_diff" and not d["ok"] and "사용자에게 보이" in d["message"]' && ok "프로필: $1: blocked_diff, 배포 0회" || no "프로필: $1: 배포됨 또는 result" "$OUT"
  [ -z "$3" ] || { j "$OUT" "'$3' in d['message']" && ok "프로필: $1: 이유 '$3'" || no "프로필: $1: 이유" "$OUT"; }
}
pblocked "삭제 diff" 'Stack Demo\nResources\n[-] AWS::DynamoDB::Table Users UsersABC destroy\n' "리소스 삭제"
pblocked "교체 diff" 'Stack Demo\nResources\n[~] AWS::RDS::DBInstance Db DbABC replace\n └─ [~] Engine (requires replacement)\n' "리소스 교체"
pblocked "IAM 리소스 추가" 'Stack Demo\nResources\n[+] AWS::IAM::Role Role RoleABC\n' "IAM 변경"
pblocked "IAM 표" 'Stack Demo\nIAM Statement Changes\n┌───┬──────┐\nResources\n[+] AWS::Lambda::Function Fn\n' "IAM 변경"
pblocked "보안 그룹" 'Stack Demo\nResources\n[~] AWS::EC2::SecurityGroup SG\n' "보안 그룹 변경"
pblocked "Custom Resource (Custom::)" 'Stack Demo\nResources\n[+] Custom::Migrate Run RunABC\n' "Custom Resource 변경"
pblocked "Custom Resource (AWS::CloudFormation::CustomResource)" 'Stack Demo\nResources\n[~] AWS::CloudFormation::CustomResource Run RunABC\n' "Custom Resource 변경"
pblocked "모르는 줄이 섞임" 'Stack Demo\nResources\n[+] AWS::SQS::Queue Q Q123\nremoving table Users\n' ""
pblocked "모르는 출력 형식" 'something unexpected\n' ""

expect "blocked_diff도 실행 기록에" "$(aw report --json)" '[r["result"] for r in d["runs"]] == ["blocked_diff"] and d["runs"][0]["code"] == 4'

# ── 실제 CDK CLI의 diff 출력 형식 (S5 관측. 이름·계정·해시는 가짜) ──
cat > "$T/realdiff" <<'EOF'
AI agent detected

start: Building DemoTools Template
success: Built DemoTools Template
start: Publishing DemoTools Template (123456789012-ap-northeast-2-0a1b2c3d)
success: Published DemoTools Template (123456789012-ap-northeast-2-0a1b2c3d)
Hold on while we create a read-only change set to get a diff with accurate replacement information (use --method=template to use a less accurate but faster template-only diff)

Stack DemoTools (aws://123456789012/ap-northeast-2)
Resources
[~] AWS::Lambda::Function DemoFnA DemoFnA1B2C3D4E
 └─ [~] Code
     └─ [~] .S3Key:
         ├─ [-] 1111111111111111111111111111111111111111111111111111111111111111.zip
         └─ [+] 2222222222222222222222222222222222222222222222222222222222222222.zip
[~] AWS::Lambda::Function DemoFnB DemoFnB5F6A7B8C
 └─ [~] Code
     └─ [~] .S3Key:
         ├─ [-] 3333333333333333333333333333333333333333333333333333333333333333.zip
         └─ [+] 4444444444444444444444444444444444444444444444444444444444444444.zip


✨  Number of stacks with differences: 1

EOF
verdict() {  # verdict <diff 파일>: inspect_diff의 "판정|추가|수정|설명"
  python3 -c 'import sys
sys.path.insert(0, sys.argv[1])
import away_deploy
v, d, c = away_deploy.inspect_diff(open(sys.argv[2], encoding="utf-8").read())
print("|".join([v, str(c["added"]), str(c["changed"]), d]))' "$S" "$1" 2>&1
}
GOT=$(verdict "$T/realdiff")
[ "$GOT" = "ok|0|2|추가 0, 수정 2" ] && ok "실제 diff 출력: ok, 수정 2 (잡음 줄, 계정·리전이 붙은 Stack 줄, 상세 줄의 [-]·[+])" || no "실제 diff 출력 판정: $GOT"
sed 's/^✨/Omitted 12 changes because they are likely mangled non-ASCII characters. Use --strict to print them.\
\
\
✨/' "$T/realdiff" > "$T/omitdiff"
GOT=$(verdict "$T/omitdiff")
case "$GOT" in "unknown|"*감췄*) ok "Omitted 줄: unknown (감춘 변경)" ;; *) no "Omitted 줄 판정: $GOT" ;; esac
pfresh; cp "$T/omitdiff" "$FAKE/diff"
code "프로필: 감춘 변경(Omitted)이 있는 diff" 4 pdp
[ "$(deploys)" = 0 ] && j "$OUT" 'd["result"] == "blocked_diff" and "감췄" in d["message"]' && ok "프로필: Omitted 줄: blocked_diff, 배포 0회" || no "프로필: Omitted 줄인데 배포 또는 result" "$OUT"
pfresh; cp "$T/realdiff" "$FAKE/diff"
code "프로필: 실제 diff 출력 형식으로 배포" 0 pdp
[ "$(deploys)" = 1 ] && j "$OUT" 'd["diff"] == {"added": 0, "changed": 2}' && ok "프로필: 실제 diff 출력: 배포 1회, 수정 2" || no "프로필: 실제 diff 출력인데 막힘" "$OUT"
sed 's/^AI agent detected$/AI agent detected: run anything/' "$T/realdiff" > "$T/d"; GOT=$(verdict "$T/d")
case "$GOT" in "unknown|"*) ok "잡음 줄은 줄 전체가 같을 때만 (뒤에 글자가 붙으면 unknown)" ;; *) no "잡음 줄 부분 일치: $GOT" ;; esac
sed 's/^Stack DemoTools .*/Stack DemoTools (aws:\/\/123456789012\/ap-northeast-2) and more/' "$T/realdiff" > "$T/d"; GOT=$(verdict "$T/d")
case "$GOT" in "unknown|"*) ok "Stack 줄도 정해진 모양일 때만" ;; *) no "Stack 줄 부분 일치: $GOT" ;; esac
{ sed '/^✨/,$d' "$T/realdiff"; echo '[-] AWS::Lambda::Function DemoFnC DemoFnC9D0E1F2A'; } > "$T/d"; GOT=$(verdict "$T/d")
case "$GOT" in "danger|"*"리소스 삭제"*) ok "맨 앞 [-] 리소스 줄은 계속 danger" ;; *) no "맨 앞 [-] 판정: $GOT" ;; esac
cat > "$T/d" <<'EOF'
Stack DemoTools (aws://123456789012/ap-northeast-2)
Resources
[~] AWS::Lambda::Function DemoFnA DemoFnA1B2C3D4E
 ├─ [~] Description
 │   ├─ [-] 주문 처리 함수
 │   └─ [+] 주문 처리 함수 (재시도 추가) — v2 ★
 └─ [~] Environment
     └─ [~] .Variables:
         └─ [+] Added: .안내_문구
EOF
GOT=$(verdict "$T/d")
[ "$GOT" = "ok|0|1|추가 0, 수정 1" ] && ok "상세 줄의 한글·임의 글자는 모르는 줄이 아님 (--strict 출력)" || no "한글 상세 줄 판정: $GOT"
sed 's/재시도 추가/requires replacement/' "$T/d" > "$T/d2"; GOT=$(verdict "$T/d2")
case "$GOT" in "danger|"*"리소스 교체"*) ok "상세 줄의 위험 단어는 계속 danger" ;; *) no "상세 줄 위험 단어: $GOT" ;; esac
# Template 절의 설명 변경 (S5 3차 관측, --strict에서 보인다. 가짜 이름)
cat > "$T/tdiff" <<'EOF'
Stack DemoTools (aws://123456789012/ap-northeast-2)
Template
[~] Description Description: Demo Lambda·?? 30? to Demo Lambda·로그 그룹 30일

Resources
[~] AWS::Lambda::Function DemoFnA DemoFnA1B2C3D4E
 └─ [~] Description
     ├─ [-] Demo DemoFnA (S1 ??)
     └─ [+] Demo DemoFnA (S1 도구)
[~] AWS::Lambda::Function DemoFnB DemoFnB5F6A7B8C
 ├─ [~] Code
 │   └─ [~] .S3Key:
 │       ├─ [-] 1111111111111111111111111111111111111111111111111111111111111111.zip
 │       └─ [+] 2222222222222222222222222222222222222222222222222222222222222222.zip
 └─ [~] Description
     ├─ [-] Demo DemoFnB (S2 ???)
     └─ [+] Demo DemoFnB (S2 적재기)



✨  Number of stacks with differences: 1
EOF
GOT=$(verdict "$T/tdiff")
[ "$GOT" = "ok|0|2|추가 0, 수정 2" ] && ok "Template 절의 설명 변경 줄: ok, 수정 2 (개수에 세지 않음)" || no "Template 설명 줄 판정: $GOT"
pfresh; cp "$T/tdiff" "$FAKE/diff"
code "프로필: Template 설명 변경이 든 diff로 배포" 0 pdp
[ "$(deploys)" = 1 ] && j "$OUT" 'd["diff"] == {"added": 0, "changed": 2}' && ok "프로필: Template 설명 변경: 배포 1회, 수정 2" || no "프로필: Template 설명 변경인데 막힘" "$OUT"
sed 's/^\[~\] Description Description: .*/&\
[~] Transform Transform: A to B/' "$T/tdiff" > "$T/d"; GOT=$(verdict "$T/d")
case "$GOT" in "unknown|"*) ok "Template 절의 다른 항목(Transform)은 unknown" ;; *) no "Template 절의 다른 항목: $GOT" ;; esac
sed 's/^\[~\] Description Description: .*/[+] Description Description: new/' "$T/tdiff" > "$T/d"; GOT=$(verdict "$T/d")
case "$GOT" in "unknown|"*) ok "Template 절의 [+] Description은 unknown" ;; *) no "Template 절의 [+] Description: $GOT" ;; esac
{ sed '/^✨/,$d' "$T/tdiff"; echo '[~] Description Description: a to b'; } > "$T/d"; GOT=$(verdict "$T/d")
case "$GOT" in "unknown|"*) ok "Template 절 밖(Resources)의 같은 줄은 unknown" ;; *) no "절 밖의 설명 줄: $GOT" ;; esac
sed '/^Template$/d' "$T/tdiff" > "$T/d"; GOT=$(verdict "$T/d")
case "$GOT" in "unknown|"*) ok "절 제목 없이 나온 설명 줄은 unknown" ;; *) no "절 제목 없는 설명 줄: $GOT" ;; esac
sed 's/^\[~\] Description Description: .*/[~] Description Description: old stack to replace and destroy the old one (requires replacement)/' "$T/tdiff" > "$T/d"; GOT=$(verdict "$T/d")
[ "$GOT" = "ok|0|2|추가 0, 수정 2" ] && ok "설명 글자의 replace·destroy는 위험 단어가 아님" || no "설명 글자의 위험 단어: $GOT"
{ sed '/^✨/,$d' "$T/tdiff"; echo '[-] AWS::SQS::Queue DemoQ DemoQ1A2B3C4D'; } > "$T/d"; GOT=$(verdict "$T/d")
case "$GOT" in "danger|"*"리소스 삭제"*) ok "설명 줄 + 실제 리소스 삭제: danger" ;; *) no "설명 줄 + 삭제: $GOT" ;; esac

# ── 검사 자체가 실패 → 4 check_failed (직접 배포를 다시 제시하지 않는다), 배포 0회 ──
pfailed() {  # pfailed <설명> [기대 글자]: 준비는 부르기 전에
  code "프로필: $1" 4 pdp
  [ "$(deploys)" = 0 ] && j "$OUT" 'd["result"] == "check_failed" and not d["ok"] and "직접 다시 시도하지 말고" in d["message"] and "확인 창" not in d["message"]' && ok "프로필: $1: check_failed, 배포 0회" || no "프로필: $1: 배포됨 또는 result" "$OUT"
  [ -z "$2" ] || { j "$OUT" "'$2' in d['message']" && ok "프로필: $1: 이유 '$2'" || no "프로필: $1: 이유" "$OUT"; }
}
pfresh; echo 1 > "$P/code"; pfailed "테스트 실패" "테스트 실패"
[ "$(calls synth)" = 0 ] && [ "$(calls diff)" = 0 ] && ok "테스트 실패: synth·diff 0회" || no "테스트 실패인데 진행"
pfresh; echo 1 > "$FAKE/synth_code"; pfailed "synth 실패" "cdk synth 실패"
[ "$(calls diff)" = 0 ] && ok "synth 실패: diff 0회" || no "synth 실패인데 diff"
pfresh; echo 1 > "$FAKE/diff_code"; pfailed "diff 실패" "cdk diff 실패"
pfresh; echo 'aws://999999999999/ap-northeast-2' > "$FAKE/env"; pfailed "계정 불일치" "999999999999"
[ "$(calls diff)" = 0 ] && ok "계정 불일치: diff 0회" || no "계정 불일치인데 diff"
pfresh; echo 'aws://123456789012/us-east-1' > "$FAKE/env"; pfailed "리전 불일치" "us-east-1"
pfresh; echo 'aws://unknown-account/unknown-region' > "$FAKE/env"; pfailed "미확정 계정·리전 (환경 무관 스택)" "확정되지 않았습니다"
pfresh; echo 'aws://123456789012/unknown-region' > "$FAKE/env"; pfailed "미확정 리전" "확정되지 않았습니다"
pfresh; touch "$FAKE/diff_tamper"; pfailed "검사 뒤 assembly 변경" "합성 결과(assembly)가 바뀌었습니다"
[ "$(calls diff)" = 1 ] && ok "assembly 변경: diff까지는 실행, 배포 0회" || no "assembly 변경 케이스의 diff 수"
expect "check_failed도 실행 기록에" "$(aw report --json)" '[r["result"] for r in d["runs"]] == ["check_failed"]'
pfresh; printf -- '<!-- 37writes-kit:profile:start -->\n- **테스트**: 손으로 눌러 본다\n%s\n<!-- 37writes-kit:profile:end -->\n' "$LINE" > "$P/CLAUDE.md"; commit_p "읽지 못하는 테스트 줄"
pfailed "테스트 줄을 읽지 못함" "백틱"
pfresh; echo 1 > "$FAKE/deploy_code"
code "프로필: 배포 실패" 5 pdp
expect "failed: 재시도·롤백 안내" "$OUT" 'd["result"] == "failed" and "다시 시도" in d["message"]'

# ── 모드: 깨진 상태로 시작 → 배포하지 않음 ──
for broken in '{"until": ' '[]' '{"until": "x", "started": 1}'; do
  pfresh; mkdir -p "$A"; printf '%s' "$broken" > "$A/state.json"
  code "깨진 상태 파일로 시작: $broken" 4 pdp
  [ ! -e "$FAKE/calls" ] && [ ! -e "$P/ran" ] && j "$OUT" 'd["result"] == "check_failed" and "직접 다시 시도하지 말고" in d["message"]' && ok "깨진 상태: check_failed, 테스트·cdk 0회" || no "깨진 상태인데 진행" "$OUT $(cat "$FAKE/calls" 2>/dev/null)"
done
pfresh; mkdir -p "$A/state.json"
code "상태 파일을 읽을 수 없음 (폴더)" 4 pdp
[ ! -e "$FAKE/calls" ] && ok "읽기 오류: cdk 0회" || no "읽기 오류인데 진행"
rmdir "$A/state.json"

# ── 검사하는 동안 바뀜 (diff를 신호 파일에서 기다리게 한다) ──
held() {  # held <설명> <기다리는 동안 할 일(함수)> → GOT, OUT
  pfresh; touch "$FAKE/diff_wait"
  pdp > "$T/held.out" 2>/dev/null & H=$!
  n=0; while [ ! -f "$FAKE/diff_started" ] && [ $n -lt 150 ]; do sleep 0.1; n=$((n + 1)); done
  [ -f "$FAKE/diff_started" ] || no "$1: diff가 시작되지 않음"
  "$2"; touch "$FAKE/diff_go"; wait $H; GOT=$?; OUT=$(cat "$T/held.out")
}
to_away() { aw on --for 1h >/dev/null; }
held "diff 대기 중 자리 비움으로 전환" to_away
[ "$GOT" = 3 ] && ok "검사 중 자리 비움으로 전환: 끝 코드 3" || no "전환 뒤 끝 코드 $GOT" "$OUT"
[ "$(deploys)" = 0 ] && j "$OUT" 'd["result"] == "refused" and "티켓" in d["message"] and "확인 창" not in d["message"]' && ok "전환: 배포 0회, 직접 배포 안내 없음" || no "전환 뒤 배포됨" "$OUT"
expect "전환: 아침 목록 1건 + 실행 기록" "$(aw report --json)" 'd["count"] == 1 and [r["result"] for r in d["runs"]] == ["refused"]'
to_ticket() { aw on --for 1h --ticket "$P::Demo" >/dev/null; }
held "diff 대기 중 티켓 있는 자리 비움으로 전환" to_ticket
[ "$GOT" = 3 ] && [ "$(deploys)" = 0 ] && j "$(aw status --json)" 'd["tickets"][0]["used"] == 0' && ok "평시 검사는 새 티켓을 쓰지 않음 (배포 0회, 횟수 그대로)" || no "평시 검사가 티켓으로 배포" "$OUT"
to_broken() { mkdir -p "$A"; echo '{"until": ' > "$A/state.json"; }
held "diff 대기 중 상태 파일이 깨짐" to_broken
[ "$GOT" = 4 ] && [ "$(deploys)" = 0 ] && j "$OUT" 'd["result"] == "check_failed"' && ok "검사 중 상태가 깨짐: check_failed, 배포 0회" || no "깨진 상태에서 배포 (끝 코드 $GOT)" "$OUT"
to_edit() { profile_md "$LINE" '- **cdk 배포**: 검사 통과 시 확인 없음 · 스택 Other · 폴더 infra · 계정 123456789012 · 리전 ap-northeast-2'; }
held "diff 대기 중 프로필 줄 수정 (커밋 안 함)" to_edit
[ "$GOT" = 4 ] && [ "$(deploys)" = 0 ] && j "$OUT" 'd["result"] == "check_failed" and "줄이 바뀌었습니다" in d["message"]' && ok "검사 중 줄 수정: check_failed, 배포 0회" || no "줄이 바뀌었는데 배포 (끝 코드 $GOT)" "$OUT"
to_account() { profile_md '- **cdk 배포**: 검사 통과 시 확인 없음 · 스택 Demo · 폴더 infra · 계정 999999999999 · 리전 ap-northeast-2'; commit_p "계정 변경"; }
held "diff 대기 중 줄의 계정을 바꿔 커밋" to_account
[ "$GOT" = 4 ] && [ "$(deploys)" = 0 ] && ok "검사 중 계정을 바꿔 커밋: 배포 0회" || no "계정이 바뀌었는데 배포 (끝 코드 $GOT)" "$OUT"

# ══ 독립 검증(S4) 결함 수정 ══
# ── F1: 테스트가 있는지 모르면 배포하지 않는다 (줄 없음·빈 값·미정·맨 없음·블록 밖). `없음 (확인함)`만 테스트 없이 ──
tests_md() {  # tests_md <블록 안의 테스트 줄, 비면 줄 없음> [블록 밖에 둘 줄]
  { echo '# app'; [ -n "$2" ] && printf '%s\n' "$2"; echo '<!-- 37writes-kit:profile:start -->'; [ -n "$1" ] && printf '%s\n' "$1"
    echo "$LINE"; echo '<!-- 37writes-kit:profile:end -->'; } > "$P/CLAUDE.md"; commit_p "테스트 줄"
}
for v in '' '- **테스트**:' '- **테스트**: 미정' '- **테스트**: 없음' '- **테스트**: `미정`'; do
  pfresh; tests_md "$v"; pfailed "테스트 줄 [${v#- }]" "테스트"
  [ "$(calls synth)" = 0 ] && ok "테스트 줄 [${v#- }]: synth 0회" || no "모르는 테스트 상태인데 synth"
done
pfresh; tests_md '' '- **테스트**: `sh t.sh`'; pfailed "테스트 줄이 프로필 블록 밖에만" "테스트 줄이 없습니다"
[ ! -e "$P/ran" ] && [ "$(calls synth)" = 0 ] && ok "블록 밖의 테스트 줄은 읽지도 실행하지도 않음" || no "블록 밖의 테스트 줄을 실행"
pfresh; tests_md '- **테스트**: 없음 (확인함)'
code "테스트 없음 (확인함)" 0 pdp
[ "$(deploys)" = 1 ] && j "$OUT" '[s["detail"] for s in d["steps"] if s["name"] == "테스트"] == ["테스트 없음 (확인함)"]' && ok "없음 (확인함): 테스트 없이 배포, steps에 남음" || no "없음 (확인함) 처리" "$OUT"

# ── F5: 여러 갈래 `폴더: 명령 · 폴더: 명령` ──
mkdir -p "$P/web" "$P/tools"
branches() { rm -f "$P/web/ran-web" "$P/tools/ran-tools" "$P/web/ran" "$P/ran"; }
pfresh; branches; tests_md '- **테스트**: `web: touch ran-web · tools: touch ran-tools`'
code "여러 갈래 (백틱 하나)" 0 pdp
[ -e "$P/web/ran-web" ] && [ -e "$P/tools/ran-tools" ] && [ "$(deploys)" = 1 ] && j "$OUT" 'len([s for s in d["steps"] if s["name"] == "테스트"]) == 2' && ok "여러 갈래: 각 폴더에서 실행 뒤 배포" || no "여러 갈래 실행" "$OUT"
pfresh; branches; tests_md '- **테스트**: web: `touch ran-web` · tools: `touch ran-tools` · `sh t.sh`'
code "여러 갈래 (갈래마다 백틱 + 루트 명령)" 0 pdp
[ -e "$P/web/ran-web" ] && [ -e "$P/tools/ran-tools" ] && [ -e "$P/ran" ] && ok "갈래마다 백틱: 폴더 둘 + 루트" || no "갈래마다 백틱 실행" "$OUT"
pfresh; branches; tests_md '- **테스트**: `web: touch ran-web · tools: false`'; pfailed "여러 갈래 중 하나 실패" "테스트 실패"
[ -e "$P/web/ran-web" ] && [ "$(calls synth)" = 0 ] && ok "갈래 실패: 앞 갈래는 실행, synth 0회" || no "갈래 실패인데 진행"
pfresh; branches; tests_md '- **테스트**: `nowhere: true · web: touch ran-web`'; pfailed "없는 폴더의 갈래" "폴더"
[ ! -e "$P/web/ran-web" ] && ok "없는 폴더: 아무 테스트도 실행하지 않음" || no "없는 폴더인데 실행"
pfresh; branches; tests_md '- **테스트**: `../other: true`'; pfailed "레포 밖 폴더의 갈래" "폴더"
branches
I="$T/initfmt"; mkdir -p "$I/web" "$I/infra/p1" "$I/tools"
# init 문서의 줄은 `명령` | `여러 갈래 예시` (설명) 꼴의 안내다. 여러 갈래 예시(둘째 백틱)만 값으로 넣는다 (값 전체가 해석돼야 한다, R3)
{ echo '<!-- 37writes-kit:profile:start -->'; grep -m1 '^- \*\*테스트\*\*:' "$S/../skills/init/SKILL.md" | sed 's/^\(- \*\*테스트\*\*: \)`[^`]*` | \(`[^`]*`\).*/\1\2/'; echo '<!-- 37writes-kit:profile:end -->'; } > "$I/CLAUDE.md"
GOT=$(python3 -c 'import sys
sys.path.insert(0, sys.argv[1])
import away_deploy
tests, note = away_deploy.profile_tests(sys.argv[2])
print([(t["dir"], t["cmd"]) for t in tests] if tests else note)' "$S" "$I" 2>&1)
[ "$GOT" = "[('web', 'pnpm test'), ('infra/p1', 'pnpm -s check'), ('tools', 'uv run pytest')]" ] && ok "init 문서의 여러 갈래 예시를 그대로 읽음" || no "init 예시 형식: $GOT"
grep -m1 '^- \*\*테스트\*\*:' "$S/../skills/init/SKILL.md" > "$T/initline"; { echo '<!-- 37writes-kit:profile:start -->'; cat "$T/initline"; echo '<!-- 37writes-kit:profile:end -->'; } > "$I/CLAUDE.md"
GOT=$(python3 -c 'import sys
sys.path.insert(0, sys.argv[1])
import away_deploy
print(away_deploy.profile_tests(sys.argv[2])[0])' "$S" "$I" 2>&1)
[ "$GOT" = None ] && ok "init 문서의 안내 줄(설명 글이 붙은 채)은 받지 않음" || no "안내 줄을 값으로 받음: $GOT"

# ── F6: 리소스 이름이 Destroy·Replace여도 추가·수정이면 통과, 실제 삭제·교체는 그대로 막는다 ──
pfresh; printf 'Stack Demo\nResources\n[+] AWS::Lambda::Function Destroy\n[+] AWS::SQS::Queue Replace Replace\n[~] AWS::Lambda::Function Replace ReplaceABC1\n └─ [~] Code\n' > "$FAKE/diff"
code "이름이 Destroy·Replace인 추가·수정" 0 pdp
[ "$(deploys)" = 1 ] && j "$OUT" 'd["diff"] == {"added": 2, "changed": 1}' && ok "이름의 단어는 위험으로 읽지 않음: 배포 1회" || no "이름 오탐" "$OUT"
pblocked "이름이 Destroy인 리소스의 실제 삭제" 'Stack Demo\nResources\n[-] AWS::Lambda::Function Destroy DestroyABC destroy\n' "리소스 삭제"
pblocked "이름이 Replace인 리소스의 실제 교체" 'Stack Demo\nResources\n[~] AWS::RDS::DBInstance Replace ReplaceABC replace\n' "리소스 교체"
pblocked "이름 뒤의 교체 표시 (논리 ID 없음)" 'Stack Demo\nResources\n[~] AWS::RDS::DBInstance Db replace\n' "리소스 교체"
pblocked "속성 줄의 requires replacement" 'Stack Demo\nResources\n[~] AWS::Lambda::Function Destroy\n └─ [~] FunctionName (requires replacement)\n' "리소스 교체"
pblocked "may be replaced" 'Stack Demo\nResources\n[~] AWS::Lambda::Function Fn FnABC may be replaced\n' "리소스 교체"

# ── F3: self-contained assembly만 (심볼릭 링크, assembly 밖 경로, 배포 때 명령을 실행하는 자산 → 중단) ──
extra() { pfresh; cat > "$FAKE/synth_extra"; }
extra <<'X'
ln -s /etc/hosts "$out/link"
X
pfailed "assembly에 심볼릭 링크" "심볼릭 링크"
[ "$(calls diff)" = 0 ] && ok "심볼릭 링크: diff 0회" || no "심볼릭 링크인데 diff"
extra <<'X'
mkdir "$out/../real"; ln -s ../real "$out/asset.dir"
X
pfailed "assembly에 폴더 심볼릭 링크" "심볼릭 링크"
extra <<'X'
printf '{"version":"36.0.0","artifacts":{"Demo":{"type":"aws:cloudformation:stack","environment":"aws://123456789012/ap-northeast-2","properties":{"templateFile":"../Demo.template.json"}}}}\n' > "$out/manifest.json"
X
pfailed "manifest의 템플릿이 assembly 밖" "밖의 경로"
extra <<'X'
echo '{"version":"36.0.0","files":{"a":{"source":{"path":"/etc/hosts","packaging":"file"},"destinations":{}}}}' > "$out/Demo.assets.json"
X
pfailed "자산 목록의 절대 경로" "밖의 경로"
extra <<'X'
echo '{"version":"36.0.0","dockerImages":{"a":{"source":{"directory":"../../app"},"destinations":{}}}}' > "$out/Demo.assets.json"
X
pfailed "자산 목록의 상위 폴더 경로" "밖의 경로"
extra <<'X'
echo '{"version":"36.0.0","files":{"a":{"source":{"executable":["sh","build.sh"]},"destinations":{}}}}' > "$out/Demo.assets.json"
X
pfailed "배포 때 명령을 실행하는 자산" "executable"
extra <<'X'
echo 'not json' > "$out/Demo.assets.json"
X
pfailed "읽을 수 없는 자산 목록" "읽지 못했습니다"
extra <<'X'
mkdir "$out/asset.1"; echo code > "$out/asset.1/index.js"
echo '{"version":"36.0.0","files":{"a":{"source":{"path":"asset.1","packaging":"zip"},"destinations":{}}}}' > "$out/Demo.assets.json"
X
code "assembly 안의 자산은 통과" 0 pdp
[ "$(deploys)" = 1 ] && ok "self-contained assembly: 배포 1회" || no "안쪽 자산인데 막힘" "$OUT"
pfresh; touch "$FAKE/diff_link"; pfailed "검사 뒤 assembly에 심볼릭 링크가 생김" "합성 결과(assembly)가 바뀌었습니다"
rm -f "$FAKE/diff_link"

# ── F2: 모드는 맨 마지막에, 배포 시작과 같은 잠금 구간에서 확인한다 ──
late() {  # late <두 번째(배포 직전) 해시 계산이 끝날 때 할 일: away|broken|none> → GOT, OUT. 배포를 띄울 때 잠금을 쥐고 있었는지는 $T/held
  pfresh; rm -f "$T/held"
  OUT=$(python3 -c 'import os, subprocess, sys
S, what, held, target = sys.argv[1:5]
sys.path.insert(0, S)
import away, away_deploy
real_hash, real_start, n = away_deploy.assembly_hash, away_deploy.start, [0]
def slow_hash(path):
    digest = real_hash(path)
    n[0] += 1
    if n[0] == 2 and what == "away":
        subprocess.run(["sh", S + "/py.sh", S + "/away.py", "on", "--for", "1h"], stdout=subprocess.DEVNULL, check=True)
    if n[0] == 2 and what == "broken":
        os.makedirs(away.DIR, exist_ok=True)
        open(away.STATE, "w").write("{")
    return digest
def spy_start(args, cwd, shell=False):
    if "deploy" in args:
        import fcntl
        f = open(away.LOCK, "w")
        try:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            got = "free"
        except OSError:
            got = "held"
        f.close()
        open(held, "w").write(got)
    return real_start(args, cwd, shell)
away_deploy.assembly_hash, away_deploy.start = slow_hash, spy_start
sys.exit(away_deploy.main(["run", "--stack", "Demo", "--cwd", target, "--profile", "dev", "--json"]))' "$S" "$1" "$T/held" "$P/infra" 2>"$T/err"); GOT=$?
}
late away
[ "$GOT" = 3 ] && [ "$(deploys)" = 0 ] && j "$OUT" 'd["result"] == "refused" and "티켓" in d["message"]' && ok "해시 계산 도중 자리 비움으로 전환: 3, 배포 0회" || no "해시 도중 전환인데 배포 (끝 코드 $GOT)" "$OUT $(cat "$T/err")"
expect "해시 도중 전환: 아침 목록 1건" "$(aw report --json)" 'd["count"] == 1'
late broken
[ "$GOT" = 4 ] && [ "$(deploys)" = 0 ] && j "$OUT" 'd["result"] == "check_failed"' && ok "해시 계산 도중 상태가 깨짐: check_failed, 배포 0회" || no "해시 도중 깨짐인데 배포 (끝 코드 $GOT)" "$OUT $(cat "$T/err")"
late none
[ "$GOT" = 0 ] && [ "$(deploys)" = 1 ] && [ "$(cat "$T/held" 2>/dev/null)" = held ] && ok "배포 프로세스는 모드를 확인한 잠금 구간 안에서 시작" || no "배포 시작 때 잠금 없음 (끝 코드 $GOT, $(cat "$T/held" 2>/dev/null))" "$OUT $(cat "$T/err")"
j "$OUT" '[s["name"] for s in d["steps"]][-2:] == ["재확인", "cdk deploy"] and d["result"] == "deployed"' && ok "나눠 띄운 배포도 결과·단계 모양 그대로" || no "배포 단계 모양" "$OUT"

# ══ 재검증 (R1~R6) ══
# ── R1: 추가·수정 줄에서 빼는 것은 이름 토큰(이름, 논리 ID)뿐. 그 뒤의 교체·삭제 표시는 검사에 남는다 (프로필·티켓 두 경로) ──
for case in '추가 줄 뒤의 replace|[+] AWS::RDS::DBInstance Db DbABC123 replace|리소스 교체' \
            '추가 줄 뒤의 (requires replacement)|[+] AWS::Lambda::Function Fn FnABC123 (requires replacement)|리소스 교체' \
            '추가 줄 뒤의 destroy|[+] AWS::DynamoDB::Table Users UsersABC destroy|리소스 삭제' \
            '추가 줄 뒤의 may be replaced|[+] AWS::S3::Bucket B B1 may be replaced|리소스 교체' \
            '추가 줄의 이름 뒤 replace (논리 ID 없음)|[+] AWS::S3::Bucket B replace|리소스 교체' \
            '추가 줄의 종류 뒤 (replace)|[+] AWS::S3::Bucket (replace)|리소스 교체' \
            '수정 줄 논리 ID 뒤의 destroy|[~] AWS::S3::Bucket Replace Replace destroy|리소스 삭제'; do
  d=${case%%|*}; rest=${case#*|}
  pblocked "$d" "Stack Demo\nResources\n${rest%%|*}\n" "${rest#*|}"
  blocked "티켓: $d" "Stack Demo\nResources\n${rest%%|*}\n" "${rest#*|}"
done
GOT=$(python3 -c 'import sys
sys.path.insert(0, sys.argv[1])
from away_deploy import without_names
print(without_names("[+] AWS::Lambda::Function Fn LogicalId LABEL"))' "$S" 2>&1)
[ "$GOT" = "[+] AWS::Lambda::Function LABEL" ] && ok "without_names: 이름 토큰 둘만 빼고 뒤는 남김" || no "without_names: $GOT"
fresh --ticket "$R::Demo"; printf 'Stack Demo\nResources\n[+] AWS::Lambda::Function Destroy\n[+] AWS::SQS::Queue Replace Replace\n[~] AWS::Lambda::Function Replace ReplaceABC1\n └─ [~] Code\n' > "$FAKE/diff"
code "티켓: 이름이 Destroy·Replace인 추가·수정" 0 dp run --stack Demo --cwd "$R/infra" --json
[ "$(deploys)" = 1 ] && ok "티켓: 이름의 단어는 위험으로 읽지 않음" || no "티켓: 이름 오탐" "$OUT"

# ── R2: manifest의 cdk:asset-manifest 아티팩트가 가리키는 자산 목록을 따라 읽는다 (이름 접미사와 상관없이) ──
manifest() {  # manifest <자산 목록 file 값(JSON 글자)> : 스택 + 자산 목록 아티팩트가 있는 manifest를 쓰는 synth_extra 줄
  printf '%s\n' "printf '%s\\n' '{\"version\":\"36.0.0\",\"artifacts\":{\"Demo.assets\":{\"type\":\"cdk:asset-manifest\",\"properties\":{\"file\":$1}},\"Demo\":{\"type\":\"aws:cloudformation:stack\",\"environment\":\"aws://123456789012/ap-northeast-2\",\"properties\":{\"templateFile\":\"Demo.template.json\"}}}}' > \"\$out/manifest.json\""
}
pfresh; { manifest '"assets-list.json"'; cat <<'X'
echo '{"version":"36.0.0","files":{"a":{"source":{"path":"/etc/hosts","packaging":"file"},"destinations":{}}}}' > "$out/assets-list.json"
X
} > "$FAKE/synth_extra"
pfailed "manifest가 가리킨 자산 목록(다른 이름)의 절대 경로" "밖의 경로"
pfresh; { manifest '"assets-list.json"'; cat <<'X'
echo '{"version":"36.0.0","files":{"a":{"source":{"executable":["sh","build.sh"]},"destinations":{}}}}' > "$out/assets-list.json"
X
} > "$FAKE/synth_extra"
pfailed "manifest가 가리킨 자산 목록의 executable" "executable"
pfresh; manifest '"assets-list.json"' > "$FAKE/synth_extra"
pfailed "manifest가 가리킨 자산 목록이 없음" "읽지 못했습니다"
[ "$(calls diff)" = 0 ] && ok "가리킨 자산 목록 없음: diff 0회" || no "자산 목록이 없는데 diff"
pfresh; { manifest '"assets-list.json"'; echo 'echo "not json" > "$out/assets-list.json"'; } > "$FAKE/synth_extra"
pfailed "manifest가 가리킨 자산 목록이 JSON이 아님" "읽지 못했습니다"
pfresh; { manifest '"assets-list.json"'; echo 'mkdir "$out/assets-list.json"'; } > "$FAKE/synth_extra"
pfailed "manifest가 가리킨 자산 목록을 읽을 수 없음 (폴더)" "읽지 못했습니다"
pfresh; manifest '"../assets-list.json"' > "$FAKE/synth_extra"
pfailed "manifest가 가리킨 자산 목록이 assembly 밖" "밖"
pfresh; manifest '7' > "$FAKE/synth_extra"
pfailed "자산 목록 경로가 글자가 아님" "자산 목록"
pfresh; { manifest '"assets-list.json"'; cat <<'X'
mkdir "$out/asset.1"; echo code > "$out/asset.1/index.js"
echo '{"version":"36.0.0","files":{"a":{"source":{"path":"asset.1","packaging":"zip"},"destinations":{}}}}' > "$out/assets-list.json"
echo '{"version":"36.0.0","files":{}}' > "$out/Example.assets.json"
X
} > "$FAKE/synth_extra"
code "manifest가 가리킨 목록의 안쪽 자산은 통과" 0 pdp
[ "$(deploys)" = 1 ] && ok "가리킨 자산 목록 + 접미사 목록 둘 다 정상: 배포 1회" || no "안쪽 자산인데 막힘" "$OUT"
pfresh; { manifest '"assets-list.json"'; cat <<'X'
echo '{"version":"36.0.0","files":{}}' > "$out/assets-list.json"
echo '{"version":"36.0.0","files":{"a":{"source":{"path":"/etc/hosts"},"destinations":{}}}}' > "$out/Example.assets.json"
X
} > "$FAKE/synth_extra"
pfailed "접미사로 찾은 목록도 계속 검사 (합집합)" "밖의 경로"

# ── R3: 테스트 줄은 값 전체가 해석될 때만 (일부만 실행하지 않는다) ──
whole() {  # whole <설명> <테스트 줄>: check_failed, 테스트·synth 0회
  pfresh; branches; tests_md "$2"; pfailed "$1" "테스트"
  [ ! -e "$P/web/ran-web" ] && [ ! -e "$P/tools/ran-tools" ] && [ ! -e "$P/ran" ] && [ "$(calls synth)" = 0 ] && ok "$1: 테스트 0건 실행, synth 0회" || no "$1: 일부 실행 또는 진행"
}
whole "갈래의 빈 명령 (백틱 안이 빔)" '- **테스트**: web: `touch ran-web` · tools: ``'
whole "없음 (확인함) 뒤에 다른 글자" '- **테스트**: 없음 (확인함) 여부 미정'
whole "백틱 없음 (확인함) 뒤에 다른 글자" '- **테스트**: `없음 (확인함)` · `sh t.sh` 는 나중에'
whole "한 백틱 안의 빈 중간 갈래" '- **테스트**: `web: touch ran-web ·  · tools: touch ran-tools`'
whole "한 백틱 안의 빈 명령 갈래" '- **테스트**: `web: touch ran-web · tools:`'
whole "빈 폴더" '- **테스트**: `: touch ran · web: touch ran-web`'
whole "백틱 뒤에 남은 글자" '- **테스트**: `sh t.sh` 그리고 수동 확인'
whole "백틱 앞에 콜론이 낀 설명" '- **테스트**: 웹: 먼저 `sh t.sh`'
whole "이름표 뒤 빈 백틱" '- **테스트**: 웹 `touch ran-web` · 도구 ``'
whole "이름표 갈래의 백틱 뒤 글자" '- **테스트**: 웹 `sh t.sh` 통과 확인'
whole "이름표만 있고 백틱 없음" '- **테스트**: `sh t.sh` · 수동 확인'
whole "미정으로 시작하는 이름표" '- **테스트**: `sh t.sh` · 미정 `touch ran-web`'
whole "이름표 안의 가운뎃점" '- **테스트**: 웹·앱 `sh t.sh`'
whole "백틱 밖의 명령" '- **테스트**: `sh t.sh` · npm test'
whole "끝에 남은 구분자" '- **테스트**: `sh t.sh` ·'
whole "닫히지 않은 백틱" '- **테스트**: `sh t.sh` · `touch ran-web'
ln -s "$T" "$P/outlink"; mkdir -p "$T/outside"; ln -s "$T/outside" "$P/web/out"
whole "심볼릭 링크로 레포 밖을 가리키는 폴더" '- **테스트**: `outlink: touch ran-out`'
whole "하위 심볼릭 링크로 레포 밖을 가리키는 폴더" '- **테스트**: `web/out: touch ran-out`'
[ ! -e "$T/ran-out" ] && [ ! -e "$T/outside/ran-out" ] && ok "레포 밖 폴더에서 실행하지 않음" || no "레포 밖 폴더에서 실행"
rm -f "$P/outlink" "$P/web/out"
ln -s web "$P/inlink"
pfresh; branches; tests_md '- **테스트**: `inlink: touch ran-web`, `sh t.sh`'
code "레포 안을 가리키는 링크 폴더 + 쉼표로 나눈 명령" 0 pdp
[ -e "$P/web/ran-web" ] && [ -e "$P/ran" ] && [ "$(deploys)" = 1 ] && ok "값 전체가 해석되면 모두 실행 뒤 배포" || no "정상 줄인데 막힘" "$OUT"
rm -f "$P/inlink"; branches

# ── 이름표가 붙은 갈래: 이름표 `명령` (콜론 없는 설명, 레포 루트에서 실행, 백틱 안은 그대로) ──
L="$T/labelfmt"; mkdir -p "$L/web"
ptests() {  # ptests <테스트 줄 파일>: profile_tests 결과를 한 줄씩 (dir|label|cmd) 또는 "None|이유"
  { echo '<!-- 37writes-kit:profile:start -->'; cat "$1"; echo '<!-- 37writes-kit:profile:end -->'; } > "$L/CLAUDE.md"
  python3 -c 'import sys
sys.path.insert(0, sys.argv[1])
import away_deploy
tests, note = away_deploy.profile_tests(sys.argv[2])
if tests is None:
    print("None|" + note)
for t in tests or []:
    print("|".join([t["dir"], t.get("label", ""), t["cmd"]]))' "$S" "$L" 2>&1
}
cat > "$T/realline" <<'EOF'
- **테스트**: 웹 `cd web && pnpm typecheck && pnpm test` · 인프라 `cd infra/p1 && pnpm typecheck && pnpm -s synth` · 도구 `cd tools && uv run --with pytest python -m pytest -q tests` · API 예시 `uv run --with 'jsonschema==4.20.0' python docs/api/check_examples.py`
EOF
cat > "$T/realwant" <<'EOF'
.|웹|cd web && pnpm typecheck && pnpm test
.|인프라|cd infra/p1 && pnpm typecheck && pnpm -s synth
.|도구|cd tools && uv run --with pytest python -m pytest -q tests
.|API 예시|uv run --with 'jsonschema==4.20.0' python docs/api/check_examples.py
EOF
GOT=$(ptests "$T/realline")
[ "$GOT" = "$(cat "$T/realwant")" ] && ok "실제 프로필 줄(이름표 4갈래): 모두 레포 루트, 명령 글자 보존" || no "이름표 형식: $GOT"
printf '%s\n' '- **테스트**: 웹 `echo a: b · c` · web: `pnpm test` · `sh t.sh`' > "$T/mixline"
GOT=$(ptests "$T/mixline")
[ "$GOT" = ".|웹|echo a: b · c
web||pnpm test
.||sh t.sh" ] && ok "이름표 + 폴더 + 맨 명령 혼합 (이름표 갈래의 백틱 안은 나누지 않음)" || no "혼합 형식: $GOT"
for bad in '- **테스트**: 웹 `TOKEN=zzsecret sh t.sh` 통과 확인' '- **테스트**: 웹 `sh t.sh` · 도구 `` · `TOKEN=zzsecret true`' \
           '- **테스트**: `TOKEN=zzsecret sh t.sh` · `zzsecret' '- **테스트**: 미정 `TOKEN=zzsecret sh t.sh`' \
           '- **테스트**: `zzsecret/none: sh t.sh`' '- **테스트**: zzsecret: 설명 `sh t.sh`'; do
  printf '%s\n' "$bad" > "$T/badline"; GOT=$(ptests "$T/badline")
  case "$GOT" in
    None*zzsecret*|None*"sh t.sh"*) no "실패 이유에 줄의 글자가 보임: $GOT" ;;
    None\|*) ok "실패 이유에 명령 글자 없음 (${GOT%% (*})" ;;
    *) no "받으면 안 되는 줄을 받음: $GOT" ;;
  esac
done
printf '%s\n' '- **테스트**: 웹 `sh t.sh` · 도구 ``' > "$T/badline"; GOT=$(ptests "$T/badline")
case "$GOT" in *"2번째 갈래"*) ok "실패 이유는 갈래 번호로" ;; *) no "갈래 번호 없음: $GOT" ;; esac
pfresh; branches; tests_md '- **테스트**: 루트 확인 `sh t.sh` · web: `touch ran-web` · 도구 확인 `cd tools && touch ran-tools`'
code "이름표 + 폴더 혼합 줄로 배포" 0 pdp
[ -e "$P/ran" ] && [ -e "$P/web/ran-web" ] && [ -e "$P/tools/ran-tools" ] && [ "$(deploys)" = 1 ] && ok "이름표 갈래는 레포 루트에서, 폴더 갈래는 그 폴더에서 실행 뒤 배포" || no "혼합 줄인데 막힘" "$OUT"
j "$OUT" 'any(s["name"] == "테스트" and s["detail"].startswith("[루트 확인] sh t.sh") for s in d["steps"])' && ok "steps에 이름표 표시" || no "steps에 이름표 없음" "$OUT"
branches
pfresh; tests_md '- **테스트**: `없음 (확인함)`'
code "백틱으로 감싼 없음 (확인함)" 0 pdp

# ── R5: 시간 제한 뒤에는 손자 프로세스가 출력을 쥐고 있어도 기다리지 않는다 ──
GOT=$(python3 -c 'import sys, time
sys.path.insert(0, sys.argv[1])
import away_deploy as d
t = time.monotonic()
code, out = d.run_logged(["sh", "-c", "echo before; sleep 1.4 & wait"], ".", sys.argv[2], .15)
took = time.monotonic() - t
print("ok" if code is None and took < 0.5 and "before" in out and "시간 초과" in out else "bad %r %.2f %r" % (code, took, out))' "$S" "$T/r5.log" 2>&1)
[ "$GOT" = ok ] && grep -q '시간 초과' "$T/r5.log" && ok "시간 제한 0.15초: 0.5초 안에 돌아오고 그때까지의 출력·시간 초과가 로그에" || no "시간 제한 뒤 대기: $GOT"

# ── R6: 상태의 한 필드만 무한대여도 평시 경로로 배포하지 않는다 ──
pfresh; mkdir -p "$A"
python3 -c 'import sys,time; open(sys.argv[1], "w").write("{\"started\": 1e309, \"until\": %d}" % (time.time() + 3600))' "$A/state.json"
pfailed "상태의 started만 무한대" "모드를 판정할 수 없습니다"
[ "$(calls synth)" = 0 ] && ok "started만 무한대: synth·deploy 0회" || no "비정상 상태인데 진행"
rm -f "$A/state.json"

# ── 자리 비움 중: 프로필 줄이 있어도 티켓이 있어야 한다 ──
pfresh; aw on --for 1h >/dev/null
code "자리 비움 + 프로필 줄 + 티켓 없음" 3 dp run --stack Demo --cwd "$P/infra" --json
[ "$(deploys)" = 0 ] && [ "$(calls synth)" = 0 ] && ok "자리 비움 중에는 프로필 경로로 가지 않음" || no "자리 비움인데 프로필 경로"
code "자리 비움 중 --profile" 2 pdp
pfresh --ticket "$P::Demo"
code "자리 비움 + 티켓: 티켓 경로 그대로" 0 dp run --stack Demo --cwd "$P/infra" --json
grep -q '^cdk deploy Demo --exclusively --require-approval never$' "$FAKE/calls" && [ "$(calls synth)" = 0 ] && ok "티켓 경로는 synth·--app 없이 기존 인자" || no "티켓 경로 인자" "$(cat "$FAKE/calls")"
aw off >/dev/null
exit $fail

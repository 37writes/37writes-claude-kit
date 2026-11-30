"""CDK 배포 실행기: 검사(테스트 → `cdk diff`)를 통과한 스택 하나만 배포한다. 허용 근거는 둘 중 하나다.

    away_deploy.py run --stack <스택> [--cwd <cdk 앱 폴더>] [--profile <AWS 프로필>] [--json]

먼저 자리 비움 모드를 셋으로 읽는다 (away.mode_now).
- 자리 비움 유효 → **티켓 경로**: 사용자가 떠나기 전에 준 티켓(레포 + 스택 + 횟수) 안에서만. 티켓을 만들 때 고정한 테스트 →
  `cdk diff` 검사 → 횟수를 먼저 소비하고 `cdk deploy <스택> --exclusively --require-approval never` 한 번. 실패하면 티켓을 잠근다.
- 꺼짐(상태 파일 없음·만료·잠자기만 막기) → **프로필 경로**: 프로필의 `- **cdk 배포**: 검사 통과 시 확인 없음 · 스택 … · 폴더 … ·
  계정 … · 리전 …` 줄(HEAD와 작업 폴더가 같아야 한다)에 적힌 스택만. 프로필의 테스트 → 실행 전용 폴더에 `cdk synth` →
  manifest의 계정·리전 대조 → `cdk diff --app <assembly>` 검사 → 배포 직전에 줄·assembly 해시·모드 재확인 →
  `cdk deploy <스택> --app <같은 assembly> --exclusively --require-approval never` 한 번.
- 판정 불가(깨진 상태·읽기 오류) → 배포하지 않는다.
삭제·교체·IAM·보안 그룹·Custom Resource 변경이나 해석하지 못한 줄이 있으면 배포하지 않는다. 재시도·롤백 없음.
끝 코드: 0 배포됨(또는 변경 없음), 1 예상 밖 오류, 2 인자 오류, 3 허용 근거 없음(티켓 없음·소진·잠김, 프로필 줄 없음),
4 검사에서 막힘(배포 안 함), 5 배포 실패. 프로필 경로의 4는 `result`로 나눈다: `blocked_diff`(정상적으로 얻은 diff에 위험·모르는 줄.
사용자가 보고 원하면 직접 `cdk deploy` + 확인 창) / `check_failed`(테스트·synth·diff 실패, 대상 불일치, 모드 불명. 중단).
guard에 allow를 두지 않고 이 실행기가 `npx cdk`를 직접 띄운다. destroy·다른 스택·`-c` 등 추가 인자는 받지 않는다.
"""
import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

import away
import kitlib

TEST_TIMEOUT = 20 * 60
SYNTH_TIMEOUT = 10 * 60
DIFF_TIMEOUT = 10 * 60
DEPLOY_TIMEOUT = 60 * 60
KILL_WAIT = 5   # 시간 초과로 끝낸 프로세스의 정리를 기다리는 최대 초
CDK = ["npx", "cdk"]

NO_CHANGES = re.compile(r"There were no differences|Number of stacks with differences:\s*0\b")
KNOWN_DIFF = re.compile(r"^\s*\[[+~-]\]|^Stack \S+|^Resources\s*$|Number of stacks with differences", re.M)
DANGER = [
    (re.compile(r"^\s*\[-\]", re.M), "리소스 삭제"),
    (re.compile(r"\bdestroy\b", re.I), "리소스 삭제"),
    (re.compile(r"requires replacement|may be replaced|will be replaced|\(replace\)|\breplace\b", re.I), "리소스 교체"),
    (re.compile(r"IAM Statement Changes|IAM Policy Changes|AWS::IAM::", re.I), "IAM 변경"),
    (re.compile(r"Security Group Changes|AWS::EC2::SecurityGroup", re.I), "보안 그룹 변경"),
    # 배포 때 임의 코드를 실행한다 (Lambda가 데이터를 지워도 diff에는 보이지 않는다)
    (re.compile(r"\bCustom::|AWS::CloudFormation::CustomResource"), "Custom Resource 변경"),
]
WORD_DANGER = {DANGER[1][0], DANGER[2][0]}   # 단어로 찾는 둘은 리소스 이름을 뺀 글자에서 찾는다 (without_names)

# 프로필 경로: 프로필 블록 안의 줄 (스택마다 한 줄)
CDK_LINE = re.compile(r"^- \*\*cdk 배포\*\*:[ \t]*(.*)$", re.M)
CDK_ALLOW = "검사 통과 시 확인 없음"
CDK_KEYS = {"스택": away.STACK_NAME, "폴더": re.compile(r"[\w.@+-]+(/[\w.@+-]+)*"), "계정": re.compile(r"\d{12}"),
            "리전": re.compile(r"[a-z]{2}(-[a-z]+)+-\d")}
AWS_PROFILE = re.compile(r"[A-Za-z0-9_][\w.@+-]{0,63}")
STACK_ENV = re.compile(r"aws://(\d{12})/([a-z0-9-]+)")
LOCK_FILE = re.compile(r"(read\.\d+\.\d+|synth)\.lock")   # CDK가 실행 중에만 두는 잠금 파일 (내용이 아니다)


def find_ticket(st, key, stack, issued=None):
    """issued=(회차 id, 티켓 id)를 주면 처음 검사한 그 발급 건만 찾는다 (검사 중에 끄고 다시 낸 티켓은 다른 건)."""
    for t in away.tickets_of(st):
        if t.get("repo_key") == key and t.get("stack") == stack:
            if issued and (st.get("id"), t.get("id")) != issued:
                return None
            return t
    return None


def start(args, cwd, shell=False):
    """명령을 띄우기만 한다 → 프로세스, 못 띄우면 OSError 객체. 끝은 run_logged(proc=…)가 기다린다.
    (프로필 경로가 모드 확인과 배포 시작을 같은 잠금 구간에 두려고 나눴다.)"""
    try:
        return subprocess.Popen(args, cwd=cwd, shell=shell, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace")
    except OSError as e:
        return e


def run_logged(args, cwd, log, timeout, shell=False, proc=None):
    """명령을 실행해 출력(표준 출력 + 오류)을 로그에 덧붙인다. (끝 코드 또는 None=시간 초과·실행 실패, 출력).
    proc을 주면 이미 start()로 띄운 그 프로세스를 기다린다."""
    proc = start(args, cwd, shell) if proc is None else proc
    if isinstance(proc, OSError):
        code, out = None, f"[실행 실패: {proc}]"
    else:
        try:
            out = proc.communicate(timeout=timeout)[0] or ""
            code = proc.returncode
        except subprocess.TimeoutExpired as e:
            # 끝내고 나서 출력이 닫히기를 기다리지 않는다 (손자 프로세스가 파이프를 쥐고 있으면 그 프로세스가 끝날 때까지
            # 돌아오지 못한다). 그때까지 읽은 출력만 쓰고, 프로세스 정리도 KILL_WAIT초까지만 기다린다.
            proc.kill()
            try:
                proc.wait(timeout=KILL_WAIT)
            except subprocess.TimeoutExpired:
                pass
            try:
                proc.stdout.close()
            except (OSError, ValueError, AttributeError):
                pass
            out = e.stdout if isinstance(e.stdout, str) else (e.stdout or b"").decode("utf-8", "replace")
            code, out = None, out + f"\n[시간 초과 {timeout}초]"
    with open(log, "a", encoding="utf-8") as f:
        f.write(away.mask_log(f"\n$ {args if isinstance(args, str) else ' '.join(args)}  (cwd {cwd})\n{out}\n[끝 코드 {code}]\n"))
    return code, out


SECTIONS = {"Resources", "Parameters", "Outputs", "Conditions", "Mappings", "Metadata", "Other Changes", "Template"}
CHANGE = re.compile(r"\[([^\]]*)\]\s*(\S*)")
KINDS = re.compile(r"(AWS|Custom|Alexa)::\S+|Parameter|Output|Condition|Mapping|Metadata")


NOISE = re.compile(r"✨|There were no differences|Hold on while|start: |success: |Synthesis time|\(NOTE: ")
NOISE_EXACT = {"AI agent detected"}   # 줄 전체가 정확히 이 글자일 때만 (실제 CDK CLI가 에이전트 환경에서 맨 앞에 찍는다)
STACK_HEAD = re.compile(r"Stack \S+( \(aws://\d{12}/[a-z0-9-]+\))?")   # 실제 출력은 이름 뒤에 (aws://계정/리전)이 붙는다
# CDK가 일부 변경을 감췄다는 줄 (--strict 없이 한글 등 비ASCII 글자가 든 변경). 감춘 변경이 있으면 통과시키지 않는다
OMITTED = re.compile(r"^\s*Omitted \d+ changes\b", re.M)


def unread_lines(out):
    """해석하지 못한 줄. 아는 줄만 통과시킨다: `Stack <이름>`, 섹션 제목, 아는 종류의 추가·수정 줄과 그 아래 들여 쓴 속성 줄,
    경고·안내, CDK의 진행 안내. 그 밖의 줄은 (들여 썼어도 변경 줄 아래가 아니면) 모두 해석 못 한 줄이다."""
    bad, under_change = [], False
    for line in out.splitlines():
        if not line.strip():
            continue
        if line[0].isspace():
            if not under_change:
                bad.append(line)
            continue
        under_change = False
        text = line.strip()
        m = CHANGE.match(line)
        if m:
            mark, kind = m.group(1), m.group(2)
            if mark.startswith(("Warning", "Info")):
                continue
            if mark in ("+", "~") and KINDS.fullmatch(kind):
                under_change = True
                continue
            bad.append(line)
        elif text in SECTIONS or STACK_HEAD.fullmatch(text) or text in NOISE_EXACT or NOISE.match(text):
            continue
        else:
            bad.append(line)
    return bad


NAME = re.compile(r"[A-Za-z0-9][\w./@-]*")
MARK_WORDS = {"destroy", "replace", "replaced", "orphan", "may", "will", "be", "requires", "replacement"}   # CDK가 소문자로 적는 동작 표시


def without_names(out):
    """삭제·교체 단어 검사에 쓸 글자: 추가·수정 줄(`[+]`·`[~] 종류 <구성 경로 이름> <논리 ID> …`)에서 리소스 이름 토큰만 뺀다
    (이름이 Destroy·Replace인 리소스를 삭제·교체로 읽지 않게). 빼는 것은 종류 바로 뒤의 토큰 최대 둘(이름, 논리 ID)이고
    그 뒤의 글자(괄호 설명, `replace`·`may be replaced` 같은 동작 표시)는 전부 남긴다. 이름처럼 생기지 않은 토큰(괄호·기호가
    섞임)이나 소문자 동작 단어를 만나면 거기서부터는 빼지 않는다 → 이름 수를 확신하지 못하면 원문을 검사한다 (오탐은 허용,
    놓침은 불가. 이름이 소문자 `replace`인 리소스는 막힌다). `[-]` 줄과 들여 쓴 속성 줄은 그대로 본다."""
    lines = []
    for line in out.splitlines():
        m = re.match(r"\[[+~]\]\s+(\S+)", line)
        if m and KINDS.fullmatch(m.group(1)):
            end = m.end()
            for token in list(re.finditer(r"\S+", line[end:]))[:2]:
                if not NAME.fullmatch(token.group()) or token.group() in MARK_WORDS:
                    break
                end = m.end() + token.end()
            line = line[:m.end()] + line[end:]
        lines.append(line)
    return "\n".join(lines)


TEMPLATE_DESC = re.compile(r"\[~\] Description Description: .*")


def without_template_desc(out):
    """`Template` 절 안의 `[~] Description Description: <글자> to <글자>` 줄을 뺀 글자. 스택 템플릿의 설명 글자가 바뀐 것이고
    리소스 변경이 아니다 → 추가·수정 개수에 세지 않고, 사람이 쓴 글자라 위험 단어 검사도 하지 않는다 (replace 같은 단어가
    들어갈 수 있고 동작 표시가 아니다). 줄 전체가 그 모양이고 Template 절 안일 때만 뺀다: 다른 절의 같은 줄, Template 절의
    다른 항목(Transform 등)은 그대로 남아 모르는 줄이 된다. 절은 맨 앞에서 시작하는 절 제목·`Stack` 줄로 바뀐다."""
    lines, section = [], None
    for line in out.splitlines():
        if line.strip() in SECTIONS and not line[0].isspace():
            section = line.strip()
        elif STACK_HEAD.fullmatch(line.strip()) and not line[0].isspace():
            section = None
        elif section == "Template" and TEMPLATE_DESC.fullmatch(line):
            continue
        lines.append(line)
    return "\n".join(lines)


def inspect_diff(out):
    """(판정, 설명, {added, changed}). 판정: ok | none(변경 없음) | danger | unknown(형식을 모름).
    위험 패턴이 없어도 해석하지 못한 변경 줄·섹션이 하나라도 있으면 unknown이다 (아는 줄이 섞여 있어도)."""
    out = without_template_desc(out)
    counts = {"added": len(re.findall(r"^\s*\[\+\]", out, re.M)), "changed": len(re.findall(r"^\s*\[~\]", out, re.M))}
    found, unnamed = [], without_names(out)
    for pattern, name in DANGER:
        if pattern.search(unnamed if pattern in WORD_DANGER else out) and name not in found:
            found.append(name)
    if found:
        return "danger", ", ".join(found), counts
    if OMITTED.search(out):
        return "unknown", "cdk diff가 일부 변경을 감췄습니다 (Omitted … changes). 감춘 변경이 있으면 배포하지 않습니다", counts
    bad = unread_lines(out)
    if bad:
        return "unknown", f"cdk diff에 해석하지 못한 줄이 있습니다: {away.mask_text(bad[0], 80)}", counts
    if counts["added"] or counts["changed"]:
        return "ok", f"추가 {counts['added']}, 수정 {counts['changed']}", counts
    if NO_CHANGES.search(out):
        return "none", "변경 없음", counts
    return "unknown", "cdk diff 출력에서 변경 목록을 읽지 못했습니다" if not KNOWN_DIFF.search(out) else "추가·수정이 없는데 변경 없음 표시도 없습니다", counts


STOP = "중단합니다. `cdk deploy`를 직접 다시 시도하지 말고 원인을 사용자에게 보고하세요"


def queue_refused(root, args):
    try:
        away.queue_add(root, ["배포 티켓 밖의 배포 요청"], f"away_deploy.py run --stack {args.stack}")
    except Exception:
        pass


def cdk_lines(text):
    """CLAUDE.md 내용 → 프로필 블록 안의 `- **cdk 배포**:` 줄 값들 (원문)."""
    return [line.strip() for line in CDK_LINE.findall(kitlib.profile_block(text or "") or "")]


def parse_cdk_line(value):
    """`검사 통과 시 확인 없음 · 스택 A · 폴더 infra · 계정 123456789012 · 리전 ap-northeast-2` → dict, 형식이 틀리면 None."""
    parts = [part.strip() for part in value.split("·")]
    if parts[0] != CDK_ALLOW:
        return None
    entry = {}
    for part in parts[1:]:
        m = re.fullmatch(r"(\S+)\s+`?([^`\s]+)`?", part)
        if not m or m.group(1) not in CDK_KEYS or m.group(1) in entry or not CDK_KEYS[m.group(1)].fullmatch(m.group(2)):
            return None
        entry[m.group(1)] = m.group(2)
    if set(entry) != set(CDK_KEYS) or ".." in entry["폴더"].split("/"):
        return None
    return entry


def policy_of(root, stack, cwd):
    """이 스택·폴더를 허용하는 프로필 줄 → (항목, None) 또는 (None, 이유).
    작업 폴더의 CLAUDE.md와 HEAD의 CLAUDE.md에서 `cdk 배포` 줄들이 같아야 한다 (커밋 안 된 수정으로 허용을 넓히지 못하게)."""
    try:
        work = cdk_lines(kitlib.read(os.path.join(root, "CLAUDE.md")))
    except OSError:
        work = []
    if not work:
        return None, "프로필에 `cdk 배포` 줄이 없습니다"
    if work != cdk_lines(kitlib.git(root, "show", "HEAD:CLAUDE.md", timeout=5)):
        return None, "프로필의 `cdk 배포` 줄이 커밋된 내용(HEAD)과 다릅니다"
    found = [entry for entry in map(parse_cdk_line, work) if entry and entry["스택"] == stack]
    if len(found) != 1:
        return None, f"프로필의 `cdk 배포` 줄에 스택 {stack}이 없습니다 (스택마다 한 줄, 형식이 틀린 줄은 읽지 않습니다)"
    if kitlib.canonical(os.path.join(root, found[0]["폴더"])) != kitlib.canonical(cwd):
        return None, f"프로필 줄의 폴더({found[0]['폴더']})와 --cwd가 다릅니다"
    return found[0], None


TEST_LINE = re.compile(r"^- \*\*테스트\*\*:[ \t]*(.*)$", re.M)
TEST_NONE = re.compile(r"`없음 \(확인함\)`|없음 \(확인함\)")
# 갈래 하나: [폴더: | 이름표 ]`명령`. 이름표는 콜론·백틱·가운뎃점·쉼표가 없는 설명(공백 가능)이고 백틱 앞에만 온다
TEST_ITEM = re.compile(r"(?:([^\s:`·,]+):[ \t]*|([^`·,:]*[^`·,:\s])[ \t]*)?`([^`]*)`")
TEST_SEP = re.compile(r"\s*[·,]\s*")


def inside(base, target):
    base, target = os.path.realpath(base), os.path.realpath(target)
    return target == base or target.startswith(base + os.sep)


def profile_tests(root):
    """프로필 경로의 테스트 명령 → (명령 목록 [{dir, cmd}], 설명) 또는 (None, 이유).
    kit 프로필 블록 안의 `- **테스트**:` 줄만 읽고, **값 전체가 해석될 때만** 받는다 (일부만 실행하지 않는다). 줄 없음·빈 값·
    `미정`·맨 "없음"·해석 안 된 글자가 남음은 (None, 이유) → 배포하지 않는다 (테스트가 있는지 모르는 것을 통과로 치지 않는다).
    값 전체가 정확히 `없음 (확인함)`일 때만 ([], 설명). 명령은 백틱 안에 적고 여러 개는 `·`나 `,`로 나눈다. 갈래 형식은 셋:
    (a) `명령` (레포 루트) (b) 폴더: `명령`, 또는 백틱 하나 안의 `폴더: 명령 · 폴더: 명령` (그 폴더에서 실행)
    (c) 이름표 `명령` (콜론 없는 설명. 레포 루트에서 실행, 백틱 안은 나누지 않고 통째로 명령, 이름표는 steps 표시에만 쓴다).
    이름표는 백틱 앞에만 온다. 백틱 뒤에 남은 글자·빈 명령·빈 폴더가 하나라도 있으면 줄 전체가 실패다. 폴더는 실제 경로
    (realpath)가 레포 루트 안이어야 한다. 실패 이유에는 줄의 글자를 싣지 않고 갈래 번호만 싣는다 (명령에 값이 섞일 수 있다).
    티켓 경로는 away.profile_tests로 티켓을 만들 때 고정하므로 이 함수를 쓰지 않는다."""
    try:
        block = kitlib.profile_block(kitlib.read(os.path.join(root, "CLAUDE.md")) or "")
    except OSError:
        block = None
    m = TEST_LINE.search(block or "")
    if not m:
        return None, "프로필 블록에 테스트 줄이 없습니다 (테스트 없이 배포하려면 `없음 (확인함)`으로 적어야 합니다)"
    value = m.group(1).strip()
    if TEST_NONE.fullmatch(value):
        return [], "테스트 없음 (확인함)"
    if not value or value.startswith(("미정", "없음", "`미정", "`없음")):
        return None, "프로필의 테스트 줄이 확인되지 않은 값입니다 (빈 값·미정·없음). 테스트 명령이나 `없음 (확인함)`으로 채운 뒤 다시 실행하세요"
    form = "갈래마다 `명령`, 폴더: `명령`, 이름표 `명령` 중 하나로 적고 ` · `로 나눕니다. 백틱 뒤에는 글자를 두지 않습니다"
    tests, pos, nth = [], 0, 0
    while True:
        nth += 1
        item = TEST_ITEM.match(value, pos)
        if not item:
            return None, f"프로필 테스트 줄의 {nth}번째 갈래를 해석하지 못했습니다 ({form})"
        outer, label, pos = item.group(1), item.group(2), item.end()
        if label and label.startswith(("미정", "없음")):
            return None, f"프로필 테스트 줄의 {nth}번째 갈래가 확인되지 않은 값입니다 (미정·없음)"
        # 이름표가 붙은 갈래는 백틱 안을 나누지 않는다 (명령 글자를 그대로 둔다)
        parts = [item.group(3)] if label else re.split(r"(?<!\S)·(?!\S)", item.group(3))
        for part in parts:
            part = part.strip()
            inner = None if outer or label else re.match(r"([^\s:]*):(?:\s+(.*))?$", part)
            folder = outer if outer else inner.group(1) if inner else "."
            cmd = (inner.group(2) or "").strip() if inner else part
            if not cmd:
                return None, f"프로필 테스트 줄의 {nth}번째 갈래에 빈 명령이 있습니다 (일부만 실행하지 않습니다)"
            if not folder:
                return None, f"프로필 테스트 줄의 {nth}번째 갈래에 빈 폴더가 있습니다"
            where = os.path.join(root, folder)
            if (os.path.isabs(folder) or ".." in folder.replace("\\", "/").split("/") or not os.path.isdir(where)
                    or not inside(root, where)):
                return None, f"프로필 테스트 줄의 {nth}번째 갈래의 폴더가 레포 안에 없습니다"
            test = {"dir": folder, "cmd": cmd}
            if label:
                test["label"] = label
            tests.append(test)
        if pos == len(value):
            return tests, "%d개" % len(tests)
        sep = TEST_SEP.match(value, pos)
        if not sep or sep.end() == len(value):
            return None, f"프로필 테스트 줄의 {nth}번째 갈래 뒤에 해석하지 못한 글자가 있습니다 ({form})"
        pos = sep.end()


def outside_refs(assembly):
    """assembly가 자기 폴더 안의 파일만 쓰는가 → 어긋난 이유 또는 None (해시로 고정할 수 없는 입력은 받지 않는다).
    심볼릭 링크, manifest(중첩 assembly 포함)의 템플릿·자산 목록·자산 경로와 자산 목록의 자산 원본 경로가 assembly 폴더 밖을
    가리키는 경우, 배포 때 명령을 실행해 만드는 자산(`executable`)을 막는다. 자산 목록은 manifest의 `cdk:asset-manifest`
    아티팩트가 가리키는 파일(`properties.file`)과 이름이 `.assets.json`으로 끝나는 파일을 모두 읽는다 (합집합).
    가리킨 목록이 없거나 읽지 못하거나 JSON이 아니면 이유를 돌려준다."""
    def bad(base, value):
        return not isinstance(value, str) or os.path.isabs(value) or not inside(assembly, os.path.join(base, value))

    def load(path):
        with open(path, encoding="utf-8") as f:
            return json.load(f)

    def asset_refs(doc, name):
        """자산 목록의 (원본 경로들, 막는 이유)."""
        refs = []
        for kind, key in (("files", "path"), ("dockerImages", "directory")):
            for asset in (doc.get(kind) or {}).values():
                source = asset.get("source") or {}
                if "executable" in source:
                    return refs, "합성 결과의 자산이 배포 때 명령을 실행합니다 (executable): " + away.mask_text(name, 80)
                refs += [source[key]] if key in source else []
        return refs, None

    def out_of(base, name, refs):
        for ref in refs:
            if bad(base, ref):
                return f"합성 결과({away.mask_text(name, 80)})가 assembly 폴더 밖의 경로를 가리킵니다: {away.mask_text(str(ref), 80)}"
        return None

    try:
        for base, dirs, files in os.walk(assembly):
            for name in dirs + files:
                if os.path.islink(os.path.join(base, name)):
                    return "합성 결과(assembly)에 심볼릭 링크가 있습니다: " + away.mask_text(name, 80)
            lists = [name for name in files if name.endswith(".assets.json")]
            if "manifest.json" in files:
                refs = []
                for artifact in (load(os.path.join(base, "manifest.json")).get("artifacts") or {}).values():
                    props = artifact.get("properties") or {}
                    refs += [props[k] for k in ("templateFile", "file", "directoryName") if k in props]
                    for entries in (artifact.get("metadata") or {}).values():
                        refs += [e["data"]["path"] for e in entries if isinstance(e, dict) and e.get("type") == "aws:cdk:asset"
                                 and isinstance(e.get("data"), dict) and "path" in e["data"]]
                    if artifact.get("type") == "cdk:asset-manifest":
                        if bad(base, props.get("file")):
                            return "합성 결과(manifest.json)의 자산 목록 경로가 없거나 assembly 폴더 밖입니다"
                        lists.append(props["file"])
                reason = out_of(base, "manifest.json", refs)
                if reason:
                    return reason
            for name in dict.fromkeys(lists):   # 가리킨 목록이 없으면 OSError, JSON이 아니면 ValueError → 아래에서 이유로
                listed = os.path.join(base, name)
                refs, reason = asset_refs(load(listed), name)
                reason = reason or out_of(os.path.dirname(listed), name, refs)
                if reason:
                    return reason
    except (OSError, ValueError, AttributeError, TypeError, KeyError) as e:
        return f"합성 결과의 manifest·자산 목록을 읽지 못했습니다 ({type(e).__name__})"
    return None


def assembly_hash(path):
    """assembly 폴더 내용(manifest·템플릿·자산)의 해시: 상대 경로 + 파일 내용. 심볼릭 링크가 있으면 ValueError
    (대상 내용을 고정할 수 없다. 처음에는 outside_refs가 이유를 붙여 막고, 검사 뒤에 생긴 링크는 여기서 걸린다)."""
    h = hashlib.sha256()
    for base, dirs, files in os.walk(path):
        dirs.sort()
        for name in sorted(dirs + files):
            full = os.path.join(base, name)
            rel = os.path.relpath(full, path).replace(os.sep, "/")
            if os.path.islink(full):
                raise ValueError(rel)
            elif os.path.isfile(full):
                if base == path and LOCK_FILE.fullmatch(name):
                    continue
                h.update(f"F\0{rel}\0".encode("utf-8", "surrogateescape"))
                with open(full, "rb") as f:
                    for chunk in iter(lambda: f.read(1 << 20), b""):
                        h.update(chunk)
                h.update(b"\0")
    return h.hexdigest()


def stack_env(assembly, stack):
    """manifest.json에서 이 스택의 (계정, 리전) → ((계정, 리전), None) 또는 (None, 이유).
    미확정(`unknown-account`·`unknown-region`, 환경 무관 스택)이면 실제 대상은 자격 증명이 정하므로 중단한다."""
    try:
        with open(os.path.join(assembly, "manifest.json"), encoding="utf-8") as f:
            artifact = json.load(f)["artifacts"][stack]
        if artifact.get("type") != "aws:cloudformation:stack":
            raise KeyError(stack)
        env = artifact.get("environment")
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return None, f"합성 결과(manifest)에서 스택 {stack}을 찾지 못했습니다"
    m = STACK_ENV.fullmatch(env) if isinstance(env, str) else None
    if not m or "unknown" in m.group(2):
        return None, "스택의 계정·리전이 확정되지 않았습니다 (환경 무관 스택. 스택에 env를 지정해야 합니다)"
    return (m.group(1), m.group(2)), None


def run_profile(args, cwd, root):
    """자리 비움이 꺼져 있을 때: 프로필 줄이 허용한 스택을 검사 뒤 배포한다."""
    entry, why = policy_of(root, args.stack, cwd)
    if not entry:
        why += ". 자리 비움도 꺼져 있어 티켓도 없습니다. 평소처럼 사용자 확인을 받아 배포하세요 (`cdk deploy` + 확인 창)"
        return finish("refused", 3, why, args, None, [{"name": "프로필", "ok": False, "detail": why}])
    steps = [{"name": "프로필", "ok": True, "detail": f"{entry['스택']} · {entry['폴더']} · {entry['계정']} · {entry['리전']}"}]
    profile = ["--profile", args.profile] if args.profile else []

    def failed(name, detail, counts=None):
        steps.append({"name": name, "ok": False, "detail": detail})
        return finish("check_failed", 4, f"배포하지 않았습니다: {detail}. {STOP}", args, root, steps, counts, log)

    os.makedirs(away.LOGS, mode=0o700, exist_ok=True)
    log = os.path.join(away.LOGS, f"{time.strftime('%Y%m%d-%H%M%S')}-{args.stack}.log")
    os.close(os.open(log, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600))

    # 1. 테스트: 프로필의 테스트 줄
    tests, note = profile_tests(root)
    if tests is None:
        return failed("테스트", note)
    if not tests:
        steps.append({"name": "테스트", "ok": True, "detail": note})
    for test in tests:
        code, _ = run_logged(test["cmd"], os.path.join(root, test.get("dir") or "."), log, TEST_TIMEOUT, shell=True)
        shown = away.mask_text(test["cmd"], 200)
        if test.get("label"):
            shown = f"[{away.mask_text(test['label'], 40)}] {shown}"
        detail = f"{shown} → {'시간 초과·실행 실패' if code is None else code}"
        if code != 0:
            return failed("테스트", f"테스트 실패 ({detail})")
        steps.append({"name": "테스트", "ok": True, "detail": detail})

    # 2. 이 실행만 쓰는 폴더에 합성한다. diff와 deploy가 같은 결과물을 읽는다 (검사한 것과 배포하는 것이 같게)
    work = tempfile.mkdtemp(prefix=f"{args.stack}-", dir=away.DIR)
    assembly = os.path.join(work, "cdk.out")
    try:
        code, _ = run_logged(CDK + ["synth", "--quiet", "--output", assembly] + profile, cwd, log, SYNTH_TIMEOUT)
        if code != 0:
            return failed("cdk synth", "cdk synth 실패 (%s)" % ("시간 초과·실행 실패" if code is None else f"끝 코드 {code}"))
        why = outside_refs(assembly)
        if why:
            return failed("cdk synth", why)
        try:
            digest = assembly_hash(assembly)
        except (OSError, ValueError) as e:
            return failed("cdk synth", f"합성 결과를 읽지 못했습니다 ({type(e).__name__})")
        steps.append({"name": "cdk synth", "ok": True, "detail": "끝 코드 0"})

        # 3. 대상: 합성된 스택의 계정·리전이 프로필 줄과 같은가
        env, why = stack_env(assembly, args.stack)
        if env and env != (entry["계정"], entry["리전"]):
            why = f"합성된 스택의 계정·리전({env[0]} · {env[1]})이 프로필 줄({entry['계정']} · {entry['리전']})과 다릅니다"
        if why:
            return failed("대상", why)
        steps.append({"name": "대상", "ok": True, "detail": f"{env[0]} · {env[1]}"})

        # 4. 변경 검사
        # --strict: 없으면 CDK가 비ASCII 글자(한글 설명·환경 변수)가 든 변경을 "Omitted N changes"로 감춘다 → 전부 보고 검사한다
        target = [args.stack, "--app", assembly, "--exclusively"]
        code, out = run_logged(CDK + ["diff"] + target + ["--strict"] + profile, cwd, log, DIFF_TIMEOUT)
        if code != 0:
            return failed("cdk diff", "cdk diff 실패 (%s)" % ("시간 초과·실행 실패" if code is None else f"끝 코드 {code}"))
        verdict, detail, counts = inspect_diff(out)
        steps.append({"name": "cdk diff", "ok": verdict in ("ok", "none"), "detail": detail})
        if verdict == "none":
            return finish("no_changes", 0, "배포할 변경이 없습니다", args, root, steps, counts, log)
        if verdict != "ok":
            return finish("blocked_diff", 4, f"배포하지 않았습니다: {detail}. 이 요약을 사용자에게 보이세요. "
                          "사용자가 원하면 `cdk deploy`를 직접 불러 확인 창으로 진행합니다", args, root, steps, counts, log)

        # 5. 배포 직전 재확인: 프로필 줄·합성 결과가 바뀌었거나, 검사하는 동안 자리 비움이 켜졌으면 배포하지 않는다.
        #    오래 걸리는 것(줄 다시 읽기, assembly 전체 해시)을 먼저 하고 모드는 맨 마지막에 본다
        if policy_of(root, args.stack, cwd)[0] != entry:
            return failed("재확인", "검사하는 동안 프로필의 `cdk 배포` 줄이 바뀌었습니다", counts)
        try:
            same = assembly_hash(assembly) == digest
        except (OSError, ValueError):
            same = False
        if not same:
            return failed("재확인", "검사한 뒤 합성 결과(assembly)가 바뀌었습니다", counts)
        # 6. 배포 1회: 검사한 그 결과물로. 모드 확인과 배포 시작을 같은 잠금 구간에 둔다 (away.py on이 같은 잠금을 잡는다 →
        #    꺼짐을 확인한 뒤 배포를 띄우기 전에 자리 비움이 켜지지 못한다)
        command, proc = CDK + ["deploy"] + target + ["--require-approval", "never"] + profile, None
        with away.state_lock():
            mode, _ = away.mode_now()
            if mode == "off":
                proc = start(command, cwd)
        if mode == "away":
            why = "검사하는 동안 자리 비움 모드가 켜졌습니다. 자리 비움 중의 배포는 티켓이 있어야 합니다. 배포하지 않았습니다. 다시 시도하지 말고 보류하세요"
            steps.append({"name": "재확인", "ok": False, "detail": why})
            queue_refused(root, args)
            return finish("refused", 3, why, args, root, steps, counts, log)
        if mode != "off":
            return failed("재확인", "검사하는 동안 자리 비움 상태 파일을 읽을 수 없게 됐습니다", counts)
        steps.append({"name": "재확인", "ok": True, "detail": "프로필 줄·합성 결과 그대로, 모드 꺼짐"})
        code, _ = run_logged(command, cwd, log, DEPLOY_TIMEOUT, proc=proc)
        if code != 0:
            steps.append({"name": "cdk deploy", "ok": False, "detail": "시간 초과·실행 실패" if code is None else f"끝 코드 {code}"})
            return finish("failed", 5, "배포가 실패했습니다. 다시 시도하거나 되돌리지 말고, 로그를 읽어 실패 내용을 사용자에게 보고하세요",
                          args, root, steps, counts, log)
        steps.append({"name": "cdk deploy", "ok": True, "detail": "끝 코드 0"})
        return finish("deployed", 0, f"{args.stack} 배포 완료 ({detail}, {env[0]} · {env[1]}). 배포 뒤 확인(핵심 기능)을 이어서 하세요",
                      args, root, steps, counts, log)
    finally:
        shutil.rmtree(work, ignore_errors=True)


def finish(result, code, message, args, record, steps, diff=None, log=None):
    if record:
        try:
            away.append_line(away.RUNS, {"ts": int(time.time()), "repo": record, "stack": args.stack, "result": result,
                                         "code": code, "steps": steps, "diff": diff or {}, "log": log})
        except Exception:
            message += " (실행 기록 쓰기 실패)"
    if args.json:
        kitlib.emit({"ok": code == 0, "result": result, "stack": args.stack, "message": message, "steps": steps,
                     "diff": diff or {}, "log": log})
    else:
        (sys.stdout if code == 0 else sys.stderr).write(f"away_deploy: {message}\n")
        for step in steps:
            print(f"- {step['name']}: {'통과' if step['ok'] else '실패'} ({step['detail']})")
        if log:
            print(f"- 로그: {log}")
    return code


def cmd_run(args):
    if not away.STACK_NAME.fullmatch(args.stack or ""):
        raise away.Fail(2, "usage", "--stack <스택 이름>이 필요합니다 (하나만, 영문·숫자·-)")
    if args.profile is not None and not AWS_PROFILE.fullmatch(args.profile):
        raise away.Fail(2, "usage", "--profile <AWS 프로필 이름>이 올바르지 않습니다 (영문·숫자·_.@+-)")
    cwd = os.path.realpath(args.cwd or os.getcwd())
    if not os.path.isdir(cwd):
        raise away.Fail(2, "usage", f"폴더가 없습니다: {cwd}")
    root = kitlib.git(cwd, "rev-parse", "--show-toplevel", timeout=3) or cwd
    mode, st = away.mode_now()
    if mode == "away":
        if args.profile is not None:
            raise away.Fail(2, "usage", "자리 비움 중의 티켓 배포는 --profile을 받지 않습니다 (티켓 경로는 인자를 고정한다)")
        return run_ticket(args, cwd, root, st)
    if mode == "off":
        return run_profile(args, cwd, root)
    why = "자리 비움 상태 파일을 읽지 못해 모드를 판정할 수 없습니다 (away.py status로 확인)"
    return finish("check_failed", 4, f"배포하지 않았습니다: {why}. {STOP}", args, root, [{"name": "모드", "ok": False, "detail": why}])


def run_ticket(args, cwd, root, st):
    """자리 비움 중: 티켓 안에서만 (0.23부터 그대로)."""
    key, steps = away.repo_key(cwd), []
    ticket = find_ticket(st, key, args.stack)
    why = None
    if not ticket:
        why = f"이 레포·스택({args.stack})의 배포 티켓이 없습니다. 배포하지 않았습니다. 이 배포는 보류하고 다른 일을 계속하세요"
    elif ticket.get("locked"):
        why = "이 티켓은 앞선 배포 실패로 잠겼습니다. 다시 시도하지 말고 실패 내용을 최종 보고에 적으세요"
    elif ticket.get("used", 0) >= ticket.get("limit", 0):
        why = f"이 티켓의 횟수({ticket.get('limit')}회)를 다 썼습니다. 배포하지 않았습니다"
    if why:
        queue_refused(root, args)
        return finish("refused", 3, why, args, root, [{"name": "티켓", "ok": False, "detail": why}])
    issued = (st.get("id"), ticket.get("id"))
    steps.append({"name": "티켓", "ok": True, "detail": f"{ticket['used'] + 1}/{ticket['limit']}회째"})

    os.makedirs(away.LOGS, mode=0o700, exist_ok=True)
    log = os.path.join(away.LOGS, f"{time.strftime('%Y%m%d-%H%M%S')}-{args.stack}.log")
    os.close(os.open(log, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600))

    # 1. 테스트: 티켓을 만들 때(사용자가 떠나기 전) 프로필에서 읽어 고정한 명령
    tests = ticket.get("tests") or []
    if not tests:
        steps.append({"name": "테스트", "ok": True, "detail": ticket.get("tests_note") or "테스트 없음"})
    for test in tests:
        where = os.path.join(root, test.get("dir") or ".")
        code, _ = run_logged(test["cmd"], where, log, TEST_TIMEOUT, shell=True)
        shown = away.mask_text(test["cmd"], 200)
        if test.get("label"):
            shown = f"[{away.mask_text(test['label'], 40)}] {shown}"
        steps.append({"name": "테스트", "ok": code == 0, "detail": f"{shown} → {'시간 초과·실행 실패' if code is None else code}"})
        if code != 0:
            return finish("blocked", 4, f"테스트 실패로 배포하지 않았습니다: {shown}", args, root, steps, log=log)

    # 2. 변경 검사
    code, out = run_logged(CDK + ["diff", args.stack, "--exclusively"], cwd, log, DIFF_TIMEOUT)
    if code != 0:
        steps.append({"name": "cdk diff", "ok": False, "detail": "시간 초과·실행 실패" if code is None else f"끝 코드 {code}"})
        return finish("blocked", 4, "cdk diff가 실패해 배포하지 않았습니다", args, root, steps, log=log)
    verdict, detail, counts = inspect_diff(out)
    steps.append({"name": "cdk diff", "ok": verdict in ("ok", "none"), "detail": detail})
    if verdict == "none":
        return finish("no_changes", 0, "배포할 변경이 없습니다 (티켓 횟수는 쓰지 않았습니다)", args, root, steps, counts, log)
    if verdict != "ok":
        return finish("blocked", 4, f"배포하지 않았습니다: {detail}. 사용자 확인이 필요한 변경입니다. 다시 시도하지 말고 보류하세요",
                      args, root, steps, counts, log)

    # 3. 횟수를 먼저 소비한 뒤 배포 1회 (두 탭이 동시에 불러도 한 번만)
    with away.state_lock():
        st = away.active()
        ticket = find_ticket(st, key, args.stack, issued)
        if not ticket or ticket.get("locked") or ticket.get("used", 0) >= ticket.get("limit", 0):
            steps.append({"name": "티켓", "ok": False, "detail": "검사하는 동안 만료·소진·잠김"})
            return finish("refused", 3, "검사하는 동안 티켓이 만료되었거나 다른 실행이 사용했습니다. 배포하지 않았습니다", args, root, steps, counts, log)
        ticket["used"] = ticket.get("used", 0) + 1
        away.save_state(st)
    code, _ = run_logged(CDK + ["deploy", args.stack, "--exclusively", "--require-approval", "never"], cwd, log, DEPLOY_TIMEOUT)
    if code != 0:
        with away.state_lock():
            st = away.load_state()
            ticket = find_ticket(st, key, args.stack, issued)
            if ticket:
                ticket["locked"] = True
                ticket["note"] = "배포 실패로 잠김"
                away.save_state(st)
        steps.append({"name": "cdk deploy", "ok": False, "detail": "시간 초과·실행 실패" if code is None else f"끝 코드 {code}"})
        return finish("failed", 5, "배포가 실패했습니다. 티켓을 잠갔습니다. 다시 시도하거나 되돌리지 말고, 로그를 읽어 실패 내용을 최종 보고에 적으세요",
                      args, root, steps, counts, log)
    steps.append({"name": "cdk deploy", "ok": True, "detail": "끝 코드 0"})
    return finish("deployed", 0, f"{args.stack} 배포 완료 ({detail}). 배포 뒤 확인(핵심 기능)을 이어서 하세요", args, root, steps, counts, log)


def main(argv):
    as_json = "--json" in argv
    try:
        parser = away.Parser(prog="away_deploy.py")
        sub = parser.add_subparsers(dest="cmd")
        p = sub.add_parser("run")
        p.add_argument("--stack")
        p.add_argument("--cwd")
        p.add_argument("--profile")
        p.add_argument("--json", action="store_true")
        args = parser.parse_args(argv)
        if args.cmd != "run":
            raise away.Fail(2, "usage", "명령이 필요합니다: run --stack <스택> [--cwd <폴더>] [--profile <이름>]")
        return cmd_run(args)
    except away.Fail as e:
        code, error, message = e.code, e.error, e.message
    except Exception as e:
        code, error, message = 1, "error", f"{type(e).__name__}: {e}"
    if as_json:
        kitlib.emit({"ok": False, "error": error, "message": message})
    else:
        sys.stderr.write(f"away_deploy.py: {message}\n")
    return code


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))

#!/usr/bin/env bash
# agents.conf(name:cli:model)를 읽어 에이전트별 tmux 세션을 띄우고,
# inbox.md를 감시하는 watch.py를 백그라운드로 실행한다.

set -euo pipefail

REPO_ROOT="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
DIR="$REPO_ROOT/scripts/agent-team"
source "$DIR/_resolve.sh"

mkdir -p "$MAILDIR/roles"

if [[ ! -f "$MAILDIR/agents.conf" ]]; then
  cat <<EOF >&2
agents.conf 가 없습니다: $MAILDIR/agents.conf
예시 (name:cli:model, cli는 claude / antigravity / codex):
main:claude:opus5
code-review:antigravity:gemini-3.6-flash-high
EOF
  exit 1
fi

names=()
clis=()
models=()

while IFS=: read -r name cli model || [[ -n "$name" ]]; do
  name="$(echo "$name" | xargs)"
  [[ -z "$name" || "$name" == \#* ]] && continue
  cli="$(echo "$cli" | xargs)"
  model="$(echo "$model" | xargs)"

  if tmux has-session -t "=$TEAM/$name" 2>/dev/null; then
    echo "이미 실행 중인 세션이 있습니다: $TEAM/$name (scripts/agent-team/stop.sh 로 먼저 정리하세요)" >&2
    exit 1
  fi

  names+=("$name")
  clis+=("$cli")
  models+=("$model")
done < "$MAILDIR/agents.conf"

if [[ ${#names[@]} -eq 0 ]]; then
  echo "agents.conf에 유효한 에이전트가 없습니다." >&2
  exit 1
fi

# role 파일 중 하나라도 비어있거나 <TODO가 남아있으면, 사람과 상호작용하며
# 프로젝트 컨텍스트를 채우는 onboard.sh를 자동으로 붙인다.
needs_onboarding=0
for name in "${names[@]}"; do
  role="$MAILDIR/roles/$name.md"
  { [[ ! -s "$role" ]] || grep -q "<TODO" "$role"; } && needs_onboarding=1
done

if [[ "$needs_onboarding" -eq 1 ]]; then
  if [[ -t 0 && -x "$DIR/onboard.sh" ]]; then
    echo "role 파일에 채워야 할 프로젝트 컨텍스트가 있습니다. 자동 온보딩을 시작합니다."
    echo
    "$DIR/onboard.sh"
    echo
  fi
fi

for name in "${names[@]}"; do
  role="$MAILDIR/roles/$name.md"
  if [[ ! -s "$role" ]] || grep -q "<TODO" "$role"; then
    echo "역할 파일이 비어있습니다: $role — 먼저 작성한 뒤 다시 실행하세요." >&2
    exit 1
  fi
done

# 이전 세션에서 main이 남긴 작업 컨텍스트(context.md)를 이어받을지 사람에게 묻는다.
# stop.sh는 세션만 죽일 뿐 이 파일은 남기므로, 껐다 켜도 여기서 이어붙일 수 있다.
resume_context=0
CONTEXT="$MAILDIR/context.md"
# 공동 main 템플릿의 context.md는 "## <main>" 빈 섹션 제목만 있을 수 있다 - 그건 내용 없음으로 본다.
if [[ -f "$CONTEXT" ]] && grep -qv -e '^## main' -e '^[[:space:]]*$' "$CONTEXT" \
   && printf '%s\n' "${names[@]}" | grep -q '^main'; then
  if [[ -t 0 ]]; then
    echo "이전 세션의 작업 컨텍스트가 있습니다: $CONTEXT"
    echo "----------------------------------------"
    head -15 "$CONTEXT"
    echo "----------------------------------------"
    read -r -p "main이 이 컨텍스트를 이어받게 할까요? (main이 여럿이면 agents.conf 첫 번째) [Y/n] " _ans
    if [[ "$_ans" =~ ^[Nn] ]]; then
      mv "$CONTEXT" "$CONTEXT.bak"
      echo "새로 시작합니다 (이전 내용은 $CONTEXT.bak 에 보관)."
    else
      resume_context=1
    fi
    echo
  else
    echo "이전 컨텍스트가 있지만 비대화형 실행이라 이어받지 않습니다: $CONTEXT"
  fi
fi

: > "$MAILDIR/relay.log"
rm -f "$MAILDIR/NEEDS_ATTN" "$MAILDIR/handoff"
# watch.processed는 inbox.md와 짝을 이루는 "이미 알림 보낸 메일" 기록이다. inbox.md는
# 재시작해도 지우지 않으므로(메일 이력 유지), watch.processed도 여기서 지우면 안 된다 -
# 지우면 다음 watch.py가 inbox.md에 쌓인 과거 메일 전체를 새 메일로 오인해 전부 재알림한다.
touch "$MAILDIR/watch.processed"
touch "$MAILDIR/inbox.md"

# codex는 처음 보는 디렉터리에서 "이 디렉터리를 신뢰하나?" 프롬프트를 띄우고 멈춘다. 사람이
# 지켜보지 않는 워커 세션은 거기서 영영 멈추므로, 세션을 띄우기 전에 프롬프트에서 "Yes"를
# 골랐을 때와 똑같은 항목을 config.toml에 미리 넣어둔다.
codex_trust() {
  local cfg="${CODEX_HOME:-$HOME/.codex}/config.toml"
  grep -qF "[projects.\"$REPO_ROOT\"]" "$cfg" 2>/dev/null && return 0
  mkdir -p "$(dirname "$cfg")"
  printf '\n[projects."%s"]\ntrust_level = "trusted"\n' "$REPO_ROOT" >> "$cfg"
  echo "codex: $REPO_ROOT 를 신뢰 디렉터리로 등록했습니다 ($cfg)"
}

# codex 모델명 해석. "<계열>-latest"(예: sol-latest)면 codex가 받아둔 모델 목록(models_cache.json,
# codex가 뜰 때마다 갱신)에서 gpt-<버전>-<계열> 중 버전이 가장 높은 것을 고른다 - 최상위 플래그십
# (astra 등)으로 넘어가 토큰을 태우지 않게 계열은 고정한다. 구체 슬러그라도 은퇴 예정이라 upgrade가
# 붙어 있으면 그 후속 모델로 따라간다. claude는 CLI 자체가 opus/sonnet 별칭을 최신으로 풀어주므로 따로 할 게 없다.
codex_model() {
  python3 - "$1" "${CODEX_HOME:-$HOME/.codex}/models_cache.json" <<'EOF'
import json, re, sys
want, cache = sys.argv[1], sys.argv[2]
latest = want.endswith("-latest")
try:
    models = json.load(open(cache))["models"]
except (OSError, ValueError, KeyError):
    if latest:
        sys.exit(f"codex 모델 목록이 없습니다({cache}) - codex를 한 번 실행한 뒤 다시 시도하세요")
    print(want); sys.exit()
by_slug = {m["slug"]: m for m in models}
if latest:
    pat = re.compile(rf"gpt-([\d.]+)-{re.escape(want[:-len('-latest')])}")
    found = [(tuple(map(int, g.group(1).split("."))), m["slug"]) for m in models
             if m.get("visibility") == "list" and (g := pat.fullmatch(m["slug"]))]
    if not found:
        sys.exit(f"codex 모델 목록에 {want} 계열 모델이 없습니다")
    want = max(found)[1]
seen = set()
while (by_slug.get(want) or {}).get("upgrade") and want not in seen:
    seen.add(want)
    want = by_slug[want]["upgrade"]["model"]
print(want)
EOF
}

# agy 모델명 해석. "latest-<강도>"면 `agy models` 목록(최신이 위)에서 그 강도의 첫 gemini 모델.
agy_model() {
  [[ "$1" == latest-* ]] || { echo "$1"; return; }
  local m
  m="$(timeout 30 agy models 2>/dev/null | awk -v e="-${1#latest-}" '$1 ~ /^gemini-/ && substr($1, length($1)-length(e)+1) == e { print $1; exit }')"
  [[ -n "$m" ]] || { echo "agy 모델 목록에서 $1 에 맞는 모델을 못 찾았습니다" >&2; return 1; }
  echo "$m"
}

for i in "${!names[@]}"; do
  name="${names[$i]}"
  cli="${clis[$i]}"
  model="${models[$i]}"
  # role 파일 원문에는 항상 ".agent-mail/..."로 적혀 있다 (템플릿 고정 문구).
  # TEAM이 기본값이 아니면 실제 메일함은 .agent-mail-$TEAM/ 이므로, 세션에 넘기기 전에
  # 실제 MAILDIR 이름으로 치환해서 에이전트가 엉뚱한(다른 팀의) 메일함을 보지 않게 한다.
  role_content="$(sed "s#\.agent-mail/#$(basename "$MAILDIR")/#g" "$MAILDIR/roles/$name.md")"

  if [[ "$name" == main* && "$resume_context" -eq 1 ]]; then
    resume_context=0   # main이 여럿(main-gpt/main-claude)이면 첫 번째에게만 붙인다
    role_content+="

## 이전 세션 이어받기

시작하자마자 \`$(basename "$MAILDIR")/context.md\`를 읽고, 어디까지 진행됐는지 3줄 이내로
요약해 사람에게 보여준 뒤 이어서 진행할지 확인한다."
  fi

  case "$cli" in
    claude)
      if [[ "$name" != main* ]]; then
        args=(claude --dangerously-skip-permissions)
      else
        # 사람이 붙는 세션이라 승인 모드로 두되, 팀 메일(agt)만은 미리 허용한다. main-claude처럼
        # 평소엔 사람이 안 보는 상태로 자문 답장만 하는 main이 agt reply 승인 대기에 묶이지 않게.
        # --allowedTools는 가변 인자라 바로 뒤의 위치 인자(role 프롬프트)까지 삼킨다 - 그래서
        # 뒤에 --model이 오도록 맨 앞에 둔다.
        args=(claude --allowedTools "Bash(agt *)")
      fi
      args+=(--model "$model" "$role_content")
      ;;
    antigravity)
      model="$(agy_model "$model")"
      echo "$name: agy $model"
      args=(agy --model "$model")
      if [[ "$name" != main* ]]; then
        args+=(--dangerously-skip-permissions --sandbox)
      fi
      args+=(-i "$role_content")
      ;;
    codex)
      codex_trust
      # agents.conf의 model 칸은 "gpt-5.6-sol-high"처럼 <모델>-<추론강도>로 적는다.
      # codex는 슬러그에 강도가 붙어 있으면 400을 뱉으므로(ChatGPT 계정 실측), 여기서 떼어내
      # -c model_reasoning_effort= 로 따로 넘긴다.
      effort=""
      case "$model" in
        *-minimal|*-low|*-medium|*-high|*-xhigh|*-max|*-ultra|*-persistent)
          effort="${model##*-}"; model="${model%-*}" ;;
      esac
      model="$(codex_model "$model")"
      echo "$name: codex $model${effort:+ ($effort)}"
      args=(codex -m "$model")
      [[ -n "$effort" ]] && args+=(-c "model_reasoning_effort=$effort")
      # claude 워커의 --dangerously-skip-permissions에 해당. codex 자체 샌드박스(-a never
      # -s workspace-write)가 더 안전하지만, 번들 bubblewrap이 네트워크 네임스페이스를 못 만드는
      # 커널(라즈베리파이 등: "loopback: Failed RTM_NEWADDR")에서는 워커의 셸 명령이 전부 막혀
      # agt reply조차 못 한다 - 그 상태의 워커는 그냥 죽은 세션이다.
      # ponytail: 샌드박스 없이 감. bwrap이 도는 머신이면 위 두 플래그로 바꿔 쓰는 게 낫다.
      if [[ "$name" != main* ]]; then
        args+=(--dangerously-bypass-approvals-and-sandbox)
      else
        # main도 같은 이유로 샌드박스를 끈다. 샌드박스가 깨진 머신에선 ls 하나에도 권한 상승
        # 승인 창이 뜨는데, codex는 승인 창 직전에 입력 버퍼를 비우다 1초 안에 안 비면
        # "timed out discarding buffered terminal input"으로 죽는다 (agt view로 실제 터미널이
        # 붙어 있으면 마우스/포커스 이벤트가 계속 들어와 실제로 main-gpt가 이렇게 죽었다).
        # 승인은 on-request로 남겨 모델이 위험하다고 판단한 것만 사람에게 묻게 한다.
        args+=(-s danger-full-access -a on-request)
      fi
      args+=("$role_content")
      # Codex는 시작할 때 자신이 속한 tmux 세션의 마우스 설정을 읽는다.
      args=(bash -c 'tmux set-option -t "$TMUX_PANE" mouse on && exec "$@"' bash "${args[@]}")
      ;;
    *)
      echo "알 수 없는 cli: $cli (agent: $name)" >&2
      exit 1
      ;;
  esac

  # tmux new-session은 이 순간 start.sh 프로세스의 환경을 세션에 스냅샷으로 물려준다.
  # REPO_ROOT/TEAM/MAILDIR을 그대로 두면 에이전트 프로세스 자체가 "나는 이 프로젝트"라는
  # 정보를 안고 태어나서, 나중에 그 세션 안에서 (사람이 시켜서든 스스로든) 다른 프로젝트의
  # scripts/agent-team/send.sh 등을 실행해도 ${VAR:-...} 소프트 디폴트가 이 상속값을 계속
  # 우선시해 조용히 원래 팀의 메일함으로 보낸다 (실사고: agent-team-maildir-leak.md).
  # 에이전트 세션은 이 셋을 몰라야 매번 자기가 실제로 있는 위치 기준으로 새로 계산한다.
  # remain-on-exit: CLI가 뜨자마자 죽으면(명령 없음, 로그인 안 됨, 인자 오류 등) tmux는 세션째
  # 지워버려서 에러 출력도 같이 사라지고, 대시보드에서는 그 에이전트가 말없이 빠진다. pane을
  # dead 상태로 남겨서 무엇이 찍혔는지 볼 수 있게 한다. 같은 명령 시퀀스(\;)에 묶어야 자식이
  # 즉시 죽는 경우에도 옵션이 먼저 걸린다.
  tmux new-session -d -s "$TEAM/$name" -c "$REPO_ROOT" -- env -u REPO_ROOT -u TEAM -u MAILDIR "${args[@]}" \; \
    set-option -w remain-on-exit on
  # 이 세션은 overview pane(작음)과 전용 창(큼) 양쪽에서 동시에 attach된다. 기본값인
  # window-size=latest는 둘 중 "최근에 활성화된 쪽" 크기를 따라가 버려 전용 창이 overview
  # pane 크기로 눌리고 남는 공간이 빈 칸으로 남는다. largest로 두면 항상 더 큰 쪽(전용 창)
  # 크기를 따르고, overview pane은 그 일부만 잘려 보이는 정상적인 동작이 된다.
  tmux set-option -t "=$TEAM/$name:" window-size largest
  echo "tmux 세션 시작: $TEAM/$name ($cli / $model)"
done

# 기동 직후 죽은 에이전트를 바로 알린다 (remain-on-exit 덕에 pane과 에러 출력이 남아 있다).
# 흔한 원인: tmux 서버가 nvm PATH 없이 먼저 떠 있어서 npm으로 깐 CLI를 못 찾는 경우(exit 127).
sleep 2
for name in "${names[@]}"; do
  st="$(tmux display-message -p -t "=$TEAM/$name:" '#{pane_dead} #{pane_dead_status}' 2>/dev/null || echo "1 ?")"
  if [[ "$st" == 1* ]]; then
    echo "⚠ $TEAM/$name 이 기동 직후 종료됨 (exit ${st#1 }) — 에러 확인: tmux attach -t \"=$TEAM/$name\"" >&2
  fi
done

nohup python3 "$DIR/watch.py" >> "$MAILDIR/relay.log" 2>&1 &
echo $! > "$MAILDIR/watch.pid"

# 대시보드는 있으면 편한 보너스일 뿐이지, 여기서 실패한다고 이미 뜬 에이전트 세션까지
# 죽일 이유는 없다 (start.sh 전체가 set -e라 그냥 두면 dashboard.sh 실패가 전체를 죽인다).
"$DIR/dashboard.sh" || echo "⚠ 대시보드 생성 실패 - 에이전트 세션은 정상 기동됐습니다. 나중에 다시: scripts/agent-team/dashboard.sh" >&2

cat <<EOF

릴레이 시작됨. 팀: $TEAM   에이전트: ${names[*]}

세션 확인:     tmux ls | grep "^$TEAM/"
대시보드 보기: scripts/agent-team/view.sh   (분리: Ctrl-b d)
개별 세션 붙기: tmux attach -t "=$TEAM/<name>"
메일 보내기:   scripts/agent-team/send.sh <from> <to1,to2> "<제목>" "<본문>"
답장:          scripts/agent-team/reply.sh <from> <MSG-id> "<본문>"
상태 확인:     scripts/agent-team/status.sh
중지:          scripts/agent-team/stop.sh
로그:          $MAILDIR/relay.log
EOF

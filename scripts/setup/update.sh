#!/usr/bin/env bash
# 이 머신의 agent-team 환경(명령 링크, ~/.tmux.conf 설정 블록)이 템플릿 최신과 같은지 확인하고,
# 다른 것만 고친다. agt upgrade는 대상 프로젝트의 발표 스킬도 동기화한다. install-cli는 머신 설정만 쓴다.
# ~/.tmux.conf에서는 "# agent-team: ..." 마커로 시작하는 블록만 다룬다 - 개인 설정은 안 건드린다.
# 블록 = 마커 줄 + 다음 빈 줄(또는 다음 마커/파일 끝) 전까지. 그래서 본문에 빈 줄을 넣지 않는다.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../agent-team" && pwd)"
BIN_DIR="$HOME/.local/bin"
TMUX_CONF="$HOME/.tmux.conf"
changed=0
PROJECT_ROOT=""

# agt upgrade의 기존 사본은 이 스크립트를 인수 없이 부른다. dispatcher가 export한
# REPO_ROOT를 대상으로 삼되, 최초 설치/수동 머신 업데이트는 --machine-only로 분리한다.
case "$#" in
  0) PROJECT_ROOT="${REPO_ROOT:-}" ;;
  1)
    [[ "$1" == "--machine-only" ]] || { echo "usage: update.sh [--machine-only | --project-root PATH]" >&2; exit 2; }
    ;;
  2)
    [[ "$1" == "--project-root" && -n "$2" ]] || { echo "usage: update.sh [--machine-only | --project-root PATH]" >&2; exit 2; }
    PROJECT_ROOT="$2"
    ;;
  *) echo "usage: update.sh [--machine-only | --project-root PATH]" >&2; exit 2 ;;
esac

# ---- 명령 링크 (agt, agent-team) ----
# Git Bash(MSYS)는 기본 설정에서 ln -s가 심볼릭 링크가 아니라 "파일 복사"로 떨어진다. 복사본은
# readlink -f로도 원본 위치를 되짚을 수 없어서 디스패처가 자기 옆의 init.sh/start.sh를 못 찾는다
# (agt init이 조용히 실패하는 원인). 링크가 안 만들어졌으면 원본 경로를 박은 래퍼를 쓴다.
link_cmd() {
  local dest="$1"
  if [[ "$(readlink -f "$dest" 2>/dev/null)" == "$SCRIPT_DIR/agent-team" ]] \
     || grep -qF "exec \"$SCRIPT_DIR/agent-team\"" "$dest" 2>/dev/null; then
    echo "  ✓ $dest"
    return
  fi
  mkdir -p "$BIN_DIR"
  rm -f "$dest"
  ln -s "$SCRIPT_DIR/agent-team" "$dest" 2>/dev/null || true
  if [[ ! -L "$dest" ]]; then
    printf '#!/usr/bin/env bash\nexec "%s/agent-team" "$@"\n' "$SCRIPT_DIR" > "$dest"
    chmod +x "$dest"
  fi
  echo "  + $dest -> $SCRIPT_DIR/agent-team"
}

echo "명령 링크:"
link_cmd "$BIN_DIR/agent-team"
link_cmd "$BIN_DIR/agt"

# ---- ~/.tmux.conf 블록 ----
block_body() {  # <마커> → 현재 파일 속 그 블록 본문
  awk -v m="$1" '$0==m{f=1;next} f&&(/^$/||/^# agent-team:/){exit} f{print}' "$TMUX_CONF"
}

ensure_block() {  # <마커> <설명>, 원하는 본문은 stdin
  local want tmp
  want="$(cat)"
  touch "$TMUX_CONF"
  if ! grep -qxF "$1" "$TMUX_CONF"; then
    printf '\n%s\n%s\n' "$1" "$want" >> "$TMUX_CONF"
    echo "  + $2"
  elif [[ "$(block_body "$1")" != "$want" ]]; then
    tmp="$(mktemp)"
    printf '%s\n' "$want" > "$tmp.body"
    awk -v m="$1" -v bf="$tmp.body" '
      $0==m { print; while ((getline l < bf) > 0) print l; f=1; next }
      f && (/^$/ || /^# agent-team:/) { f=0 }
      !f { print }' "$TMUX_CONF" > "$tmp"
    cat "$tmp" > "$TMUX_CONF"; rm -f "$tmp" "$tmp.body"
    echo "  ↻ $2"
  else
    echo "  ✓ $2"
    return
  fi
  changed=1
}

drop_block() {  # <마커> - 더 이상 안 쓰는 블록을 바로 앞 빈 줄과 함께 지운다
  grep -qxF "$1" "$TMUX_CONF" 2>/dev/null || return 0
  local tmp; tmp="$(mktemp)"
  awk -v m="$1" '
    skip { if (/^$/ || /^# agent-team:/) skip=0; else next }
    $0==m { skip=1; pend=0; next }
    pend { print ""; pend=0 }
    /^$/ { pend=1; next }
    { print }
    END { if (pend) print "" }' "$TMUX_CONF" > "$tmp"
  cat "$tmp" > "$TMUX_CONF"; rm -f "$tmp"
  echo "  - $1 (삭제)"
  changed=1
}

echo "tmux 설정 ($TMUX_CONF):"

# dashboard.sh 창(overview/agent별/mail) 전환용 단축키. Alt+1~9는 대부분 개인 tmux.conf에
# 이미 있는 흔한 설정이라 M-0만 빠져있는 경우가 많고, Alt+방향키는 보통 패널 이동에 이미 쓰이고
# 있어서 창 전환은 겹치지 않는 Ctrl+Alt로 뺀다.
ensure_block "# agent-team: dashboard 창 전환 단축키" "창 전환 단축키 (Alt+0, Ctrl+Alt+←→)" <<'EOF'
bind -n M-0 select-window -t 0
bind -n C-M-Left previous-window
bind -n C-M-Right next-window
EOF

# dashboard.sh가 mouse on을 켜면 패널 우클릭에 tmux 기본 메뉴(분할/종료 등)가 떠서 실수로 창이
# 쪼개진다. 메뉴만 끈다(Shift+우클릭은 터미널 자체 메뉴/붙여넣기 그대로).
ensure_block "# agent-team: 패널 우클릭 메뉴 끄기" "우클릭 메뉴 끄기" <<'EOF'
unbind -n MouseDown3Pane
unbind -n M-MouseDown3Pane
EOF

# 아래 블록에 합쳐진 예전 블록
drop_block "# agent-team: 드래그하면 PC 클립보드로 복사"

# 웹처럼: 드래그하면 선택만 남고(자동 복사 안 함), Ctrl+C로 복사, 다른 키를 치면 선택이 풀리고
# 그 키는 그대로 CLI로 간다. copy-mode 기본 키(emacs식 이동 등)는 전부 걷어낸다.
# set-clipboard on: 대시보드 패널은 에이전트 세션에 중첩 attach한 것이라 복사는 안쪽 tmux가 OSC 52로
# 보낸다. 기본값 external이면 바깥(대시보드) tmux가 그걸 버려 PC 클립보드까지 안 간다.
# ponytail: 키를 그대로 넘기는 건 아래 목록(ASCII+자주 쓰는 특수키)만. 그 밖의 키(한글 등)는 Any로
# 선택만 풀리고 그 첫 글자는 버려진다 - tmux 바인딩에서 "눌린 키"를 다시 보낼 방법이 없어서.
copy_keys() {
  echo "set -g set-clipboard on"
  echo "unbind -T copy-mode -a"
  echo "bind -T copy-mode MouseDown1Pane select-pane \\; send -X clear-selection"
  echo "bind -T copy-mode MouseDrag1Pane select-pane \\; send -X begin-selection"
  echo "bind -T copy-mode WheelUpPane select-pane \\; send -N5 -X scroll-up"
  echo "bind -T copy-mode WheelDownPane select-pane \\; send -N5 -X scroll-down"
  echo "bind -T copy-mode C-c send -X copy-pipe-and-cancel"
  echo "bind -T copy-mode Escape send -X cancel"
  echo "bind -T copy-mode Any send -X cancel"
  local k q b i
  for k in Space Enter BSpace Tab BTab Up Down Left Right Home End PageUp PageDown Delete C-a C-d C-e C-l C-r C-u C-w C-z; do
    echo "bind -T copy-mode $k { send -X cancel; send-keys $k }"
  done
  for i in $(seq 33 126); do
    k="$(printf "\\$(printf %o "$i")")"
    [[ "$k" == "'" ]] && q="\"'\"" || q="'$k'"
    [[ "$k" == ";" ]] && b='\;' || b="$q"   # 키 이름 자리의 ;는 따옴표로도 안 되고 \;로 써야 한다
    echo "bind -T copy-mode $b { send -X cancel; send-keys -l $q }"
  done
}
# 파이프(copy_keys | ensure_block)면 ensure_block이 서브셸에서 돌아 changed가 사라진다
ensure_block "# agent-team: 웹처럼 드래그 선택 + Ctrl+C 복사" \
  "드래그 선택 + Ctrl+C 복사 (터미널이 OSC 52를 지원해야 함)" < <(copy_keys)

if (( changed )) && tmux info >/dev/null 2>&1; then
  tmux source-file "$TMUX_CONF" && echo "  → 떠 있는 tmux에 다시 불러옴"
fi

if [[ -n "$PROJECT_ROOT" ]]; then
  python3 "$SCRIPT_DIR/../setup/sync-presentation-skill.py" "$PROJECT_ROOT"
fi

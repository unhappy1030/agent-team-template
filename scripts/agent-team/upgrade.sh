#!/usr/bin/env bash
# scripts/agent-team을 최신화하고 발표 구성안 스킬 파일을 동기화한다. .agent-mail(roles/agents.conf 등
# 프로젝트별 팀 설정은 건드리지 않는다.
# usage: agent-team upgrade
set -euo pipefail

REPO_ROOT="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
DIR="$REPO_ROOT/scripts/agent-team"

# init.sh와 동일한 템플릿 소스 탐색: 로컬 클론 우선, 없으면 GitHub에서 임시로 클론.
find_template() {
  local candidate
  for candidate in "$HOME/repo/agent-team-template" "$HOME/repo/agent_team_template"; do
    [[ -d "$candidate/agent-mail-template" ]] && { echo "$candidate"; return; }
  done

  local tmp; tmp="$(mktemp -d)"
  git clone --depth 1 --quiet \
    https://github.com/unhappy1030/agent-team-template.git "$tmp" >&2
  echo "$tmp"
}

TEMPLATE_DIR="$(find_template)"

if [[ -d "$TEMPLATE_DIR/.git" ]]; then
  echo "템플릿 저장소 pull: $TEMPLATE_DIR"
  git -C "$TEMPLATE_DIR" pull --ff-only
fi

# 명령 링크/~/.tmux.conf 같은 머신 설정도 최신으로 (이미 맞는 건 건너뛴다). 템플릿 저장소
# 안에서 upgrade해도 이건 적용되도록 아래 "대상 없음" 종료보다 먼저 한다.
"$TEMPLATE_DIR/scripts/setup/update.sh" --project-root "$REPO_ROOT"

if [[ "$(cd "$TEMPLATE_DIR/scripts/agent-team" && pwd)" == "$DIR" ]]; then
  echo "여기가 이미 템플릿 저장소 자체입니다 - upgrade할 대상이 없습니다: $DIR" >&2
  exit 1
fi

echo "동기화: $TEMPLATE_DIR/scripts/agent-team -> $DIR"
mkdir -p "$DIR"
rsync -a --delete --exclude='__pycache__' "$TEMPLATE_DIR/scripts/agent-team/" "$DIR/"
chmod +x "$DIR"/*.sh "$DIR/agent-team"

# init.sh와 동일하게, 갓 rsync해온 템플릿 원본(동적 REPO_ROOT 계산)을 이 프로젝트
# 경로($REPO_ROOT)로 다시 박아둔다.
for f in "$DIR"/*.sh; do
  sed -i "s#^REPO_ROOT=.*REPO_ROOT:-.*#REPO_ROOT=\"$REPO_ROOT\"#" "$f"
done

cat <<EOF

완료. scripts/agent-team이 최신 버전으로 갱신됐습니다.
watch.py가 떠 있는 팀이 있다면 코드 변경을 반영하려면 재시작하세요: agent-team stop && agent-team start
EOF

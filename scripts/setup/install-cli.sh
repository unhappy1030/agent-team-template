#!/usr/bin/env bash
# agt/agent-team 명령을 ~/.local/bin에 링크하고 ~/.tmux.conf 설정 블록을 넣는다. update.sh를
# 머신 전용 모드로 호출하므로 REPO_ROOT를 상속해도 프로젝트 스킬은 배포하지 않는다.
# 여러 저장소에 이 템플릿을 설치해도 마지막에 설치한 저장소의 스크립트로 링크가 잡히는데,
# 디스패처(agent-team) 자체는 매번 실행 시점의 cwd로 대상 저장소/팀을 찾으므로 상관없다.
set -euo pipefail

"$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/update.sh" --machine-only

BIN_DIR="$HOME/.local/bin"
case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *)
    echo
    echo "PATH에 $BIN_DIR 이 없습니다. 셸 설정(.bashrc/.zshrc)에 아래 한 줄을 추가하세요:"
    echo "  export PATH=\"$BIN_DIR:\$PATH\""
    ;;
esac

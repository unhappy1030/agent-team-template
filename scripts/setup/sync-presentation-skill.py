#!/usr/bin/env python3
"""Sync the presentation skill and its two references into one project."""

import hashlib
import json
import os
import stat
import sys
import tempfile
from pathlib import Path


SKILL_FILES = {
    "SKILL.md": Path(".agents/skills/presentation-planning/SKILL.md"),
    "references/presentation-workflow.md": Path("docs/presentation-workflow.md"),
    "references/presentation-design-system.md": Path("docs/presentation-design-system.md"),
}
STATE_PATH = Path(".agents/skills/.presentation-planning-sync.json")


class PathConflict(Exception):
    pass


def digest(data):
    return hashlib.sha256(data).hexdigest()


def ensure_directory(root, parts):
    current = root
    for part in parts:
        current = current / part
        try:
            mode = current.lstat().st_mode
        except FileNotFoundError:
            current.mkdir(exist_ok=True)
            mode = current.lstat().st_mode
        if stat.S_ISLNK(mode):
            raise PathConflict(f"심볼릭 링크 경로 보존: {current.relative_to(root)}")
        if not stat.S_ISDIR(mode):
            raise PathConflict(f"디렉터리가 아닌 경로 보존: {current.relative_to(root)}")
    return current


def atomic_write(path, data, mode):
    fd, temp_name = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)
        os.chmod(temp_name, mode)
        os.replace(temp_name, path)
    finally:
        try:
            os.unlink(temp_name)
        except FileNotFoundError:
            pass


def read_state(path):
    try:
        mode = path.lstat().st_mode
    except FileNotFoundError:
        return {}
    if stat.S_ISLNK(mode) or not stat.S_ISREG(mode):
        raise PathConflict(f"동기화 기록 경로 보존: {path}")
    try:
        state = json.loads(path.read_text(encoding="utf-8"))
        files = state["files"]
        if state.get("version") != 1 or not isinstance(files, dict):
            raise ValueError
        if any(
            not isinstance(key, str)
            or not isinstance(value, str)
            or len(value) != 64
            or any(char not in "0123456789abcdef" for char in value)
            for key, value in files.items()
        ):
            raise ValueError
    except (OSError, ValueError, KeyError, TypeError):
        raise PathConflict(f"형식이 다른 동기화 기록 보존: {path}")
    return files


def main():
    if len(sys.argv) != 2:
        print("usage: sync-presentation-skill.py PROJECT_ROOT", file=sys.stderr)
        return 2

    source_root = Path(__file__).resolve().parents[2]
    project_arg = Path(sys.argv[1]).expanduser()
    try:
        project_root = project_arg.resolve(strict=True)
    except OSError as exc:
        print(f"대상 프로젝트를 열 수 없습니다: {project_arg}: {exc}", file=sys.stderr)
        return 1
    if not project_root.is_dir():
        print(f"대상 프로젝트가 디렉터리가 아닙니다: {project_root}", file=sys.stderr)
        return 1
    if project_root == source_root:
        print(f"템플릿 저장소 자체이므로 발표 스킬을 복사하지 않습니다: {project_root}")
        return 0

    sources = {}
    for name, source_rel in SKILL_FILES.items():
        source = source_root / source_rel
        if source.is_symlink() or not source.is_file():
            print(f"템플릿 원본이 없거나 일반 파일이 아닙니다: {source}", file=sys.stderr)
            return 1
        sources[name] = (source.read_bytes(), stat.S_IMODE(source.stat().st_mode))

    print(f"발표 구성안 스킬 동기화: {project_root}")
    try:
        ensure_directory(project_root, [".agents", "skills"])
        state_path = project_root / STATE_PATH
        records = read_state(state_path)
    except PathConflict as exc:
        print(f"  ! {exc}; 자동 배포를 건너뜁니다.")
        return 0

    updated_records = dict(records)
    for name, (source_bytes, source_mode) in sources.items():
        dest_rel = Path(".agents/skills/presentation-planning") / name
        try:
            ensure_directory(project_root, dest_rel.parent.parts)
        except PathConflict as exc:
            print(f"  ! {exc}; 해당 파일은 보존했습니다.")
            continue

        destination = project_root / dest_rel
        try:
            dest_mode = destination.lstat().st_mode
        except FileNotFoundError:
            dest_mode = None

        if dest_mode is not None and (stat.S_ISLNK(dest_mode) or not stat.S_ISREG(dest_mode)):
            print(f"  ! 기존 사용자 경로 보존: {dest_rel}")
            continue

        source_hash = digest(source_bytes)
        if dest_mode is None:
            atomic_write(destination, source_bytes, source_mode)
            updated_records[name] = source_hash
            print(f"  + 신규 설치: {dest_rel}")
            continue

        destination_hash = digest(destination.read_bytes())
        if destination_hash == source_hash:
            updated_records[name] = source_hash
            print(f"  ✓ 변경 없음: {dest_rel}")
        elif records.get(name) == destination_hash:
            atomic_write(destination, source_bytes, source_mode)
            updated_records[name] = source_hash
            print(f"  ↻ 업데이트: {dest_rel}")
        else:
            print(f"  ! 수정된 사용자 파일 보존: {dest_rel}")

    if updated_records != records:
        state_bytes = (
            json.dumps({"version": 1, "files": updated_records}, ensure_ascii=False, indent=2)
            + "\n"
        ).encode("utf-8")
        try:
            atomic_write(state_path, state_bytes, 0o600)
        except OSError as exc:
            print(f"동기화 기록을 저장하지 못했습니다: {state_path}: {exc}", file=sys.stderr)
            return 1

    return 0


if __name__ == "__main__":
    raise SystemExit(main())

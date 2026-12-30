#!/usr/bin/env bash
# sync-skills.sh — install the `knowledge` agent skill into every harness root.
#
# Usage:
#   scripts/sync-skills.sh [--dry-run] [--link] [--force] [--check] [--only dsh,codex,pi,omp] [--user USER]
#
# The single source is skills/knowledge/ (SKILL.md + references/). Each
# target root that exists (or can be created) receives a `knowledge/` copy;
# roots that do not exist are skipped and reported. Targets (v1 harnesses):
#   dsh   ~/.dsh/skills/knowledge
#   codex ~/.codex/skills/knowledge
#   pi    ~/.pi/agent/skills/knowledge     (only if ~/.pi exists)
#   omp   ~/.omp/agent/skills/knowledge    (only if ~/.omp exists)
#
# Options:
#   --dry-run     print what would change; write nothing
#   --link        symlink the skill directory instead of copying
#   --force       replace a non-symlink target (a directory) that is not ours
#   --check       report drift between the source and each installed copy; exit 1 on drift
#   --only LIST   comma-separated subset of: dsh,codex,pi,omp
#   --user USER   install for USER's home instead of $HOME
#
# Idempotent: a copy whose content matches the source is left untouched.
set -euo pipefail

SCRIPT_PATH=$(readlink -f -- "${BASH_SOURCE[0]}")
SCRIPT_DIR=$(dirname -- "$SCRIPT_PATH")
REPO=$(readlink -f -- "$SCRIPT_DIR/..")
SRC="$REPO/skills/knowledge"
SKILL_NAME=knowledge
DRY_RUN=0
LINK=0
FORCE=0
CHECK=0
ONLY=""
TARGET_USER=""

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    --link) LINK=1; shift ;;
    --force) FORCE=1; shift ;;
    --check) CHECK=1; shift ;;
    --only) ONLY=${2:?missing value for --only}; shift 2 ;;
    --user) TARGET_USER=${2:?missing value for --user}; shift 2 ;;
    --help|-h) sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "sync-skills: unknown argument: $1" >&2; exit 2 ;;
  esac
done

[ -f "$SRC/SKILL.md" ] || { echo "sync-skills: missing $SRC/SKILL.md" >&2; exit 1; }

if [ -n "$TARGET_USER" ]; then
  TARGET_HOME=$(getent passwd "$TARGET_USER" 2>/dev/null | awk -F: '{print $6}')
  [ -n "$TARGET_HOME" ] || { echo "sync-skills: no such user: $TARGET_USER" >&2; exit 1; }
else
  TARGET_HOME=${HOME:?HOME is not set}
fi

# target id -> destination directory
target_dir() {
  case "$1" in
    dsh) echo "$TARGET_HOME/.dsh/skills/$SKILL_NAME" ;;
    codex) echo "$TARGET_HOME/.codex/skills/$SKILL_NAME" ;;
    pi) echo "$TARGET_HOME/.pi/agent/skills/$SKILL_NAME" ;;
    omp) echo "$TARGET_HOME/.omp/agent/skills/$SKILL_NAME" ;;
  esac
}

target_root_exists() {
  case "$1" in
    dsh) [ -d "$TARGET_HOME/.dsh" ] ;;
    codex) [ -d "$TARGET_HOME/.codex" ] ;;
    pi) [ -d "$TARGET_HOME/.pi" ] ;;
    omp) [ -d "$TARGET_HOME/.omp" ] ;;
  esac
}

want_target() {
  [ -z "$ONLY" ] && return 0
  case ",$ONLY," in
    *",$1,"*) return 0 ;;
    *) return 1 ;;
  esac
}

# Content hash of a skill directory (sorted file list + sha256 of each file).
dir_hash() {
  local d=$1
  ( cd "$d" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum ) | sha256sum | awk '{print $1}'
}

# The copy at $1 belongs to this script when its SKILL.md declares our name.
is_ours() {
  local f="$1/SKILL.md"
  [ -f "$f" ] && grep -q '^name:[[:space:]]*knowledge[[:space:]]*$' "$f"
}

SRC_REAL=$(readlink -f -- "$SRC")
SRC_HASH=$(dir_hash "$SRC")
fail=0

for t in dsh codex pi omp; do
  want_target "$t" || continue
  dest=$(target_dir "$t")

  if [ "$CHECK" = 1 ]; then
    if [ -L "$dest" ]; then
      if [ "$(readlink -f -- "$dest" 2>/dev/null || true)" = "$SRC_REAL" ]; then
        echo "OK    $t: $dest -> $SRC"
      else
        echo "DRIFT $t: $dest is a symlink to $(readlink -- "$dest" 2>/dev/null || echo '?')"
        fail=1
      fi
    elif [ -d "$dest" ]; then
      if [ "$(dir_hash "$dest")" = "$SRC_HASH" ]; then
        echo "OK    $t: $dest is up to date"
      else
        echo "DRIFT $t: $dest differs from $SRC"
        fail=1
      fi
    elif target_root_exists "$t"; then
      echo "MISSING $t: $dest (run scripts/sync-skills.sh)"
      fail=1
    else
      echo "SKIP  $t: harness root not present"
    fi
    continue
  fi

  if [ "$LINK" = 1 ]; then
    if [ -L "$dest" ] && [ "$(readlink -f -- "$dest" 2>/dev/null || true)" = "$SRC_REAL" ]; then
      echo "OK    $t: $dest -> $SRC"
      continue
    fi
    if [ -e "$dest" ] && [ ! -L "$dest" ] && ! is_ours "$dest"; then
      echo "REFUSE $t: $dest exists and is not the knowledge skill (use --force to replace)" >&2
      fail=1
      continue
    fi
    if [ "$DRY_RUN" = 1 ]; then
      echo "WOULD link $t: $dest -> $SRC"
      continue
    fi
    mkdir -p "$(dirname -- "$dest")"
    rm -rf -- "$dest"
    ln -s "$SRC" "$dest"
    echo "LINK  $t: $dest -> $SRC"
    continue
  fi

  if [ -L "$dest" ]; then
    if [ "$(readlink -f -- "$dest" 2>/dev/null || true)" = "$SRC_REAL" ]; then
      echo "OK    $t: $dest -> $SRC (symlink)"
      continue
    fi
    if [ "$FORCE" != 1 ] && [ -e "$dest" ] && ! is_ours "$dest"; then
      echo "REFUSE $t: $dest is a symlink to another skill (use --force to replace)" >&2
      fail=1
      continue
    fi
    if [ "$DRY_RUN" = 1 ]; then
      echo "WOULD replace symlink $t: $dest"
      continue
    fi
    rm -f -- "$dest"
  elif [ -e "$dest" ]; then
    if [ -d "$dest" ] && [ "$(dir_hash "$dest")" = "$SRC_HASH" ]; then
      echo "OK    $t: $dest is up to date"
      continue
    fi
    if [ ! -d "$dest" ] || ! is_ours "$dest"; then
      echo "REFUSE $t: $dest exists and is not the knowledge skill (use --force to replace)" >&2
      fail=1
      continue
    fi
    # Our own copy (an earlier sync, possibly an older version): update it.
    if [ "$DRY_RUN" = 1 ]; then
      echo "WOULD update $t: $dest"
      continue
    fi
    tmp="$dest.tmp.$$"
    rm -rf -- "$tmp"
    cp -R "$SRC" "$tmp"
    rm -rf -- "$dest"
    mv "$tmp" "$dest"
    echo "COPY  $t: $dest (updated)"
    continue
  fi

  if [ "$DRY_RUN" = 1 ]; then
    echo "WOULD install $t: $dest"
    continue
  fi
  mkdir -p "$(dirname -- "$dest")"
  cp -R "$SRC" "$dest"
  echo "COPY  $t: $dest"
done

if [ "$CHECK" = 1 ]; then
  if [ "$fail" -ne 0 ]; then
    echo "sync-skills: drift found (run scripts/sync-skills.sh to update)" >&2
    exit 1
  fi
  echo "sync-skills: all present copies match $SRC"
fi
exit "$fail"

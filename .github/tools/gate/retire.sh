#!/bin/bash
# Retires a worktree without making a husk.
#
#   bash C:/git/adp/etalii.adp.ide.standalone/.github/tools/gate/retire.sh <name>
#
#   name   the worktree's directory name under .claude/worktrees/
#
# `git worktree remove` on this machine deregisters a worktree and then, on the long paths a build
# leaves behind, fails to delete it - leaving a directory without its .git that answers every git
# command for the MAIN CHECKOUT until somebody deletes it by hand. Every worktree that ran the gates
# is one of those waiting to happen. So this never asks git to delete the tree: it deletes it by
# absolute path, its .git file last, and only then prunes the registration. The husk is never made,
# rather than handled safely afterwards. (The first version deleted node_modules and then called
# `git worktree remove`; the long paths were also in dotnet's obj/, and it left a husk every time.)
#
# Refuses, before deleting anything: a copy that is not develop's; a caller whose shell is inside
# the worktree; a directory that is not a registered worktree of its own - a husk, the main
# checkout, a dangling .git; uncommitted changes; commits that have not landed on develop; and any
# link whose target lies outside the worktree, since a delete that followed it could reach real
# source. It cannot see whether another session is working in the worktree - check that first
# (processes.md, "Retiring a worktree"). It does not delete the branch.
#
# Ends in one RESULT= line; only RESULT=retired is a retirement. If git's removal still leaves the
# directory, it says so and runs no git command in it: that directory is a husk.
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY

if [ $# -ne 1 ] || [ -z "${1:-}" ]; then
  echo "usage: retire.sh <name>"
  echo "RESULT=missing-arguments"
  exit 1
fi
NAME=$1
case "$NAME" in
  *[!A-Za-z0-9._-]* | .*)
    echo "RESULT=bad-name ('$NAME': a directory name under .claude/worktrees/, nothing else)"
    exit 1
    ;;
esac

HERE=$(cd "$(dirname "$0")" && pwd) || { echo "RESULT=aborted-cannot-locate-script"; exit 3; }
. "$HERE/gate-lib.sh" 2>/dev/null
if ! type gate_canon gate_main_checkout gate_is_develops gate_tree_matches_head > /dev/null 2>&1; then
  echo "RESULT=aborted-library-missing ($HERE/gate-lib.sh)"
  exit 3
fi
MAIN=$(gate_main_checkout "$HERE") || { echo "RESULT=aborted-no-main-checkout (from $HERE)"; exit 3; }
if ! gate_is_develops "$MAIN" "$HERE" retire.sh gate-lib.sh; then
  echo "RESULT=aborted-not-develops-gate ($GATE_DIFFERS differs from develop's copy, or develop has none)"
  exit 3
fi

T="$MAIN/.claude/worktrees/$NAME"
if [ ! -e "$T" ]; then echo "RESULT=no-such-directory ($T)"; exit 1; fi
T_C=$(gate_canon "$T")
case "$(gate_canon "$(pwd -P)")" in
  "$T_C" | "$T_C"/*)
    echo "RESULT=cwd-inside-target (your shell is in $T - leave it first; a removal from inside fails)"
    exit 1
    ;;
esac

# --- Is it what it claims to be? Only --show-toplevel compared against the path tells a husk from
# --- a worktree; everything else a husk answers for the main checkout.
MAIN_C=$(gate_canon "$(git -C "$MAIN" rev-parse --show-toplevel)")
TOP=$(git -C "$T" rev-parse --show-toplevel 2> /dev/null || true)
if [ -z "$TOP" ]; then
  echo "RESULT=not-a-worktree (git will not answer for $T - a dangling .git file? Look with file tools)"
  exit 1
fi
if [ "$(gate_canon "$TOP")" = "$MAIN_C" ]; then
  echo "RESULT=target-is-a-husk ($T resolves to the main checkout: run no git command in it, look with file tools, delete it by hand)"
  exit 1
fi
if [ "$(gate_canon "$TOP")" != "$T_C" ]; then
  echo "RESULT=not-its-own-worktree ($T resolves to $TOP)"
  exit 1
fi
REGISTERED=no
while IFS= read -r line; do
  case "$line" in
    "worktree "*) if [ "$(gate_canon "${line#worktree }")" = "$T_C" ]; then REGISTERED=yes; fi ;;
  esac
done < <(git -C "$MAIN" worktree list --porcelain)
if [ "$REGISTERED" != yes ]; then echo "RESULT=not-registered ($T is not in git's worktree list)"; exit 1; fi

# --- Would anything be lost? Tracked files by CONTENT, not by `git status`: a worktree that ran the
# --- client tests has its generated files rewritten with other line endings, which status calls
# --- modified with nothing changed - the shared gate's first bug, and this script's first real
# --- refusal. Untracked files are a separate question and a separate answer.
gate_tree_matches_head "$T"
case $? in
  0) ;;
  1)
    git -C "$T" diff --stat HEAD --
    echo "RESULT=uncommitted-changes"
    exit 1
    ;;
  *)
    echo "RESULT=cannot-read-status"
    exit 1
    ;;
esac
UNTRACKED=$(git -C "$T" ls-files --others --exclude-standard) || { echo "RESULT=cannot-read-status"; exit 1; }
if [ -n "$UNTRACKED" ]; then
  printf '%s\n' "$UNTRACKED" | head -20
  echo "RESULT=untracked-files (not ignored, so possibly somebody's work - move or delete them yourself, then retire)"
  exit 1
fi
HEAD_SHA=$(git -C "$T" rev-parse --verify -q HEAD) || { echo "RESULT=cannot-read-head"; exit 1; }
if ! git -C "$MAIN" merge-base --is-ancestor "$HEAD_SHA" develop; then
  # Patch-id, not ancestry: a commit that landed under a different sha is not lost work.
  #
  # A rebase, a squash merge or a CONFLICT-RESOLVED cherry-pick changes the patch, so such a
  # commit can be upstream in CONTENT while its patch id matches nothing. Measured on 2026-09-20:
  # csel's c909ee02 landed as 1101259d through a resolved pick, and this check named it as if
  # nobody had landed it. The refusal STAYS - from in here, that case and work nobody landed look
  # identical, and guessing would delete somebody's only copy. What it must not do is state the
  # stronger claim, so it names each commit WITH ITS SUBJECT and says what to check instead.
  # No bypass flag: an override is the workaround that defeats the guard, and a branch that lands
  # normally makes the comparison moot.
  UNMATCHED=$(git -C "$MAIN" cherry develop "$HEAD_SHA") || { echo "RESULT=cannot-compare-with-develop"; exit 1; }
  if printf '%s\n' "$UNMATCHED" | grep -q '^+'; then
    printf '%s\n' "$UNMATCHED" | grep '^+' | cut -d' ' -f2 | while IFS= read -r sha; do
      printf '+ %s\n' "$(git -C "$MAIN" log --format='%h %s' -1 "$sha" 2> /dev/null || printf '%s (subject unreadable)' "$sha")"
    done
    echo "No patch-id match on develop for the commits above. A rebase, a squash merge or a"
    echo "conflict-resolved cherry-pick produces exactly this while the CONTENT is upstream, so"
    echo "check the content on develop rather than the messages. Retiring once the branch itself"
    echo "lands makes this comparison moot."
    echo "RESULT=unmatched-commits"
    exit 1
  fi
fi

# --- Could a delete reach outside? npm's workspace links are junctions with absolute targets
# --- inside their own tree, which is harmless; a link out of the tree is a reason to stop.
OUTSIDE=""
while IFS= read -r link; do
  target=$(readlink -m "$link" 2> /dev/null || true)
  case "$(gate_canon "${target:-/nowhere}")" in
    "$T_C"/*) ;;
    *) OUTSIDE="$OUTSIDE$link -> ${target:-unresolvable}"$'\n' ;;
  esac
done < <(find "$T" -path "$T/.git" -prune -o -type l -print 2> /dev/null)
if [ -n "$OUTSIDE" ]; then
  printf '%s' "$OUTSIDE"
  echo "RESULT=link-outside (a delete that followed one of these could reach files outside $T)"
  exit 1
fi

# --- Delete the working tree by absolute path, then its registration. Not `git worktree remove`:
# --- it deregisters first and then stops at Windows' 260-character limit, and the long paths are
# --- wherever a build put them - node_modules, and dotnet's obj/ (measured up to 265 characters,
# --- e.g. .../obj/Debug/net10.0/<Module>.GeneratedMSBuildEditorConfig.editorconfig). The first
# --- version deleted node_modules only, and every real retirement after it still left a husk.
# --- rm -rf has no such limit. The .git file goes LAST, so until the tree is empty the directory
# --- is still a worktree of its own - never a husk; a delete that stops early leaves a registered
# --- worktree with files missing, every one of them on develop, restorable with git checkout.
echo "Deleting $T by absolute path, its .git file last, then pruning its registration."
while IFS= read -r entry; do
  rm -rf "$entry"
done < <(find "$T" -mindepth 1 -maxdepth 1 ! -name .git 2> /dev/null)
LEFT=$(find "$T" -mindepth 1 -maxdepth 1 ! -name .git 2> /dev/null | head -10)
if [ -n "$LEFT" ]; then
  printf '%s\n' "$LEFT"
  echo "RESULT=could-not-empty-worktree (still registered, still its own worktree, not a husk - something holds these files; stop what holds them and run retire.sh again)"
  exit 1
fi
rm -f "$T/.git"
rmdir "$T" 2> /dev/null
if [ -e "$T" ]; then
  echo "Left behind (listed with file tools):"
  ls -A "$T" | head -20
  echo "RESULT=directory-survived (its .git is gone: run no git command in it; look, then delete it by hand)"
  exit 1
fi
git -C "$MAIN" worktree prune
while IFS= read -r line; do
  case "$line" in
    "worktree "*) if [ "$(gate_canon "${line#worktree }")" = "$T_C" ]; then echo "RESULT=still-registered"; exit 1; fi ;;
  esac
done < <(git -C "$MAIN" worktree list --porcelain)
echo "RESULT=retired ($T)"

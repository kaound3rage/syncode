#!/usr/bin/env bash
set -o pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/syncode-test.XXXXXX")

export SYNCODE_DATA_DIR="$WORK/data"
export SYNCODE_MASTER_PASSWORD="test-master-pw"
export SYNCODE_TEST=1
export SYNCODE_ASSUME_YES=1
export SYNCODE_LIB=1
export NO_COLOR=1

. "$ROOT/syncode.sh"

PASS=0
FAIL=0

check() {
  local name="$1"
  shift
  if ( "$@" ) >/dev/null 2>&1; then
    PASS=$((PASS + 1))
    printf 'ok   %s\n' "$name"
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL %s\n' "$name"
  fi
}

check_fail() {
  local name="$1"
  shift
  if ( "$@" ) >/dev/null 2>&1; then
    FAIL=$((FAIL + 1))
    printf 'FAIL %s\n' "$name"
  else
    PASS=$((PASS + 1))
    printf 'ok   %s\n' "$name"
  fi
}

finish() {
  rm -rf "$WORK"
  rm -rf "$RUN_TMP"
  printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
  if [ "$FAIL" -gt 0 ]; then
    exit 1
  fi
  exit 0
}

trap finish EXIT

git config --global --get user.email >/dev/null 2>&1 || true
export GIT_AUTHOR_NAME=test
export GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test
export GIT_COMMITTER_EMAIL=test@example.com

mkdir -p "$WORK/remotes"
git init --bare -q "$WORK/remotes/gh.git"
git init --bare -q "$WORK/remotes/gl.git"
git init -q "$WORK/src"
git -C "$WORK/src" checkout -q -b main

printf 'one\n' > "$WORK/src/a.txt"
git -C "$WORK/src" add a.txt
git -C "$WORK/src" commit -qm "c1"
C1=$(git -C "$WORK/src" rev-parse HEAD)

git -C "$WORK/src" remote add gh "$WORK/remotes/gh.git"
git -C "$WORK/src" remote add gl "$WORK/remotes/gl.git"
git -C "$WORK/src" push -q gh main

printf 'two\n' >> "$WORK/src/a.txt"
git -C "$WORK/src" commit -qam "c2"
C2=$(git -C "$WORK/src" rev-parse HEAD)

cmd_init >/dev/null 2>&1
check "init creates database" test -f "$SYNCODE_DATA_DIR/syncode.db"

cmd_package_add work --gh-user tester --gh-token ghtok --gl-user tester --gl-token gltok --gl-host gitlab.com >/dev/null 2>&1
check "package added" test -n "$(db_one "SELECT id FROM packages WHERE name='work';")"

cmd_repo_add work --gh-url "$WORK/remotes/gh.git" --gl-url "$WORK/remotes/gl.git" >/dev/null 2>&1
check "repo added" test -n "$(db_one "SELECT id FROM repos LIMIT 1;")"

check_fail "package add rejects missing args" cmd_package_add broken

token_is_encrypted() {
  local v
  v=$(db_one "SELECT gh_token FROM packages WHERE name='work';")
  [ -n "$v" ] && [ "$v" != "ghtok" ]
}
check "token stored encrypted" token_is_encrypted
check "token decrypts" bash -c '. "$0" >/dev/null 2>&1; ensure_dirs; ensure_run_tmp; load_package work; [ "$PKG_GH_TOKEN" = ghtok ] && [ "$PKG_GL_TOKEN" = gltok ]' "$ROOT/syncode.sh"

cmd_sync >/dev/null 2>&1
check "initial copy GitHub -> GitLab" test "$(git --git-dir="$WORK/remotes/gl.git" rev-parse refs/heads/main)" = "$C1"
check "ref recorded as equal" test "$(db_one "SELECT gh_sha FROM refs WHERE ref='refs/heads/main';")" = "$C1"

git -C "$WORK/src" push -q gh main
cmd_sync >/dev/null 2>&1
check "fast-forward GitHub -> GitLab" test "$(git --git-dir="$WORK/remotes/gl.git" rev-parse refs/heads/main)" = "$C2"

git -C "$WORK/src" checkout -q -b feat "$C2"
printf 'feat\n' > "$WORK/src/f.txt"
git -C "$WORK/src" add f.txt
git -C "$WORK/src" commit -qm "feat"
FEAT=$(git -C "$WORK/src" rev-parse HEAD)
git -C "$WORK/src" push -q gh feat
cmd_sync >/dev/null 2>&1
check "new GitHub branch mirrored to GitLab" test "$(git --git-dir="$WORK/remotes/gl.git" rev-parse refs/heads/feat)" = "$FEAT"

git -C "$WORK/src" checkout -q main
printf 'main-gl\n' > "$WORK/src/g.txt"
git -C "$WORK/src" add g.txt
git -C "$WORK/src" commit -qm "gl side"
GLSIDE=$(git -C "$WORK/src" rev-parse HEAD)
git -C "$WORK/src" push -q gl main
cmd_sync >/dev/null 2>&1
check "GitLab advance propagated to GitHub" test "$(git --git-dir="$WORK/remotes/gh.git" rev-parse refs/heads/main)" = "$GLSIDE"

git -C "$WORK/src" push -q gh "$GLSIDE:refs/heads/main" -f >/dev/null 2>&1
cmd_sync >/dev/null 2>&1

printf 'gh-div\n' > "$WORK/src/h.txt"
git -C "$WORK/src" checkout -q -B tmpmain "$GLSIDE"
git -C "$WORK/src" add h.txt
git -C "$WORK/src" commit -qm "gh div"
GHDIV=$(git -C "$WORK/src" rev-parse HEAD)
git -C "$WORK/src" push -q gh "$GHDIV:refs/heads/main" -f

printf 'gl-div\n' > "$WORK/src/i.txt"
git -C "$WORK/src" checkout -q -B tmpmain2 "$GLSIDE"
git -C "$WORK/src" add i.txt
git -C "$WORK/src" commit -qm "gl div"
GLDIV=$(git -C "$WORK/src" rev-parse HEAD)
git -C "$WORK/src" push -q gl "$GLDIV:refs/heads/main" -f

check_fail "diverged branch aborts sync" cmd_sync
check "diverged GitHub branch untouched" test "$(git --git-dir="$WORK/remotes/gh.git" rev-parse refs/heads/main)" = "$GHDIV"
check "diverged GitLab branch untouched" test "$(git --git-dir="$WORK/remotes/gl.git" rev-parse refs/heads/main)" = "$GLDIV"

git -C "$WORK/src" push -q gh "$GLDIV:refs/heads/main" -f
cmd_sync >/dev/null 2>&1
check "converged after manual force-align" test "$(git --git-dir="$WORK/remotes/gh.git" rev-parse refs/heads/main)" = "$(git --git-dir="$WORK/remotes/gl.git" rev-parse refs/heads/main)"
check "converged ref recorded" test "$(db_one "SELECT gh_sha FROM refs WHERE ref='refs/heads/main';")" = "$GLDIV"

git -C "$WORK/src" checkout -q -B delwork "$FEAT"
git -C "$WORK/src" push -q gh delwork:refs/heads/delme
cmd_sync >/dev/null 2>&1
check "branch prepared on both sides" test "$(git --git-dir="$WORK/remotes/gl.git" rev-parse refs/heads/delme)" = "$FEAT"

git -C "$WORK/src" push -q gh --delete delme
cmd_sync >/dev/null 2>&1
check "GitHub deletion propagated to GitLab" bash -c '! git --git-dir="$1" rev-parse --verify refs/heads/delme' _ "$WORK/remotes/gl.git"
check "deleted ref removed from database" test -z "$(db_one "SELECT ref FROM refs WHERE ref='refs/heads/delme';")"

git -C "$WORK/src" push -q gl delwork:refs/heads/gldel
cmd_sync >/dev/null 2>&1
check "branch on GitLab mirrored to GitHub" test "$(git --git-dir="$WORK/remotes/gh.git" rev-parse refs/heads/gldel)" = "$FEAT"
git -C "$WORK/src" push -q gl --delete gldel
cmd_sync >/dev/null 2>&1
check "GitLab deletion propagated to GitHub" bash -c '! git --git-dir="$1" rev-parse --verify refs/heads/gldel' _ "$WORK/remotes/gh.git"

git -C "$WORK/src" push -q gh delwork:refs/heads/keepme
cmd_sync >/dev/null 2>&1
git -C "$WORK/src" push -q gh --delete keepme
cmd_sync --no-delete >/dev/null 2>&1
check "--no-delete keeps GitLab branch" test "$(git --git-dir="$WORK/remotes/gl.git" rev-parse refs/heads/keepme)" = "$FEAT"
cmd_sync >/dev/null 2>&1
check "deletion applied on later sync" bash -c '! git --git-dir="$1" rev-parse --verify refs/heads/keepme' _ "$WORK/remotes/gl.git"

git -C "$WORK/src" checkout -q -B rebase "$C1"
git -C "$WORK/src" push -q gh rebase
cmd_sync >/dev/null 2>&1
git -C "$WORK/src" checkout -q -B rebase2 "$C2"
printf 'r\n' > "$WORK/src/r.txt"
git -C "$WORK/src" add r.txt
git -C "$WORK/src" commit -qm "r2"
R2=$(git -C "$WORK/src" rev-parse HEAD)
git -C "$WORK/src" push -q gh "$R2:refs/heads/rebase" -f
cmd_sync >/dev/null 2>&1
check "rebase branch advanced on both" test "$(git --git-dir="$WORK/remotes/gl.git" rev-parse refs/heads/rebase)" = "$R2"

git -C "$WORK/src" checkout -q -B rebase3 "$C1"
printf 'r3\n' > "$WORK/src/r3.txt"
git -C "$WORK/src" add r3.txt
git -C "$WORK/src" commit -qm "r3"
R3=$(git -C "$WORK/src" rev-parse HEAD)
git -C "$WORK/src" push -q gl "$R3:refs/heads/rebase" -f
check_fail "non-fast-forward requires --force" cmd_sync
check "non-fast-forward target untouched" test "$(git --git-dir="$WORK/remotes/gh.git" rev-parse refs/heads/rebase)" = "$R2"
cmd_sync --force >/dev/null 2>&1
check "forced rebase sync succeeds" test "$(git --git-dir="$WORK/remotes/gh.git" rev-parse refs/heads/rebase)" = "$R3"

git -C "$WORK/src" checkout -q -B main "$GLDIV"
printf 'tag\n' > "$WORK/src/t.txt"
git -C "$WORK/src" add t.txt
git -C "$WORK/src" commit -qm "tagged"
git -C "$WORK/src" tag -a v1 -m "release v1"
git -C "$WORK/src" notes add -m "note one" HEAD
git -C "$WORK/src" push -q gh main
git -C "$WORK/src" push -q gh v1
git -C "$WORK/src" push -q gh refs/notes/commits
cmd_sync >/dev/null 2>&1
check "annotated tag object mirrored" test "$(git --git-dir="$WORK/remotes/gl.git" rev-parse refs/tags/v1)" = "$(git --git-dir="$WORK/remotes/gh.git" rev-parse refs/tags/v1)"
check "notes mirrored" test "$(git --git-dir="$WORK/remotes/gl.git" rev-parse refs/notes/commits)" = "$(git --git-dir="$WORK/remotes/gh.git" rev-parse refs/notes/commits)"

git -C "$WORK/src" push -q gh delwork:refs/heads/dry
cmd_sync --dry-run >/dev/null 2>&1
check "dry-run does not push" bash -c '! git --git-dir="$1" rev-parse --verify refs/heads/dry' _ "$WORK/remotes/gl.git"
check "dry-run does not record ref" test -z "$(db_one "SELECT ref FROM refs WHERE ref='refs/heads/dry';")"
cmd_sync >/dev/null 2>&1
check "dry-run branch synced on later run" test "$(git --git-dir="$WORK/remotes/gl.git" rev-parse refs/heads/dry)" = "$FEAT"

git -C "$WORK/src" push -q gh delwork:refs/heads/mism
cmd_sync >/dev/null 2>&1
git -C "$WORK/src" checkout -q -B confl "$FEAT"
printf 'm\n' > "$WORK/src/m.txt"
git -C "$WORK/src" add m.txt
git -C "$WORK/src" commit -qm "mism advanced"
MISM=$(git -C "$WORK/src" rev-parse HEAD)
git -C "$WORK/src" push -q gh "$MISM:refs/heads/mism"
git -C "$WORK/src" push -q gl --delete mism
check_fail "changed-after-delete conflict is reported" cmd_sync
check "conflict leaves GitHub side untouched" test "$(git --git-dir="$WORK/remotes/gh.git" rev-parse refs/heads/mism)" = "$MISM"
check "conflict leaves GitLab side deleted" bash -c '! git --git-dir="$1" rev-parse --verify refs/heads/mism' _ "$WORK/remotes/gl.git"

check "status command succeeds" cmd_status
check "logs command succeeds" cmd_logs -n 5
check "package list succeeds" cmd_package_list
check "repo list succeeds" cmd_repo_list

cmd_package_add extra --gh-user tester --gh-token ghtok --gl-user tester --gl-token gltok --gl-host gitlab.com >/dev/null 2>&1
cmd_repo_add extra /unknown/place --gh-url "$WORK/remotes/gh.git" --gl-url "$WORK/remotes/gl.git" --no-create >/dev/null 2>&1
check "explicit urls override positional url" test -n "$(db_one "SELECT id FROM repos WHERE package_id=(SELECT id FROM packages WHERE name='extra');")"

check "repo remove succeeds" cmd_repo_remove 1
check "package remove succeeds" cmd_package_remove work

finish
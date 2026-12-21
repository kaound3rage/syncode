#!/usr/bin/env bash
set -o pipefail

SYNCODE_VERSION="1.0.0"
SYNCODE_CMD="${0##*/}"
SYNCODE_SRC_DIR=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)

DATA_DIR="${SYNCODE_DATA_DIR:-$SYNCODE_SRC_DIR/syncode-data}"
BIN_DIR="$DATA_DIR/bin"
MIRROR_DIR="$DATA_DIR/mirrors"
TMP_DIR="$DATA_DIR/tmp"
LOG_DIR="$DATA_DIR/logs"
DB_PATH="$DATA_DIR/syncode.db"

TAB=$(printf '\t')
TMP_SEQ=0
TMP_FILES=""
RUN_TMP=""
LAST_TMP=""
PW_FILE=""
MASTER_PW=""
JQ=""
API_CODE=""
API_BODY=""
PKG_ID=""
PKG_GH_USER=""
PKG_GH_TOKEN=""
PKG_GL_HOST=""
PKG_GL_USER=""
PKG_GL_TOKEN=""
GH_ASKPASS=""
GL_ASKPASS=""

c_reset=""
c_red=""
c_green=""
c_yellow=""
c_blue=""
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  c_reset=$(printf '\033[0m')
  c_red=$(printf '\033[31m')
  c_green=$(printf '\033[32m')
  c_yellow=$(printf '\033[33m')
  c_blue=$(printf '\033[36m')
fi

say() {
  printf '%s\n' "$*"
}

info() {
  printf '%s==>%s %s\n' "$c_blue" "$c_reset" "$*"
}

ok() {
  printf '%s ok %s %s\n' "$c_green" "$c_reset" "$*"
}

warn() {
  printf '%swarn%s %s\n' "$c_yellow" "$c_reset" "$*" >&2
}

err() {
  printf '%sfail%s %s\n' "$c_red" "$c_reset" "$*" >&2
}

die() {
  err "$*"
  exit 1
}

have() {
  command -v "$1" >/dev/null 2>&1
}

os_name() {
  case "$(uname -s)" in
    Linux*) printf 'linux' ;;
    Darwin*) printf 'macos' ;;
    MINGW*|MSYS*|CYGWIN*) printf 'windows' ;;
    *) printf 'unknown' ;;
  esac
}

os_arch() {
  case "$(uname -m)" in
    x86_64|amd64) printf 'x64' ;;
    aarch64|arm64) printf 'arm64' ;;
    i386|i686) printf 'x86' ;;
    *) printf 'unknown' ;;
  esac
}

exe_suffix() {
  if [ "$(os_name)" = windows ]; then
    printf '.exe'
  fi
}

now_ts() {
  date -u +%Y-%m-%dT%H:%M:%SZ
}

new_tmp() {
  TMP_SEQ=$((TMP_SEQ + 1))
  LAST_TMP="$RUN_TMP/.t.$TMP_SEQ"
  ( umask 077; : > "$LAST_TMP" ) 2>/dev/null || die "cannot create temp file in $RUN_TMP"
  TMP_FILES="$TMP_FILES $LAST_TMP"
}

cleanup() {
  if [ -n "$RUN_TMP" ] && [ -d "$RUN_TMP" ]; then
    rm -rf "$RUN_TMP" 2>/dev/null
  fi
  if [ -n "$TMP_FILES" ]; then
    for _tf in $TMP_FILES; do
      rm -f "$_tf" 2>/dev/null
    done
  fi
}

trap cleanup EXIT

ensure_dirs() {
  mkdir -p "$DATA_DIR" "$BIN_DIR" "$MIRROR_DIR" "$TMP_DIR" "$LOG_DIR" 2>/dev/null || die "cannot create $DATA_DIR"
  chmod 700 "$DATA_DIR" "$TMP_DIR" 2>/dev/null || true
}

ensure_run_tmp() {
  if [ -z "$RUN_TMP" ]; then
    RUN_TMP="$TMP_DIR/run.$$"
  fi
  if [ ! -d "$RUN_TMP" ]; then
    ( umask 077; mkdir -p "$RUN_TMP" ) 2>/dev/null || die "cannot create temp dir $RUN_TMP"
  fi
}

boot() {
  ensure_dirs
  ensure_run_tmp
  require_db
}

sqlite_bin() {
  if have sqlite3; then
    command -v sqlite3
    return 0
  fi
  local b="$BIN_DIR/sqlite3$(exe_suffix)"
  if [ -x "$b" ]; then
    printf '%s\n' "$b"
    return 0
  fi
  return 1
}

require_db() {
  if [ ! -f "$DB_PATH" ]; then
    die "not initialized: run '$SYNCODE_CMD init' first"
  fi
  if ! sqlite_bin >/dev/null 2>&1; then
    die "sqlite3 not available: run '$SYNCODE_CMD doctor'"
  fi
}

sqlq() {
  printf '%s' "$1" | sed "s/'/''/g"
}

db_exec() {
  local bin
  bin=$(sqlite_bin) || die "sqlite3 not available: run '$SYNCODE_CMD doctor'"
  "$bin" -batch -cmd ".timeout 5000" "$DB_PATH" "$1" >/dev/null
}

db_exec_file() {
  local bin
  bin=$(sqlite_bin) || die "sqlite3 not available: run '$SYNCODE_CMD doctor'"
  "$bin" -batch -cmd ".timeout 5000" "$DB_PATH" < "$1" >/dev/null
}

db_query() {
  local bin
  bin=$(sqlite_bin) || die "sqlite3 not available: run '$SYNCODE_CMD doctor'"
  "$bin" -batch -noheader -separator '|' -cmd ".timeout 5000" "$DB_PATH" "$1"
}

db_one() {
  local v
  v=$(db_query "$1") || return 1
  printf '%s' "${v%%$'\n'*}"
}

logmsg() {
  local level="$1"
  shift
  local msg="$*"
  local ts
  ts=$(now_ts)
  if [ -f "$DB_PATH" ] && sqlite_bin >/dev/null 2>&1; then
    db_exec "INSERT INTO logs(ts,level,message) VALUES('$(sqlq "$ts")','$(sqlq "$level")','$(sqlq "$msg")');" 2>/dev/null || true
  fi
  if [ -d "$LOG_DIR" ]; then
    printf '%s %s %s\n' "$ts" "$level" "$msg" >> "$LOG_DIR/syncode.log" 2>/dev/null || true
  fi
}

db_init() {
  db_exec "
PRAGMA journal_mode=WAL;
CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL DEFAULT '');
CREATE TABLE IF NOT EXISTS packages(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  name TEXT NOT NULL UNIQUE,
  gh_user TEXT NOT NULL DEFAULT '',
  gh_token TEXT NOT NULL DEFAULT '',
  gl_host TEXT NOT NULL DEFAULT 'gitlab.com',
  gl_user TEXT NOT NULL DEFAULT '',
  gl_token TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL DEFAULT ''
);
CREATE TABLE IF NOT EXISTS repos(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  package_id INTEGER NOT NULL,
  gh_url TEXT NOT NULL,
  gl_url TEXT NOT NULL,
  gh_path TEXT NOT NULL DEFAULT '',
  gl_path TEXT NOT NULL DEFAULT '',
  kind TEXT NOT NULL DEFAULT 'mirror',
  last_source TEXT NOT NULL DEFAULT 'gh',
  default_branch TEXT NOT NULL DEFAULT '',
  created_at TEXT NOT NULL DEFAULT '',
  last_sync TEXT NOT NULL DEFAULT '',
  UNIQUE(package_id, gh_url, gl_url, kind)
);
CREATE TABLE IF NOT EXISTS refs(
  repo_id INTEGER NOT NULL,
  ref TEXT NOT NULL,
  gh_sha TEXT NOT NULL DEFAULT '',
  gl_sha TEXT NOT NULL DEFAULT '',
  updated_at TEXT NOT NULL DEFAULT '',
  PRIMARY KEY(repo_id, ref)
);
CREATE TABLE IF NOT EXISTS logs(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  ts TEXT NOT NULL,
  level TEXT NOT NULL,
  message TEXT NOT NULL
);
"
}

load_master_pw() {
  if [ -n "$MASTER_PW" ]; then
    return 0
  fi
  if [ -n "${SYNCODE_MASTER_PASSWORD:-}" ]; then
    MASTER_PW="$SYNCODE_MASTER_PASSWORD"
    return 0
  fi
  if [ ! -t 0 ]; then
    die "master password required (set SYNCODE_MASTER_PASSWORD for non-interactive use)"
  fi
  printf 'Master password: ' >&2
  stty -echo 2>/dev/null
  IFS= read -r MASTER_PW || MASTER_PW=""
  stty echo 2>/dev/null
  printf '\n' >&2
  if [ -z "$MASTER_PW" ]; then
    die "master password cannot be empty"
  fi
}

ensure_pw_file() {
  if [ -n "$PW_FILE" ] && [ -f "$PW_FILE" ]; then
    return 0
  fi
  load_master_pw
  new_tmp
  PW_FILE="$LAST_TMP"
  ( umask 077; printf '%s' "$MASTER_PW" > "$PW_FILE" )
}

encrypt_str() {
  local out
  out=$(printf '%s' "$1" | openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt -base64 -A -pass "file:$PW_FILE" 2>/dev/null)
  if [ -z "$out" ]; then
    out=$(printf '%s' "$1" | openssl enc -aes-256-cbc -md sha256 -salt -base64 -A -pass "file:$PW_FILE" 2>/dev/null)
  fi
  if [ -z "$out" ]; then
    die "encryption failed; is openssl installed?"
  fi
  printf '%s' "$out"
}

decrypt_str() {
  if [ -z "$1" ]; then
    return 0
  fi
  local out
  out=$(printf '%s' "$1" | openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -base64 -A -pass "file:$PW_FILE" 2>/dev/null)
  if [ -z "$out" ]; then
    out=$(printf '%s' "$1" | openssl enc -d -aes-256-cbc -md sha256 -base64 -A -pass "file:$PW_FILE" 2>/dev/null)
  fi
  printf '%s' "$out"
}

need_jq() {
  if [ -n "$JQ" ]; then
    return 0
  fi
  JQ=$(jq_bin) || die "jq not available: run '$SYNCODE_CMD doctor'"
}

jq_bin() {
  if have jq; then
    command -v jq
    return 0
  fi
  local b="$BIN_DIR/jq$(exe_suffix)"
  if [ -x "$b" ]; then
    printf '%s\n' "$b"
    return 0
  fi
  return 1
}

sha256_file() {
  if have sha256sum; then
    sha256sum "$1" | cut -d' ' -f1
  elif have shasum; then
    shasum -a 256 "$1" | cut -d' ' -f1
  elif have openssl; then
    openssl dgst -sha256 "$1" | sed 's/.*= //'
  else
    return 1
  fi
}

sha3_file() {
  if have openssl && openssl dgst -sha3-256 /dev/null >/dev/null 2>&1; then
    openssl dgst -sha3-256 "$1" | sed 's/.*= //'
  elif have python3; then
    python3 -c 'import hashlib,sys
h=hashlib.sha3_256()
f=open(sys.argv[1],"rb")
while True:
 b=f.read(1048576)
 if not b: break
 h.update(b)
print(h.hexdigest())' "$1"
  else
    return 1
  fi
}

extract_zip() {
  local zip="$1"
  local dest="$2"
  if have unzip; then
    unzip -o -q "$zip" -d "$dest" || return 1
  elif have python3; then
    python3 -c 'import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$zip" "$dest" || return 1
  else
    return 1
  fi
}

install_sqlite() {
  if sqlite_bin >/dev/null 2>&1; then
    return 0
  fi
  ensure_dirs
  ensure_run_tmp
  local sfx
  sfx=$(exe_suffix)
  local target="$BIN_DIR/sqlite3$sfx"
  if [ -x "$target" ]; then
    return 0
  fi
  local os arch prefix
  os=$(os_name)
  arch=$(os_arch)
  case "$os-$arch" in
    linux-x64) prefix=sqlite-tools-linux-x64 ;;
    macos-arm64) prefix=sqlite-tools-osx-arm64 ;;
    macos-x64) prefix=sqlite-tools-osx-x64 ;;
    windows-x64) prefix=sqlite-tools-win-x64 ;;
    windows-arm64) prefix=sqlite-tools-win-arm64 ;;
    *) prefix="" ;;
  esac
  if [ -z "$prefix" ]; then
    build_sqlite
    return $?
  fi
  info "installing sqlite3 ($os-$arch)"
  local page line rel hash
  page=$(curl -fsSL https://sqlite.org/download.html) || die "cannot reach sqlite.org"
  line=$(printf '%s\n' "$page" | grep -E "^PRODUCT,[^,]*,[0-9]{4}/${prefix}-[0-9]+[.]zip," | head -n 1)
  if [ -z "$line" ]; then
    build_sqlite
    return $?
  fi
  rel=$(printf '%s' "$line" | cut -d, -f3)
  hash=$(printf '%s' "$line" | cut -d, -f5)
  new_tmp
  local zip="$LAST_TMP"
  curl -fsSL --retry 3 --retry-delay 2 -o "$zip" "https://sqlite.org/$rel" || die "sqlite3 download failed"
  local got
  got=$(sha3_file "$zip")
  if [ "$got" != "$hash" ]; then
    die "sqlite3 checksum mismatch (got $got want $hash)"
  fi
  new_tmp
  local dir="$LAST_TMP"
  rm -f "$dir"
  mkdir -p "$dir" || die "cannot create temp dir"
  extract_zip "$zip" "$dir" || die "cannot extract sqlite3 archive"
  local found
  found=$(find "$dir" -type f -name "sqlite3$sfx" | head -n 1)
  if [ -z "$found" ]; then
    die "sqlite3 binary not found in archive"
  fi
  cp "$found" "$target" || die "cannot install sqlite3"
  chmod +x "$target" 2>/dev/null
  ok "sqlite3 installed at $target"
}

build_sqlite() {
  local cc=""
  if have cc; then
    cc=cc
  elif have gcc; then
    cc=gcc
  elif have clang; then
    cc=clang
  else
    die "no C compiler available to build sqlite3"
  fi
  info "building sqlite3 from source"
  local page line rel hash
  page=$(curl -fsSL https://sqlite.org/download.html) || die "cannot reach sqlite.org"
  line=$(printf '%s\n' "$page" | grep -E '^PRODUCT,[^,]*,[0-9]{4}/sqlite-amalgamation-[0-9]+[.]zip,' | head -n 1)
  if [ -z "$line" ]; then
    die "sqlite amalgamation not found on sqlite.org"
  fi
  rel=$(printf '%s' "$line" | cut -d, -f3)
  hash=$(printf '%s' "$line" | cut -d, -f5)
  new_tmp
  local zip="$LAST_TMP"
  curl -fsSL --retry 3 --retry-delay 2 -o "$zip" "https://sqlite.org/$rel" || die "sqlite source download failed"
  local got
  got=$(sha3_file "$zip")
  if [ "$got" != "$hash" ]; then
    die "sqlite source checksum mismatch (got $got want $hash)"
  fi
  new_tmp
  local dir="$LAST_TMP"
  rm -f "$dir"
  mkdir -p "$dir" || die "cannot create temp dir"
  extract_zip "$zip" "$dir" || die "cannot extract sqlite source"
  local src
  src=$(find "$dir" -type f -name sqlite3.c | head -n 1)
  if [ -z "$src" ]; then
    die "sqlite3.c not found in source archive"
  fi
  local target="$BIN_DIR/sqlite3$(exe_suffix)"
  if [ "$(os_name)" = macos ]; then
    "$cc" -O2 -o "$target" "$src" -lpthread -lm || die "sqlite3 build failed"
  else
    "$cc" -O2 -o "$target" "$src" -lpthread -ldl -lm || die "sqlite3 build failed"
  fi
  chmod +x "$target" 2>/dev/null
  ok "sqlite3 built at $target"
}

install_jq() {
  if jq_bin >/dev/null 2>&1; then
    return 0
  fi
  ensure_dirs
  ensure_run_tmp
  local target="$BIN_DIR/jq$(exe_suffix)"
  if [ -x "$target" ]; then
    return 0
  fi
  local asset
  case "$(os_name)-$(os_arch)" in
    linux-x64) asset=jq-linux-amd64 ;;
    linux-arm64) asset=jq-linux-arm64 ;;
    macos-x64) asset=jq-macos-amd64 ;;
    macos-arm64) asset=jq-macos-arm64 ;;
    windows-x64) asset=jq-windows-amd64.exe ;;
    windows-arm64) asset=jq-windows-arm64.exe ;;
    *) die "no prebuilt jq for $(os_name)-$(os_arch)" ;;
  esac
  info "installing jq ($asset)"
  local sums expected
  sums=$(curl -fsSL https://github.com/jqlang/jq/releases/latest/download/sha256sum.txt) || die "cannot fetch jq checksums"
  expected=$(printf '%s\n' "$sums" | grep " $asset\$" | cut -d' ' -f1)
  if [ -z "$expected" ]; then
    die "no checksum for $asset in jq release"
  fi
  new_tmp
  local tmp="$LAST_TMP"
  curl -fsSL --retry 3 --retry-delay 2 -o "$tmp" "https://github.com/jqlang/jq/releases/latest/download/$asset" || die "jq download failed"
  local got
  got=$(sha256_file "$tmp")
  if [ "$got" != "$expected" ]; then
    die "jq checksum mismatch (got $got want $expected)"
  fi
  mv "$tmp" "$target" 2>/dev/null || cp "$tmp" "$target" || die "cannot install jq"
  chmod +x "$target" 2>/dev/null
  ok "jq installed at $target"
}

cfg_esc() {
  printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

http_call() {
  local url="$1"
  local method="$2"
  local auth_header="$3"
  local body="$4"
  local cfg out code
  new_tmp
  cfg="$LAST_TMP"
  new_tmp
  out="$LAST_TMP"
  {
    printf 'url = "%s"\n' "$(cfg_esc "$url")"
    printf 'request = "%s"\n' "$(cfg_esc "$method")"
    printf 'header = "%s"\n' "$(cfg_esc "$auth_header")"
    printf 'header = "Accept: application/json"\n'
    printf 'header = "User-Agent: syncode-%s"\n' "$SYNCODE_VERSION"
    printf 'silent\nshow-error\n'
    printf 'connect-timeout = 15\n'
    printf 'max-time = 90\n'
    printf 'output = "%s"\n' "$(cfg_esc "$out")"
    if [ -n "$body" ]; then
      new_tmp
      local bf="$LAST_TMP"
      printf '%s' "$body" > "$bf"
      printf 'header = "Content-Type: application/json"\n'
      printf 'data = "@%s"\n' "$(cfg_esc "$bf")"
    fi
  } > "$cfg"
  code=$(curl --config "$cfg" -w '%{http_code}') || code="000"
  API_CODE="$code"
  API_BODY=$(cat "$out" 2>/dev/null)
}

gh_api() {
  local method="$1"
  local path="$2"
  local body="$3"
  local token="$4"
  http_call "https://api.github.com$path" "$method" "Authorization: Bearer $token" "$body"
}

gl_api() {
  local method="$1"
  local path="$2"
  local body="$3"
  local token="$4"
  local host="${5:-$PKG_GL_HOST}"
  http_call "https://$host/api/v4$path" "$method" "PRIVATE-TOKEN: $token" "$body"
}

urlencode() {
  need_jq
  printf '%s' "$1" | "$JQ" -sRr @uri
}

api_message() {
  if [ -n "$API_BODY" ] && [ -n "$JQ" ] && [ -x "$JQ" ]; then
    printf '%s' "$API_BODY" | "$JQ" -r '.message // .error // empty' 2>/dev/null
  fi
}

validate_gh() {
  local user="$1"
  local token="$2"
  need_jq
  gh_api GET "/user" "" "$token"
  if [ "$API_CODE" != 200 ]; then
    warn "GitHub authentication failed ($API_CODE): $(api_message)"
    return 1
  fi
  local login
  login=$(printf '%s' "$API_BODY" | "$JQ" -r '.login // ""')
  if [ -z "$login" ]; then
    warn "GitHub token did not return a login"
    return 1
  fi
  if [ -n "$user" ] && [ "$login" != "$user" ]; then
    warn "GitHub token belongs to '$login', not '$user'"
    return 1
  fi
  ok "GitHub authenticated as $login"
}

validate_gl() {
  local host="$1"
  local user="$2"
  local token="$3"
  need_jq
  gl_api GET "/user" "" "$token" "$host"
  if [ "$API_CODE" != 200 ]; then
    if [ "$API_CODE" = "401" ] || [ "$API_CODE" = "403" ]; then
      warn "GitLab authentication failed ($API_CODE): $(api_message)"
      return 1
    fi
    warn "GitLab API unreachable at https://$host ($API_CODE): $(api_message)"
    return 1
  fi
  local login
  login=$(printf '%s' "$API_BODY" | "$JQ" -r '.username // ""')
  if [ -z "$login" ]; then
    warn "GitLab token did not return a username"
    return 1
  fi
  if [ -n "$user" ] && [ "$login" != "$user" ]; then
    warn "GitLab token belongs to '$login', not '$user'"
    return 1
  fi
  ok "GitLab authenticated as $login on $host"
}

strip_git() {
  local u="$1"
  case "$u" in
    http://*|https://*)
      u="${u%/}"
      u="${u%.git}"
      printf '%s' "$u"
      ;;
    /*)
      u="${u%/}"
      u="${u%.git}"
      printf '%s' "$u"
      ;;
    *)
      die "unsupported URL (use https://): $u"
      ;;
  esac
}

host_of() {
  local u="$1"
  u="${u#*://}"
  u="${u%%/*}"
  u="${u##*@}"
  printf '%s' "$u"
}

path_of() {
  local u="$1"
  u="${u#*://}"
  u="${u#*/}"
  printf '%s' "$u"
}

owner_of() {
  printf '%s' "${1%%/*}"
}

base_of() {
  printf '%s' "${1##*/}"
}

gh_to_gl_path() {
  local p="$1"
  case "$p" in
    */*/*)
      local first="${p%%/*}"
      local rest="${p#*/}"
      printf '%s/%s' "$first" "$(printf '%s' "$rest" | tr '/' '-')"
      ;;
    *)
      printf '%s' "$p"
      ;;
  esac
}

load_package() {
  local name="$1"
  local row
  row=$(db_query "SELECT id, gh_user, gh_token, gl_host, gl_user, gl_token FROM packages WHERE name='$(sqlq "$name")';")
  if [ -z "$row" ]; then
    die "package not found: $name"
  fi
  ensure_pw_file
  PKG_ID=$(printf '%s' "$row" | cut -d'|' -f1)
  PKG_GH_USER=$(printf '%s' "$row" | cut -d'|' -f2)
  local enc_gh
  enc_gh=$(printf '%s' "$row" | cut -d'|' -f3)
  PKG_GL_HOST=$(printf '%s' "$row" | cut -d'|' -f4)
  PKG_GL_USER=$(printf '%s' "$row" | cut -d'|' -f5)
  local enc_gl
  enc_gl=$(printf '%s' "$row" | cut -d'|' -f6)
  PKG_GH_TOKEN=$(decrypt_str "$enc_gh")
  PKG_GL_TOKEN=$(decrypt_str "$enc_gl")
  if [ -n "$enc_gh" ] && [ -z "$PKG_GH_TOKEN" ]; then
    die "cannot decrypt GitHub token for package $name (wrong master password?)"
  fi
  if [ -n "$enc_gl" ] && [ -z "$PKG_GL_TOKEN" ]; then
    die "cannot decrypt GitLab token for package $name (wrong master password?)"
  fi
  if [ -z "$PKG_GL_HOST" ]; then
    PKG_GL_HOST="gitlab.com"
  fi
}

load_package_id() {
  local pid="$1"
  local row
  row=$(db_query "SELECT id, gh_user, gh_token, gl_host, gl_user, gl_token FROM packages WHERE id=$pid;")
  if [ -z "$row" ]; then
    die "package id $pid not found"
  fi
  ensure_pw_file
  PKG_ID=$(printf '%s' "$row" | cut -d'|' -f1)
  PKG_GH_USER=$(printf '%s' "$row" | cut -d'|' -f2)
  local enc_gh
  enc_gh=$(printf '%s' "$row" | cut -d'|' -f3)
  PKG_GL_HOST=$(printf '%s' "$row" | cut -d'|' -f4)
  PKG_GL_USER=$(printf '%s' "$row" | cut -d'|' -f5)
  local enc_gl
  enc_gl=$(printf '%s' "$row" | cut -d'|' -f6)
  PKG_GH_TOKEN=$(decrypt_str "$enc_gh")
  PKG_GL_TOKEN=$(decrypt_str "$enc_gl")
  if [ -n "$enc_gh" ] && [ -z "$PKG_GH_TOKEN" ]; then
    die "cannot decrypt GitHub token for package id $pid (wrong master password?)"
  fi
  if [ -n "$enc_gl" ] && [ -z "$PKG_GL_TOKEN" ]; then
    die "cannot decrypt GitLab token for package id $pid (wrong master password?)"
  fi
  if [ -z "$PKG_GL_HOST" ]; then
    PKG_GL_HOST="gitlab.com"
  fi
}

make_askpass() {
  local user="$1"
  local pass="$2"
  local uf pf af
  new_tmp
  uf="$LAST_TMP"
  printf '%s' "$user" > "$uf"
  new_tmp
  pf="$LAST_TMP"
  printf '%s' "$pass" > "$pf"
  new_tmp
  af="$LAST_TMP"
  {
    printf '#!/bin/sh\n'
    printf 'case "$1" in\n'
    printf '*Username*) cat "%s" ;;\n' "$uf"
    printf '*) cat "%s" ;;\n' "$pf"
    printf 'esac\n'
  } > "$af"
  chmod +x "$af" 2>/dev/null
  printf '%s' "$af"
}

set_remote() {
  local mirror="$1"
  local name="$2"
  local url="$3"
  if git --git-dir="$mirror" remote get-url "$name" >/dev/null 2>&1; then
    git --git-dir="$mirror" remote set-url "$name" "$url"
  else
    git --git-dir="$mirror" remote add "$name" "$url"
  fi
}

fetch_side() {
  local mirror="$1"
  local side="$2"
  local url="$3"
  git --git-dir="$mirror" fetch --prune --no-tags --force "$url" \
    "+refs/heads/*:refs/syncode/$side/heads/*" \
    "+refs/tags/*:refs/syncode/$side/tags/*" \
    "+refs/notes/*:refs/syncode/$side/notes/*" >/dev/null 2>&1
}

gh_ensure_repo() {
  local owner="$1"
  local name="$2"
  need_jq
  gh_api GET "/repos/$owner/$name" "" "$PKG_GH_TOKEN"
  case "$API_CODE" in
    200) return 0 ;;
    404) ;;
    401|403) die "GitHub auth/permission error ($API_CODE): $(api_message)" ;;
    *) die "GitHub API error $API_CODE for $owner/$name: $(api_message)" ;;
  esac
  local body
  body=$(printf '{"name":"%s","private":true,"auto_init":false}' "$name")
  gh_api GET "/orgs/$owner" "" "$PKG_GH_TOKEN"
  if [ "$API_CODE" = 200 ]; then
    gh_api POST "/orgs/$owner/repos" "$body" "$PKG_GH_TOKEN"
  else
    gh_api POST "/user/repos" "$body" "$PKG_GH_TOKEN"
  fi
  case "$API_CODE" in
    200|201) ok "created GitHub repo $owner/$name" ;;
    422) warn "GitHub repo $owner/$name already exists or cannot be created (422)" ;;
    *) die "cannot create GitHub repo $owner/$name ($API_CODE): $(api_message)" ;;
  esac
}

gl_ensure_repo() {
  local path="$1"
  local encoded
  encoded=$(urlencode "$path")
  gl_api GET "/projects/$encoded" "" "$PKG_GL_TOKEN"
  case "$API_CODE" in
    200) return 0 ;;
    404) ;;
    401|403) die "GitLab auth/permission error ($API_CODE): $(api_message)" ;;
    *) die "GitLab API error $API_CODE for $path: $(api_message)" ;;
  esac
  local ns="${path%/*}"
  local name="${path##*/}"
  local body
  if [ "$ns" = "$path" ]; then
    body=$(printf '{"name":"%s","path":"%s","visibility":"private"}' "$name" "$name")
  else
    gl_api GET "/groups/$(urlencode "$ns")" "" "$PKG_GL_TOKEN"
    if [ "$API_CODE" != 200 ]; then
      die "GitLab namespace not found: $ns ($API_CODE): $(api_message)"
    fi
    local gid
    gid=$(printf '%s' "$API_BODY" | "$JQ" -r '.id // empty')
    if [ -z "$gid" ]; then
      die "cannot resolve GitLab namespace id for $ns"
    fi
    body=$(printf '{"name":"%s","path":"%s","namespace_id":%s,"visibility":"private"}' "$name" "$name" "$gid")
  fi
  gl_api POST "/projects" "$body" "$PKG_GL_TOKEN"
  case "$API_CODE" in
    200|201) ok "created GitLab repo $path" ;;
    400|409) warn "GitLab repo $path already exists or cannot be created ($API_CODE): $(api_message)" ;;
    *) die "cannot create GitLab repo $path ($API_CODE): $(api_message)" ;;
  esac
}

gh_default_branch() {
  local path="$1"
  need_jq
  gh_api GET "/repos/$path" "" "$PKG_GH_TOKEN"
  if [ "$API_CODE" != 200 ]; then
    return 0
  fi
  printf '%s' "$API_BODY" | "$JQ" -r '.default_branch // ""'
}

gl_default_branch() {
  local path="$1"
  need_jq
  gl_api GET "/projects/$(urlencode "$path")" "" "$PKG_GL_TOKEN"
  if [ "$API_CODE" != 200 ]; then
    return 0
  fi
  printf '%s' "$API_BODY" | "$JQ" -r '.default_branch // ""'
}

cmd_init() {
  ensure_dirs
  ensure_run_tmp
  install_sqlite || die "sqlite3 unavailable"
  install_jq || die "jq unavailable"
  db_init
  db_exec "INSERT OR REPLACE INTO meta(key,value) VALUES('schema_version','1');"
  load_master_pw
  ensure_pw_file
  local probe enc dec
  probe="syncode-pbkdf2-probe"
  enc=$(encrypt_str "$probe")
  dec=$(decrypt_str "$enc")
  if [ "$dec" != "$probe" ]; then
    die "encryption self-test failed"
  fi
  ok "initialized $DATA_DIR"
  say "next: $SYNCODE_CMD package add <name> --gh-user U --gh-token T --gl-user U --gl-token T"
  logmsg INFO "initialized data dir"
}

cmd_doctor() {
  ensure_dirs
  ensure_run_tmp
  say "syncode $SYNCODE_VERSION"
  say "data dir: $DATA_DIR"
  say "platform: $(os_name)-$(os_arch)"
  local c
  for c in git curl openssl; do
    if have "$c"; then
      ok "$c found: $(command -v "$c")"
    else
      warn "$c is missing"
    fi
  done
  if have git; then
    say "git: $(git --version)"
  fi
  if have curl; then
    say "curl: $(curl --version | head -n 1)"
  fi
  if have openssl; then
    say "openssl: $(openssl version)"
  fi
  if install_sqlite; then
    ok "sqlite3: $("$(sqlite_bin)" --version)"
  else
    warn "sqlite3 unavailable"
  fi
  if install_jq; then
    ok "jq: $("$(jq_bin)" --version)"
  else
    warn "jq unavailable"
  fi
  if have unzip; then
    ok "unzip found"
  elif have python3; then
    ok "python3 found (zip extraction fallback)"
  else
    warn "neither unzip nor python3 found; install one for tool setup"
  fi
  if have git-lfs || git lfs version >/dev/null 2>&1; then
    ok "git-lfs found"
  else
    warn "git-lfs not found (LFS repositories will not sync their objects)"
  fi
  if [ -f "$DB_PATH" ]; then
    ok "database: $DB_PATH"
  else
    warn "database not initialized: run '$SYNCODE_CMD init'"
  fi
}

cmd_package_add() {
  local name=""
  local gh_user=""
  local gh_token=""
  local gl_user=""
  local gl_token=""
  local gl_host="gitlab.com"
  local skip_verify=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --gh-user) [ $# -ge 2 ] || die "--gh-user needs a value"; gh_user="$2"; shift 2 ;;
      --gh-token) [ $# -ge 2 ] || die "--gh-token needs a value"; gh_token="$2"; shift 2 ;;
      --gl-user) [ $# -ge 2 ] || die "--gl-user needs a value"; gl_user="$2"; shift 2 ;;
      --gl-token) [ $# -ge 2 ] || die "--gl-token needs a value"; gl_token="$2"; shift 2 ;;
      --gl-host) [ $# -ge 2 ] || die "--gl-host needs a value"; gl_host="$2"; shift 2 ;;
      --skip-verify) skip_verify=1; shift ;;
      -*) die "unknown option: $1" ;;
      *)
        if [ -z "$name" ]; then
          name="$1"
          shift
        else
          die "unexpected argument: $1"
        fi
        ;;
    esac
  done
  if [ -z "$name" ] || [ -z "$gh_token" ] || [ -z "$gl_token" ]; then
    die "usage: package add <name> --gh-user U --gh-token T --gl-user U --gl-token T [--gl-host H]"
  fi
  case "$name" in
    *[!A-Za-z0-9._-]*) die "package name may contain only letters, digits, dot, dash, underscore" ;;
  esac
  boot
  if [ "$skip_verify" = 0 ] && [ "${SYNCODE_TEST:-0}" != 1 ]; then
    ensure_pw_file
    validate_gh "$gh_user" "$gh_token" || die "GitHub validation failed; nothing saved"
    validate_gl "$gl_host" "$gl_user" "$gl_token" || die "GitLab validation failed; nothing saved"
  fi
  ensure_pw_file
  local enc_gh enc_gl exists ts
  enc_gh=$(encrypt_str "$gh_token")
  enc_gl=$(encrypt_str "$gl_token")
  exists=$(db_one "SELECT id FROM packages WHERE name='$(sqlq "$name")';")
  ts=$(now_ts)
  if [ -n "$exists" ]; then
    db_exec "UPDATE packages SET gh_user='$(sqlq "$gh_user")', gh_token='$(sqlq "$enc_gh")', gl_host='$(sqlq "$gl_host")', gl_user='$(sqlq "$gl_user")', gl_token='$(sqlq "$enc_gl")' WHERE id=$exists;"
    ok "updated package $name"
  else
    db_exec "INSERT INTO packages(name,gh_user,gh_token,gl_host,gl_user,gl_token,created_at) VALUES('$(sqlq "$name")','$(sqlq "$gh_user")','$(sqlq "$enc_gh")','$(sqlq "$gl_host")','$(sqlq "$gl_user")','$(sqlq "$enc_gl")','$ts');"
    ok "added package $name"
  fi
}

cmd_package_list() {
  boot
  local rows
  rows=$(db_query "SELECT p.id, p.name, p.gh_user, p.gl_host, p.gl_user, (SELECT COUNT(*) FROM repos WHERE package_id=p.id) FROM packages p ORDER BY p.id;")
  if [ -z "$rows" ]; then
    say "no packages"
    return 0
  fi
  printf '%-4s %-16s %-16s %-24s %-16s %s\n' ID NAME GITHUB_USER GITLAB_HOST GITLAB_USER REPOS
  local a b c d e f
  while IFS='|' read -r a b c d e f; do
    printf '%-4s %-16s %-16s %-24s %-16s %s\n' "$a" "$b" "$c" "$d" "$e" "$f"
  done <<EOF
$rows
EOF
}

cmd_package_test() {
  local name="${1:-}"
  if [ -z "$name" ]; then
    die "usage: package test <name>"
  fi
  boot
  load_package "$name"
  local rc=0
  validate_gh "$PKG_GH_USER" "$PKG_GH_TOKEN" || rc=1
  validate_gl "$PKG_GL_HOST" "$PKG_GL_USER" "$PKG_GL_TOKEN" || rc=1
  return $rc
}

cmd_package_remove() {
  local name="${1:-}"
  if [ -z "$name" ]; then
    die "usage: package remove <name>"
  fi
  boot
  local pid
  pid=$(db_one "SELECT id FROM packages WHERE name='$(sqlq "$name")';")
  if [ -z "$pid" ]; then
    die "package not found: $name"
  fi
  local ids
  ids=$(db_query "SELECT id FROM repos WHERE package_id=$pid;")
  local id
  for id in $ids; do
    rm -rf "$MIRROR_DIR/$id.git"
  done
  db_exec "DELETE FROM refs WHERE repo_id IN (SELECT id FROM repos WHERE package_id=$pid); DELETE FROM repos WHERE package_id=$pid; DELETE FROM packages WHERE id=$pid;"
  ok "removed package $name"
}

cmd_repo_add() {
  local pkg=""
  local url=""
  local source=""
  local kind="mirror"
  local gh_url_in=""
  local gl_url_in=""
  local dflt=""
  local no_create=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --source) [ $# -ge 2 ] || die "--source needs a value"; source="$2"; shift 2 ;;
      --kind) [ $# -ge 2 ] || die "--kind needs a value"; kind="$2"; shift 2 ;;
      --gh-url) [ $# -ge 2 ] || die "--gh-url needs a value"; gh_url_in="$2"; shift 2 ;;
      --gl-url) [ $# -ge 2 ] || die "--gl-url needs a value"; gl_url_in="$2"; shift 2 ;;
      --default-branch) [ $# -ge 2 ] || die "--default-branch needs a value"; dflt="$2"; shift 2 ;;
      --no-create) no_create=1; shift ;;
      -*) die "unknown option: $1" ;;
      *)
        if [ -z "$pkg" ]; then
          pkg="$1"
        elif [ -z "$url" ]; then
          url="$1"
        else
          die "unexpected argument: $1"
        fi
        shift
        ;;
    esac
  done
  if [ -z "$pkg" ]; then
    die "usage: repo add <package> <url> [--source gh|gl] [--kind mirror|wiki]"
  fi
  case "$kind" in
    mirror|wiki) ;;
    *) die "--kind must be mirror or wiki" ;;
  esac
  case "$source" in
    ""|gh|gl) ;;
    *) die "--source must be gh or gl" ;;
  esac
  boot
  load_package "$pkg"
  local gh_url=""
  local gl_url=""
  local gh_path=""
  local gl_path=""
  if [ -n "$url" ] && [ -z "$gh_url_in" ] && [ -z "$gl_url_in" ]; then
    url=$(strip_git "$url")
    local h
    h=$(host_of "$url")
    local p
    p=$(path_of "$url")
    if [ "$source" = gh ] || { [ -z "$source" ] && [ "$h" = "github.com" ]; }; then
      gh_url="$url"
      gh_path="$p"
      gl_path=$(gh_to_gl_path "$p")
      gl_url="https://$PKG_GL_HOST/$gl_path"
      source=gh
    elif [ "$source" = gl ] || { [ -z "$source" ] && [ "$h" = "$PKG_GL_HOST" ]; }; then
      gl_url="$url"
      gl_path="$p"
      gh_path="$p"
      gh_url="https://github.com/$p"
      source=gl
    else
      die "cannot determine provider for $url; pass --source gh|gl or --gh-url/--gl-url"
    fi
  fi
  if [ -n "$gh_url_in" ]; then
    gh_url=$(strip_git "$gh_url_in")
    case "$gh_url" in
      /*) gh_path="local/${gh_url##*/}" ;;
      *) gh_path=$(path_of "$gh_url") ;;
    esac
  fi
  if [ -n "$gl_url_in" ]; then
    gl_url=$(strip_git "$gl_url_in")
    case "$gl_url" in
      /*) gl_path="local/${gl_url##*/}" ;;
      *) gl_path=$(path_of "$gl_url") ;;
    esac
  fi
  if [ -z "$gh_url" ] || [ -z "$gl_url" ]; then
    die "need both GitHub and GitLab repository URLs"
  fi
  if [ -z "$gh_path" ]; then
    gh_path=$(path_of "$gh_url")
  fi
  if [ -z "$gl_path" ]; then
    gl_path=$(path_of "$gl_url")
  fi
  if [ -z "$source" ]; then
    source=gh
  fi
  local base_gh_path="$gh_path"
  local base_gl_path="$gl_path"
  case "$base_gh_path" in
    */*/*) die "GitHub repository path must be owner/repo: $base_gh_path" ;;
  esac
  if [ "$kind" = wiki ]; then
    gh_url="$gh_url.wiki"
    gl_url="$gl_url.wiki"
  fi
  if [ "$no_create" = 0 ] && [ "$kind" = mirror ] && [ "${SYNCODE_TEST:-0}" != 1 ]; then
    case "$gh_url" in
      http://*|https://*) gh_ensure_repo "$(owner_of "$base_gh_path")" "$(base_of "$base_gh_path")" || die "cannot ensure GitHub repo" ;;
    esac
    gl_ensure_repo "$base_gl_path" || die "cannot ensure GitLab repo"
    if [ -z "$dflt" ]; then
      case "$source" in
        gh) dflt=$(gh_default_branch "$base_gh_path") ;;
        gl) dflt=$(gl_default_branch "$base_gl_path") ;;
      esac
    fi
  fi
  local ts
  ts=$(now_ts)
  db_exec "INSERT OR IGNORE INTO repos(package_id,gh_url,gl_url,gh_path,gl_path,kind,last_source,default_branch,created_at) VALUES($PKG_ID,'$(sqlq "$gh_url")','$(sqlq "$gl_url")','$(sqlq "$base_gh_path")','$(sqlq "$base_gl_path")','$(sqlq "$kind")','$(sqlq "$source")','$(sqlq "$dflt")','$ts');"
  local rid
  rid=$(db_one "SELECT id FROM repos WHERE package_id=$PKG_ID AND gh_url='$(sqlq "$gh_url")' AND gl_url='$(sqlq "$gl_url")' AND kind='$(sqlq "$kind")';")
  if [ -n "$dflt" ]; then
    db_exec "UPDATE repos SET default_branch='$(sqlq "$dflt")' WHERE id=$rid;"
  fi
  if [ -z "$rid" ]; then
    die "failed to record repository"
  fi
  ok "repo #$rid $base_gh_path <-> $base_gl_path ($kind)"
  logmsg INFO "repo add #$rid $base_gh_path <-> $base_gl_path ($kind)"
}

cmd_repo_list() {
  boot
  local rows
  rows=$(db_query "SELECT r.id, p.name, r.kind, r.gh_path, r.gl_path, r.last_sync FROM repos r JOIN packages p ON p.id=r.package_id ORDER BY r.id;")
  if [ -z "$rows" ]; then
    say "no repos"
    return 0
  fi
  printf '%-4s %-16s %-7s %-32s %-32s %s\n' ID PACKAGE KIND GITHUB GITLAB LAST_SYNC
  local a b c d e f
  while IFS='|' read -r a b c d e f; do
    printf '%-4s %-16s %-7s %-32s %-32s %s\n' "$a" "$b" "$c" "$d" "$e" "$f"
  done <<EOF
$rows
EOF
}

cmd_repo_remove() {
  local id="${1:-}"
  case "$id" in
    ''|*[!0-9]*) die "usage: repo remove <id>" ;;
  esac
  boot
  local ex
  ex=$(db_one "SELECT id FROM repos WHERE id=$id;")
  if [ -z "$ex" ]; then
    die "repo not found: $id"
  fi
  rm -rf "$MIRROR_DIR/$id.git"
  db_exec "DELETE FROM refs WHERE repo_id=$id; DELETE FROM repos WHERE id=$id;"
  ok "removed repo #$id"
}

confirm() {
  if [ "${SYNCODE_ASSUME_YES:-0}" = 1 ]; then
    return 0
  fi
  if [ ! -t 0 ]; then
    return 1
  fi
  printf '%s [y/N] ' "$1" >&2
  local a
  IFS= read -r a || a=""
  case "$a" in
    y|Y|yes|YES) return 0 ;;
    *) return 1 ;;
  esac
}

local_src() {
  printf 'refs/syncode/%s/%s' "$1" "${2#refs/}"
}

build_table() {
  local mirror="$1"
  local ghf glf out
  new_tmp
  ghf="$LAST_TMP"
  new_tmp
  glf="$LAST_TMP"
  new_tmp
  out="$LAST_TMP"
  git --git-dir="$mirror" for-each-ref --format='%(refname) %(objectname)' refs/syncode/gh/ 2>/dev/null | sed 's#^refs/syncode/gh/#refs/#' > "$ghf"
  git --git-dir="$mirror" for-each-ref --format='%(refname) %(objectname)' refs/syncode/gl/ 2>/dev/null | sed 's#^refs/syncode/gl/#refs/#' > "$glf"
  awk 'FILENAME==ARGV[1]{a[$1]=$2;next}{b[$1]=$2}END{for(k in a) print k"\t"a[k]"\t"(k in b?b[k]:"-"); for(k in b) if(!(k in a)) print k"\t-\t"b[k]}' "$ghf" "$glf" | sort > "$out"
  LAST_TABLE="$out"
}

push_one() {
  local mirror="$1"
  local from="$2"
  local to="$3"
  local key="$4"
  local expect="$5"
  local force="$6"
  local src
  src=$(local_src "$from" "$key")
  if [ "$force" = 1 ]; then
    local lease
    if [ "$expect" = "-" ]; then
      lease="--force-with-lease=$key:"
    else
      lease="--force-with-lease=$key:$expect"
    fi
    git --git-dir="$mirror" push "$lease" "$to" "$src:$key" >/dev/null 2>&1
  else
    git --git-dir="$mirror" push "$to" "$src:$key" >/dev/null 2>&1
  fi
}

delete_one() {
  local mirror="$1"
  local to="$2"
  local key="$3"
  local expect="$4"
  git --git-dir="$mirror" push "--force-with-lease=$key:$expect" "$to" ":$key" >/dev/null 2>&1
}

lfs_available() {
  git lfs version >/dev/null 2>&1
}

lfs_transfer() {
  local mirror="$1"
  local remote="$2"
  if ! lfs_available; then
    return 0
  fi
  git --git-dir="$mirror" lfs fetch --all "$remote" >/dev/null 2>&1 || warn "git-lfs fetch failed ($remote)"
  git --git-dir="$mirror" lfs push --all "$remote" >/dev/null 2>&1 || warn "git-lfs push failed ($remote)"
}

large_blobs() {
  local mirror="$1"
  local ghrefs glrefs
  ghrefs=$(git --git-dir="$mirror" for-each-ref --format='%(refname)' refs/syncode/gh/ 2>/dev/null)
  glrefs=$(git --git-dir="$mirror" for-each-ref --format='%(refname)' refs/syncode/gl/ 2>/dev/null)
  if [ -z "$glrefs" ]; then
    return 0
  fi
  if [ -n "$ghrefs" ]; then
    git --git-dir="$mirror" rev-list --objects $glrefs --not $ghrefs 2>/dev/null \
      | awk '{print $1}' \
      | git --git-dir="$mirror" cat-file --batch-check='%(objectname) %(objecttype) %(objectsize)' 2>/dev/null \
      | awk '$2=="blob" && $3>=104857600 {print $1, $3}'
  else
    git --git-dir="$mirror" rev-list --objects $glrefs 2>/dev/null \
      | awk '{print $1}' \
      | git --git-dir="$mirror" cat-file --batch-check='%(objectname) %(objecttype) %(objectsize)' 2>/dev/null \
      | awk '$2=="blob" && $3>=104857600 {print $1, $3}'
  fi
}

apply_default_branch() {
  local id="$1"
  local gh_path="$2"
  local gl_path="$3"
  local dflt="$4"
  need_jq
  if [ -z "$dflt" ]; then
    gh_api GET "/repos/$gh_path" "" "$PKG_GH_TOKEN"
    if [ "$API_CODE" = 200 ]; then
      dflt=$(printf '%s' "$API_BODY" | "$JQ" -r '.default_branch // ""')
    fi
  fi
  if [ -z "$dflt" ]; then
    return 0
  fi
  local cur body
  gh_api GET "/repos/$gh_path" "" "$PKG_GH_TOKEN"
  if [ "$API_CODE" = 200 ]; then
    cur=$(printf '%s' "$API_BODY" | "$JQ" -r '.default_branch // ""')
    if [ "$cur" != "$dflt" ]; then
      body=$(printf '{"default_branch":"%s"}' "$dflt")
      gh_api PATCH "/repos/$gh_path" "$body" "$PKG_GH_TOKEN"
      if [ "$API_CODE" = 200 ]; then
        ok "GitHub default branch -> $dflt"
      else
        warn "cannot set GitHub default branch ($API_CODE): $(api_message)"
      fi
    fi
  fi
  gl_api GET "/projects/$(urlencode "$gl_path")" "" "$PKG_GL_TOKEN"
  if [ "$API_CODE" = 200 ]; then
    cur=$(printf '%s' "$API_BODY" | "$JQ" -r '.default_branch // ""')
    if [ "$cur" != "$dflt" ]; then
      body=$(printf '{"default_branch":"%s"}' "$dflt")
      gl_api PUT "/projects/$(urlencode "$gl_path")" "$body" "$PKG_GL_TOKEN"
      if [ "$API_CODE" = 200 ]; then
        ok "GitLab default branch -> $dflt"
      else
        warn "cannot set GitLab default branch ($API_CODE): $(api_message)"
      fi
    fi
  fi
  db_exec "UPDATE repos SET default_branch='$(sqlq "$dflt")' WHERE id=$id;"
}

sync_one() {
  local id="$1"
  local dry="$2"
  local force="$3"
  local no_delete="$4"
  local row
  row=$(db_query "SELECT package_id, gh_url, gl_url, gh_path, gl_path, kind, default_branch FROM repos WHERE id=$id;")
  if [ -z "$row" ]; then
    warn "repo #$id not found"
    return 1
  fi
  local pkg_id gh_url gl_url gh_path gl_path kind dflt
  pkg_id=$(printf '%s' "$row" | cut -d'|' -f1)
  gh_url=$(printf '%s' "$row" | cut -d'|' -f2)
  gl_url=$(printf '%s' "$row" | cut -d'|' -f3)
  gh_path=$(printf '%s' "$row" | cut -d'|' -f4)
  gl_path=$(printf '%s' "$row" | cut -d'|' -f5)
  kind=$(printf '%s' "$row" | cut -d'|' -f6)
  dflt=$(printf '%s' "$row" | cut -d'|' -f7)
  load_package_id "$pkg_id"
  local mirror="$MIRROR_DIR/$id.git"
  if [ ! -d "$mirror" ]; then
    git init --bare -q "$mirror" || { warn "cannot create mirror for repo #$id"; return 1; }
  fi
  set_remote "$mirror" gh "$gh_url"
  set_remote "$mirror" gl "$gl_url"
  GH_ASKPASS=$(make_askpass "$PKG_GH_USER" "$PKG_GH_TOKEN")
  GL_ASKPASS=$(make_askpass "$PKG_GL_USER" "$PKG_GL_TOKEN")
  export GIT_TERMINAL_PROMPT=0
  info "repo #$id $gh_path <-> $gl_path ($kind)"
  if [ "$kind" = mirror ] && [ "${SYNCODE_TEST:-0}" != 1 ]; then
    case "$gh_url" in
      http://*|https://*)
        if ! ( gh_ensure_repo "$(owner_of "$gh_path")" "$(base_of "$gh_path")" ) >/dev/null 2>&1; then
          warn "GitHub repo $gh_path not accessible; skipping repo #$id"
          return 1
        fi
        ;;
    esac
    if ! ( gl_ensure_repo "$gl_path" ) >/dev/null 2>&1; then
      warn "GitLab repo $gl_path not accessible; skipping repo #$id"
      return 1
    fi
  fi
  export GIT_ASKPASS="$GH_ASKPASS"
  if ! fetch_side "$mirror" gh "$gh_url"; then
    warn "cannot fetch GitHub $gh_path; skipping repo #$id"
    return 1
  fi
  export GIT_ASKPASS="$GL_ASKPASS"
  if ! fetch_side "$mirror" gl "$gl_url"; then
    warn "cannot fetch GitLab $gl_path; skipping repo #$id"
    return 1
  fi
  build_table "$mirror"
  local table="$LAST_TABLE"
  local plans
  new_tmp
  plans="$LAST_TMP"
  : > "$plans"
  local key gh gl last last_gh last_gl action
  while IFS="$TAB" read -r key gh gl; do
    [ -n "$key" ] || continue
    last=$(db_query "SELECT gh_sha, gl_sha FROM refs WHERE repo_id=$id AND ref='$(sqlq "$key")';")
    if [ -n "$last" ]; then
      last_gh=$(printf '%s' "$last" | cut -d'|' -f1)
      last_gl=$(printf '%s' "$last" | cut -d'|' -f2)
    else
      last_gh=""
      last_gl=""
    fi
    if [ "$gh" != "-" ] && [ "$gl" != "-" ]; then
      if [ "$gh" = "$gl" ]; then
        action=noop
      elif [ -n "$last_gh" ] && [ "$gh" = "$last_gh" ] && [ "$gl" != "$last_gl" ]; then
        action=push_gl_to_gh
      elif [ -n "$last_gl" ] && [ "$gl" = "$last_gl" ] && [ "$gh" != "$last_gh" ]; then
        action=push_gh_to_gl
      else
        action=diverged
      fi
    elif [ "$gh" != "-" ]; then
      if [ -n "$last_gl" ] && [ "$gh" = "$last_gh" ]; then
        action=del_gh
      elif [ -n "$last_gl" ] && [ "$gh" != "$last_gh" ]; then
        action=conflict
      else
        action=push_gh_to_gl
      fi
    else
      if [ -n "$last_gh" ] && [ "$gl" = "$last_gl" ]; then
        action=del_gl
      elif [ -n "$last_gh" ] && [ "$gl" != "$last_gl" ]; then
        action=conflict
      else
        action=push_gl_to_gh
      fi
    fi
    printf '%s\t%s\t%s\t%s\n' "$action" "$key" "$gh" "$gl" >> "$plans"
  done < "$table"
  local n_push=0 n_del=0 n_div=0 n_conf=0 n_noop=0 n_block=0 n_skip=0 n_applied=0 n_failed=0 n_equal=0 n_differ=0
  while IFS="$TAB" read -r action key gh gl; do
    case "$action" in
      noop) n_noop=$((n_noop + 1)) ;;
      push_gh_to_gl) n_push=$((n_push + 1)); say "  plan GitHub -> GitLab  $key" ;;
      push_gl_to_gh) n_push=$((n_push + 1)); say "  plan GitLab -> GitHub  $key" ;;
      del_gl) n_del=$((n_del + 1)); say "  plan delete on GitLab  $key" ;;
      del_gh) n_del=$((n_del + 1)); say "  plan delete on GitHub  $key" ;;
      diverged) n_div=$((n_div + 1)); warn "  DIVERGED  $key" ;;
      conflict) n_conf=$((n_conf + 1)); warn "  CONFLICT (deleted one side, changed on other)  $key" ;;
    esac
  done < "$plans"
  if [ "$n_push" = 0 ] && [ "$n_del" = 0 ]; then
    say "  nothing to push ($n_noop refs equal)"
  else
    say "  summary: $n_push push(es), $n_del delete(s), $n_noop equal, $n_div diverged, $n_conf conflict"
  fi
  if [ "$dry" = 1 ]; then
    say "  dry-run: no changes applied"
    logmsg INFO "repo #$id dry-run: push=$n_push delete=$n_del"
    return 0
  fi
  local need_gh need_gl
  need_gl=$(awk -F"$TAB" '$1=="push_gh_to_gl" || $1=="del_gl" {c++} END {print c+0}' "$plans")
  need_gh=$(awk -F"$TAB" '$1=="push_gl_to_gh" || $1=="del_gh" {c++} END {print c+0}' "$plans")
  if [ "$need_gh" -gt 0 ]; then
    export GIT_ASKPASS="$GH_ASKPASS"
    lfs_transfer "$mirror" gh
    local big
    big=$(large_blobs "$mirror")
    if [ -n "$big" ]; then
      warn "GitHub rejects files >= 100MB; aborting pushes to GitHub for repo #$id"
      printf '%s\n' "$big" | while read -r sha size; do
        warn "  blob $sha ($size bytes)"
      done
      return 1
    fi
  fi
  if [ "$need_gl" -gt 0 ]; then
    export GIT_ASKPASS="$GL_ASKPASS"
    lfs_transfer "$mirror" gl
  fi
  while IFS="$TAB" read -r action key gh gl; do
    case "$action" in
      noop|diverged|conflict) continue ;;
      push_gh_to_gl)
        export GIT_ASKPASS="$GL_ASKPASS"
        if [ "$gl" != "-" ] && ! git --git-dir="$mirror" merge-base --is-ancestor "$gl" "$(local_src gh "$key")" 2>/dev/null; then
          if [ "$force" != 1 ]; then
            warn "  skipped non-fast-forward $key (GitHub -> GitLab); use --force"
            n_block=$((n_block + 1))
            continue
          fi
        fi
        if push_one "$mirror" gh gl "$key" "$gl" "$force"; then
          ok "pushed $key GitHub -> GitLab"
          n_applied=$((n_applied + 1))
        else
          warn "push failed: $key GitHub -> GitLab"
          n_failed=$((n_failed + 1))
        fi
        ;;
      push_gl_to_gh)
        export GIT_ASKPASS="$GH_ASKPASS"
        if [ "$gh" != "-" ] && ! git --git-dir="$mirror" merge-base --is-ancestor "$gh" "$(local_src gl "$key")" 2>/dev/null; then
          if [ "$force" != 1 ]; then
            warn "  skipped non-fast-forward $key (GitLab -> GitHub); use --force"
            n_block=$((n_block + 1))
            continue
          fi
        fi
        if push_one "$mirror" gl gh "$key" "$gh" "$force"; then
          ok "pushed $key GitLab -> GitHub"
          n_applied=$((n_applied + 1))
        else
          warn "push failed: $key GitLab -> GitHub"
          n_failed=$((n_failed + 1))
        fi
        ;;
      del_gl)
        if [ "$no_delete" = 1 ]; then
          say "  skipped delete $key on GitLab (--no-delete)"
          n_skip=$((n_skip + 1))
          continue
        fi
        if [ "$force" != 1 ] && ! confirm "delete $key on GitLab?"; then
          say "  skipped delete $key on GitLab"
          n_skip=$((n_skip + 1))
          continue
        fi
        export GIT_ASKPASS="$GL_ASKPASS"
        if delete_one "$mirror" gl "$key" "$gl"; then
          ok "deleted $key on GitLab"
          n_applied=$((n_applied + 1))
        else
          warn "delete failed: $key on GitLab"
          n_failed=$((n_failed + 1))
        fi
        ;;
      del_gh)
        if [ "$no_delete" = 1 ]; then
          say "  skipped delete $key on GitHub (--no-delete)"
          n_skip=$((n_skip + 1))
          continue
        fi
        if [ "$force" != 1 ] && ! confirm "delete $key on GitHub?"; then
          say "  skipped delete $key on GitHub"
          n_skip=$((n_skip + 1))
          continue
        fi
        export GIT_ASKPASS="$GH_ASKPASS"
        if delete_one "$mirror" gh "$key" "$gh"; then
          ok "deleted $key on GitHub"
          n_applied=$((n_applied + 1))
        else
          warn "delete failed: $key on GitHub"
          n_failed=$((n_failed + 1))
        fi
        ;;
    esac
  done < "$plans"
  local vtable="$table"
  if [ "$n_applied" -gt 0 ] || [ "$n_failed" -gt 0 ]; then
    export GIT_ASKPASS="$GH_ASKPASS"
    fetch_side "$mirror" gh "$gh_url" || warn "post-sync fetch failed for GitHub"
    export GIT_ASKPASS="$GL_ASKPASS"
    fetch_side "$mirror" gl "$gl_url" || warn "post-sync fetch failed for GitLab"
    build_table "$mirror"
    vtable="$LAST_TABLE"
  fi
  local ts sqlf
  ts=$(now_ts)
  new_tmp
  sqlf="$LAST_TMP"
  printf 'BEGIN;\n' > "$sqlf"
  new_tmp
  local presentf="$LAST_TMP"
  cut -f1 "$vtable" > "$presentf"
  local oldref
  while IFS= read -r oldref; do
    [ -n "$oldref" ] || continue
    if ! grep -Fqx -e "$oldref" "$presentf"; then
      printf "DELETE FROM refs WHERE repo_id=%s AND ref='%s';\n" "$id" "$(sqlq "$oldref")" >> "$sqlf"
    fi
  done <<EOF
$(db_query "SELECT ref FROM refs WHERE repo_id=$id;")
EOF
  while IFS="$TAB" read -r key gh gl; do
    [ -n "$key" ] || continue
    if [ "$gh" = "-" ] && [ "$gl" = "-" ]; then
      printf "DELETE FROM refs WHERE repo_id=%s AND ref='%s';\n" "$id" "$(sqlq "$key")" >> "$sqlf"
      continue
    fi
    if [ "$gh" != "-" ] && [ "$gl" != "-" ] && [ "$gh" = "$gl" ]; then
      say "  COCOK  $key"
      n_equal=$((n_equal + 1))
      printf "INSERT OR REPLACE INTO refs(repo_id,ref,gh_sha,gl_sha,updated_at) VALUES(%s,'%s','%s','%s','%s');\n" "$id" "$(sqlq "$key")" "$gh" "$gl" "$ts" >> "$sqlf"
    else
      say "  BEDA   $key"
      n_differ=$((n_differ + 1))
    fi
  done < "$vtable"
  printf 'COMMIT;\n' >> "$sqlf"
  db_exec_file "$sqlf"
  db_exec "UPDATE repos SET last_sync='$ts' WHERE id=$id;"
  if [ "$kind" = mirror ] && [ "${SYNCODE_TEST:-0}" != 1 ]; then
    apply_default_branch "$id" "$gh_path" "$gl_path" "$dflt"
  fi
  say "  repo #$id: applied=$n_applied failed=$n_failed skipped=$n_skip blocked=$n_block equal=$n_equal differ=$n_differ"
  logmsg INFO "repo #$id sync: applied=$n_applied failed=$n_failed skipped=$n_skip blocked=$n_block equal=$n_equal differ=$n_differ diverged=$n_div conflict=$n_conf"
  if [ "$n_failed" -gt 0 ] || [ "$n_div" -gt 0 ] || [ "$n_conf" -gt 0 ] || [ "$n_block" -gt 0 ]; then
    return 1
  fi
  return 0
}

cmd_sync() {
  local dry=0 force=0 no_delete=0 only_repo="" only_pkg=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --dry-run) dry=1; shift ;;
      --force) force=1; shift ;;
      --no-delete) no_delete=1; shift ;;
      --repo) [ $# -ge 2 ] || die "--repo needs an id"; only_repo="$2"; shift 2 ;;
      --package) [ $# -ge 2 ] || die "--package needs a name"; only_pkg="$2"; shift 2 ;;
      -*) die "unknown option: $1" ;;
      *) die "unexpected argument: $1" ;;
    esac
  done
  boot
  local ids
  if [ -n "$only_repo" ]; then
    case "$only_repo" in
      *[!0-9]*) die "--repo must be numeric" ;;
    esac
    ids="$only_repo"
  elif [ -n "$only_pkg" ]; then
    ids=$(db_query "SELECT r.id FROM repos r JOIN packages p ON p.id=r.package_id WHERE p.name='$(sqlq "$only_pkg")' ORDER BY r.id;")
  else
    ids=$(db_query "SELECT id FROM repos ORDER BY id;")
  fi
  if [ -z "$ids" ]; then
    warn "no matching repositories"
    return 0
  fi
  ensure_pw_file
  local rc=0 id
  for id in $ids; do
    if ! sync_one "$id" "$dry" "$force" "$no_delete"; then
      rc=1
    fi
  done
  if [ "$rc" = 0 ]; then
    ok "sync complete"
  else
    warn "sync finished with problems"
  fi
  return $rc
}

cmd_status() {
  boot
  say "data dir: $DATA_DIR"
  local pkgs repos
  pkgs=$(db_one "SELECT COUNT(*) FROM packages;")
  repos=$(db_one "SELECT COUNT(*) FROM repos;")
  say "packages: $pkgs  repos: $repos"
  local rows
  rows=$(db_query "SELECT r.id, p.name, r.kind, r.gh_path, r.gl_path, r.last_sync, COALESCE((SELECT COUNT(*) FROM refs WHERE repo_id=r.id),0) FROM repos r JOIN packages p ON p.id=r.package_id ORDER BY r.id;")
  if [ -z "$rows" ]; then
    say "no repos configured"
    return 0
  fi
  printf '%-4s %-16s %-7s %-30s %-30s %-20s %s\n' ID PACKAGE KIND GITHUB GITLAB LAST_SYNC REFS
  local a b c d e f g
  while IFS='|' read -r a b c d e f g; do
    printf '%-4s %-16s %-7s %-30s %-30s %-20s %s\n' "$a" "$b" "$c" "$d" "$e" "$f" "$g"
  done <<EOF
$rows
EOF
}

cmd_logs() {
  local n=20
  while [ $# -gt 0 ]; do
    case "$1" in
      -n|--lines) [ $# -ge 2 ] || die "-n needs a number"; n="$2"; shift 2 ;;
      *) die "usage: logs [-n N]" ;;
    esac
  done
  case "$n" in
    ''|*[!0-9]*) die "-n must be numeric" ;;
  esac
  boot
  local rows
  rows=$(db_query "SELECT ts, level, message FROM logs ORDER BY id DESC LIMIT $n;")
  if [ -z "$rows" ]; then
    say "no logs"
    return 0
  fi
  printf '%s\n' "$rows" | awk -F'|' '{printf "%s %-5s %s\n", $1, $2, $3}'
}

usage() {
  say "syncode $SYNCODE_VERSION - bidirectional GitHub <-> GitLab repository sync"
  say ""
  say "Usage:"
  say "  $SYNCODE_CMD init"
  say "  $SYNCODE_CMD doctor"
  say "  $SYNCODE_CMD package add <name> --gh-user U --gh-token T --gl-user U --gl-token T [--gl-host H] [--skip-verify]"
  say "  $SYNCODE_CMD package list"
  say "  $SYNCODE_CMD package test <name>"
  say "  $SYNCODE_CMD package remove <name>"
  say "  $SYNCODE_CMD repo add <package> <url> [--source gh|gl] [--kind mirror|wiki]"
  say "                            [--gh-url URL --gl-url URL] [--default-branch B] [--no-create]"
  say "  $SYNCODE_CMD repo list"
  say "  $SYNCODE_CMD repo remove <id>"
  say "  $SYNCODE_CMD sync [--dry-run] [--force] [--no-delete] [--repo ID] [--package NAME]"
  say "  $SYNCODE_CMD status"
  say "  $SYNCODE_CMD logs [-n N]"
  say ""
  say "Environment:"
  say "  SYNCODE_DATA_DIR           data directory (default: syncode-data next to script)"
  say "  SYNCODE_MASTER_PASSWORD    master password for token encryption (otherwise prompted)"
  say "  SYNCODE_ASSUME_YES=1       answer yes to deletion prompts"
  say "  NO_COLOR=1                 disable colored output"
}

main() {
  local cmd="${1:-help}"
  if [ $# -gt 0 ]; then
    shift
  fi
  case "$cmd" in
    init) cmd_init "$@" ;;
    doctor) cmd_doctor "$@" ;;
    package)
      local sub="${1:-list}"
      if [ $# -gt 0 ]; then
        shift
      fi
      case "$sub" in
        add) cmd_package_add "$@" ;;
        list|ls) cmd_package_list "$@" ;;
        test) cmd_package_test "$@" ;;
        remove|rm) cmd_package_remove "$@" ;;
        *) usage; die "unknown package subcommand: $sub" ;;
      esac
      ;;
    repo)
      local sub="${1:-list}"
      if [ $# -gt 0 ]; then
        shift
      fi
      case "$sub" in
        add) cmd_repo_add "$@" ;;
        list|ls) cmd_repo_list "$@" ;;
        remove|rm) cmd_repo_remove "$@" ;;
        *) usage; die "unknown repo subcommand: $sub" ;;
      esac
      ;;
    sync) cmd_sync "$@" ;;
    status) cmd_status "$@" ;;
    logs) cmd_logs "$@" ;;
    version|--version) say "syncode $SYNCODE_VERSION" ;;
    help|-h|--help) usage ;;
    *) usage; die "unknown command: $cmd" ;;
  esac
}

if [ "${SYNCODE_LIB:-0}" = 1 ]; then
  return 0 2>/dev/null || exit 0
fi

main "$@"

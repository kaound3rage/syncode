# syncode

Bidirectional repository sync between GitHub and GitLab, written as a single portable Bash script.

`syncode.sh` mirrors all branches, tags, and notes (`refs/notes/*`) between a GitHub repository and a GitLab repository in both directions. It keeps a per-ref record of the last synced SHA so it can tell which side changed, detects divergence instead of overwriting it, and verifies the result on both remotes after every push.

## Requirements

- Bash 3.2 or newer
- `git`, `curl`, `openssl`
- `unzip` or `python3` (to unpack downloaded tools)
- `sqlite3` and `jq` — downloaded automatically into `syncode-data/bin` if missing (verified by checksum)
- Optional: `git-lfs` for LFS-enabled repositories, a C compiler only on platforms without a prebuilt SQLite binary (for example Linux ARM64)

Supported platforms: Linux x64/arm64, macOS Intel/Apple Silicon, and Windows via Git Bash (x64 and arm64). Only `https://` remote URLs are supported (local bare repositories are accepted for testing).

## Quick start

```bash
chmod +x syncode.sh

./syncode.sh init
./syncode.sh doctor

./syncode.sh package add personal \
  --gh-user your-github-login --gh-token ghp_xxx \
  --gl-user your-gitlab-login --gl-token glpat-xxx \
  --gl-host gitlab.com

./syncode.sh repo add personal https://github.com/you/project

./syncode.sh sync --dry-run
./syncode.sh sync
./syncode.sh status
```

`repo add` with a GitHub URL maps `you/project` to `https://gitlab.com/you/project` on the package's GitLab host. Pass `--source gl` when the URL you give is the GitLab repository, or pass both `--gh-url` and `--gl-url` explicitly. For repositories with a path that does not match the default mapping, use `--gh-url`/`--gl-url`.

`package add` verifies both tokens against the GitHub and GitLab APIs and checks that the token user matches the supplied username. Credentials are stored encrypted with AES-256-CBC/PBKDF2 using a master password that is prompted for, or read from `SYNCODE_MASTER_PASSWORD`.

## Complete example

This walkthrough syncs `https://github.com/acme/app` with a new private GitLab project `acme/app` on `gitlab.com`.

### 1. Create the tokens

- GitHub: **Settings → Developer settings → Personal access tokens → Tokens (classic)**, create a token with the `repo` scope (or a fine-grained token with `Contents: Read and write`, `Administration: Read and write`, `Metadata: Read` on the repositories you want to sync). Copy the token (`ghp_...`).
- GitLab: **Preferences → Access tokens**, create a token with the `api` scope (or a project/group access token with `api`). Copy the token (`glpat-...`).

The values `U` and `T` in the command from the error case are placeholders. `package add` checks both tokens against the real APIs, so with `--gh-token T` it stops with:

```
warn GitHub authentication failed (401): Bad credentials
fail GitHub validation failed; nothing saved
```

Nothing is saved on failure; rerun the command with your real tokens and usernames.

### 2. Initialize and add the package

```bash
$ ./syncode.sh init
Master password:
==> installing sqlite3 (linux-x64)
 ok  sqlite3 installed at /home/kithly/syncode/syncode-data/bin/sqlite3
==> installing jq (jq-linux-amd64)
 ok  jq installed at /home/kithly/syncode/syncode-data/bin/jq
 ok  initialized /home/kithly/syncode/syncode-data
next: syncode.sh package add <name> --gh-user U --gh-token T --gl-user U --gl-token T

$ ./syncode.sh package add acme \
    --gh-user acme-bot --gh-token ghp_REAL_GITHUB_TOKEN \
    --gl-user acme-bot --gl-token glpat-REAL_GITLAB_TOKEN \
    --gl-host gitlab.com
Master password:
 ok  GitHub authenticated as acme-bot
 ok  GitLab authenticated as acme-bot on gitlab.com
 ok  added package acme
```

The master password is chosen on first use and encrypts the tokens in `syncode-data/syncode.db`. Enter the same password on every later command, or export `SYNCODE_MASTER_PASSWORD` for unattended runs.

### 3. Register the repository pair

```bash
$ ./syncode.sh repo add acme https://github.com/acme/app
Master password:
 ok  created GitLab repo acme/app
 ok  repo #1 acme/app <-> acme/app (mirror)
```

`repo add` checks that the GitHub repository exists (and creates it as private if it does not) and creates the GitLab project under the authenticated user or group when missing. Use `--no-create` to require that both repositories already exist. Use `--source gl` when the URL you pass is the GitLab side, or pass both sides explicitly:

```bash
$ ./syncode.sh repo add acme --gh-url https://github.com/acme/app --gl-url https://gitlab.com/team/sub/app
```

### 4. Preview, then sync

```bash
$ ./syncode.sh sync --dry-run
Master password:
==> repo #1 acme/app <-> acme/app (mirror)
  plan GitHub -> GitLab  refs/heads/main
  plan GitHub -> GitLab  refs/tags/v1.0.0
  summary: 2 push(es), 0 delete(s), 0 equal, 0 diverged, 0 conflict
  dry-run: no changes applied
 ok  sync complete

$ ./syncode.sh sync
Master password:
==> repo #1 acme/app <-> acme/app (mirror)
  plan GitHub -> GitLab  refs/heads/main
  plan GitHub -> GitLab  refs/tags/v1.0.0
  summary: 2 push(es), 0 delete(s), 0 equal, 0 diverged, 0 conflict
 ok  pushed refs/heads/main GitHub -> GitLab
 ok  pushed refs/tags/v1.0.0 GitHub -> GitLab
  COCOK  refs/heads/main
  COCOK  refs/tags/v1.0.0
  repo #1: applied=2 failed=0 skipped=0 blocked=0 equal=2 differ=0
 ok  sync complete
```

After the first sync, commits pushed to either side are copied to the other on the next `sync`:

```bash
# a commit pushed to GitLab is copied to GitHub
git push gitlab main
./syncode.sh sync

# a commit pushed to GitHub is copied to GitLab
git push github main
./syncode.sh sync
```

If both sides changed the same branch, sync refuses to guess:

```
warn   DIVERGED  refs/heads/main
  repo #1: applied=0 failed=0 skipped=0 blocked=0 equal=1 differ=1
warn sync finished with problems
```

Resolve it manually on one side and run `sync` again (or force-align the sides yourself and sync). A deleted branch is propagated to the other side after confirmation; `--no-delete` skips deletions and `--force` allows non-fast-forward updates and skips deletion prompts.

### 5. Inspect and maintain

```bash
$ ./syncode.sh status
data dir: /home/kithly/syncode/syncode-data
packages: 1  repos: 1
ID   PACKAGE          KIND    GITHUB                           GITLAB                           LAST_SYNC            REFS
1    acme             mirror  acme/app                         acme/app                         2026-12-21T06:40:12Z 2

$ ./syncode.sh logs -n 5
2026-12-21T06:40:12Z INFO  repo #1 sync: applied=2 failed=0 skipped=0 blocked=0 equal=2 differ=0 diverged=0 conflict=0
2026-12-21T06:40:10Z INFO  repo add #1 acme/app <-> acme/app (mirror)
2026-12-21T06:40:08Z INFO  initialized data dir

$ ./syncode.sh package test acme
 ok  GitHub authenticated as acme-bot
 ok  GitLab authenticated as acme-bot on gitlab.com

$ ./syncode.sh repo list
$ ./syncode.sh repo remove 1
$ ./syncode.sh package remove acme
```

### 6. Unattended sync

```cron
*/15 * * * * SYNCODE_MASTER_PASSWORD='your-master-password' /home/kithly/syncode/syncode.sh sync --no-delete >> /var/log/syncode.log 2>&1
```

For a self-hosted GitLab, pass `--gl-host gitlab.example.com` to `package add`. For wiki repositories, enable the wiki and create a first page on both sides first, then:

```bash
$ ./syncode.sh repo add acme https://github.com/acme/app --kind wiki
```

## Commands

```
syncode.sh init
syncode.sh doctor
syncode.sh package add <name> --gh-user U --gh-token T --gl-user U --gl-token T [--gl-host H] [--skip-verify]
syncode.sh package list
syncode.sh package test <name>
syncode.sh package remove <name>
syncode.sh repo add <package> <url> [--source gh|gl] [--kind mirror|wiki]
                          [--gh-url URL] [--gl-url URL] [--default-branch B] [--no-create]
syncode.sh repo list
syncode.sh repo remove <id>
syncode.sh sync [--dry-run] [--force] [--no-delete] [--repo ID] [--package NAME]
syncode.sh status
syncode.sh logs [-n N]
```

- `init` creates the data directory, installs `sqlite3`/`jq` if needed, creates the database, and runs an encryption self-test.
- `doctor` reports platform and tools, downloads missing `sqlite3`/`jq`, and checks for `git-lfs` and the database.
- `package add` validates tokens (unless `SYNCODE_TEST=1` or `--skip-verify`) and stores them encrypted. Adding an existing name updates its credentials.
- `repo add` records a repository pair. For `mirror` repositories it creates the missing repositories as private through the API (disable with `--no-create`). `wiki` pairs are not created automatically.
- `sync` runs the sync for all repositories, or for `--repo ID` / `--package NAME`.
- `status` shows packages, repositories, last sync time, and tracked ref counts.
- `logs` shows recent sync log entries from the database.

## How sync works

1. Both remotes are fetched into a bare mirror per repository (`syncode-data/mirrors/<id>.git`) under reserved namespaces `refs/syncode/gh/*` and `refs/syncode/gl/*`.
2. For each branch, tag, and notes ref, GitHub and GitLab SHAs are compared with the last synced SHAs stored in `refs`.
3. Changes are propagated:
   - exists on one side only: pushed to the other side (new ref);
   - both sides differ, but only one side moved since the last sync: that side is pushed to the other;
   - only one side exists and the other side had it at the last sync, unchanged: the deletion is propagated;
   - both sides moved since the last sync (or differ with no sync history): reported as `DIVERGED` and skipped without touching either side;
   - deleted on one side while also changed on the other: reported as `CONFLICT` and skipped.
4. Tags are copied as tag objects (annotated tags are preserved). Notes refs are copied too.
5. After pushing, both remotes are fetched again and every ref is checked: `COCOK` means both sides point to the same object; `BEDA` means they do not. Only verified-equal refs are recorded in the database; refs that are no longer present are removed from it.
6. Default branches are aligned to the default branch of the source side (recorded at `repo add`) through the GitHub/GitLab APIs when it differs.

### Safety rules

- A push that is not a fast-forward is skipped unless `--force` is used. With `--force`, pushes use `--force-with-lease` pinned to the SHA seen during this run.
- Deleting a ref on the other side asks for confirmation in an interactive terminal. `--no-delete` disables deletions; `SYNCODE_ASSUME_YES=1` answers yes (useful for cron).
- Diverged and conflicting refs are never resolved automatically, even with `--force`.
- `--dry-run` prints the plan and performs no pushes, deletions, or database updates.
- A fetch failure on either side skips the repository entirely rather than treating the failed side as empty.
- Before pushing to GitHub, blobs of 100 MB or more in the objects being transferred are detected and the GitHub push for that repository is aborted, because GitHub rejects such files.
- When `git-lfs` is installed, LFS objects are fetched and pushed for repositories that receive updates.

## Tokens and permissions

GitHub:

- Classic token: `repo` scope.
- Fine-grained token: repository access to the target repositories with `Contents: Read and write`, `Administration: Read and write` (needed to create repositories and change the default branch), and `Metadata: Read`. Creating repositories under an organization may also require organization permission to create repositories.

GitLab:

- Personal, group, or project access token with the `api` scope (needs `read_repository` and `write_repository`, plus permission to create projects, or create the projects manually and use `--no-create`).
- Self-hosted GitLab: pass `--gl-host gitlab.example.com` (include a port if non-standard). Only HTTPS is supported.

Not synced: issues, pull/merge requests, releases, packages, CI/CD variables, and other metadata; for `--kind wiki` pairs only the wiki git repository is mirrored. Wiki repositories (`--kind wiki`) can be paired, but the wiki repositories must already exist on both sides (enable the wiki in the UI and create a first page); they are not created automatically.

## Security

- Tokens are encrypted in the SQLite database with `openssl enc -aes-256-cbc -pbkdf2` (falling back to `-md sha256` on old OpenSSL) using a master password. The password is never passed on a command line; it is written only to a mode-600 file inside the mode-700 per-run temporary directory while `openssl` runs, and removed on exit.
- API tokens are passed to `curl` through a `--config` file inside the mode-700 per-run temporary directory (mode-600 file, removed on exit), not as command-line arguments.
- Git authentication uses a temporary `GIT_ASKPASS` helper reading from mode-600 files inside a mode-700 per-run directory under `syncode-data/tmp`, which is removed on exit.
- `syncode-data` is created mode 700. The master password protects tokens at rest, but anyone who can read the data directory and knows the password can decrypt them.
- `SYNCODE_MASTER_PASSWORD` is convenient for cron but visible to processes that can inspect your environment; prefer the interactive prompt where possible.

## Environment variables

| Variable | Purpose |
| --- | --- |
| `SYNCODE_DATA_DIR` | Data directory (default: `syncode-data` next to the script) |
| `SYNCODE_MASTER_PASSWORD` | Master password for token encryption; skips the prompt |
| `SYNCODE_ASSUME_YES=1` | Confirm deletion prompts automatically |
| `NO_COLOR=1` | Disable colored output |
| `SYNCODE_TEST=1` | Skip repository creation and token/API verification (used by tests) |

## Data directory layout

```
syncode-data/
  syncode.db          SQLite database (packages, repos, refs, logs, meta)
  mirrors/<id>.git    bare mirror per repository
  bin/                auto-downloaded sqlite3 and jq
  tmp/                per-run temporary directory (removed on exit)
  logs/syncode.log    plain-text log copy
```

Back up `syncode.db` to keep the per-ref sync state; deleting it makes existing differing refs look like first-time divergences. `package remove` and `repo remove` drop their rows and mirrors but leave the remote repositories untouched.

## Scheduling

Sync is safe to run from cron. Use `--no-delete` if you do not want unattended deletions, and provide the master password through the environment:

```cron
*/15 * * * * SYNCODE_MASTER_PASSWORD='...' /path/to/syncode.sh sync --no-delete >> /var/log/syncode.log 2>&1
```

Exit code is non-zero when a repository reports a failure, divergence, conflict, or skipped non-fast-forward update.

## Known limitations

- Only branches (`refs/heads/*`), tags (`refs/tags/*`), and notes (`refs/notes/*`) are mirrored. Other refs such as pull request refs are ignored.
- Git LFS objects are transferred only if `git-lfs` is installed; without it the pointer files sync but objects do not.
- Files of 100 MB or larger cannot be pushed to GitHub; such pushes are aborted for the repository.
- GitHub wikis require the wiki to exist; GitLab wiki default branch naming may differ, so wiki default branches are not aligned.
- GitLab subgroups map to GitHub as `<first-group>/<remaining-groups-joined-with-dashes>/<repo>` when adding from a GitHub URL with three path segments, and GitHub `owner/repo` maps to GitLab `owner/repo` at the package's GitLab host.
- Non-HTTPS transports (SSH, `git://`) are not supported. `GIT_TERMINAL_PROMPT=0` prevents interactive credential prompts; credentials are supplied only through the temporary askpass helper.

## Tests

The test suite uses local bare repositories as fake remotes and runs fully offline after tool installation:

```bash
bash tests/test_syncode.sh
```

It covers initial mirroring, fast-forward propagation in both directions, new branches, divergence detection, deletion propagation in both directions, `--no-delete`, non-fast-forward handling with and without `--force`, annotated tags, notes, `--dry-run`, conflict reporting, ref state cleanup, and the CLI listing/removal commands.

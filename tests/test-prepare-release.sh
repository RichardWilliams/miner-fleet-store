#!/usr/bin/env bash
#
# Tests for scripts/prepare-release.sh.
#
# Every case builds its own miniature store repo under the harness scratch dir —
# the driver, the gates it runs, the libraries they source, an app
# manifest and compose file pinned at a previous version, and a git work tree
# with a bare local remote (codespace docs/testing-standards.md § 4.1, hermetic
# fixtures). The fixture's `main` is pushed to that remote, and a release case
# then cuts a linked worktree from `origin/main` with a real `git worktree add`,
# on the branch the release is cut on, and runs THAT worktree's copy of the
# driver — the two-step procedure DEPLOY.md § 3 gives the operator (DECISIONS.md
# entry 19). No codespace script is called or stubbed. The remote is there to be
# asserted to hold no release branch, and in the no-push case to hold exactly
# the refs it held before the run: the driver commits and stops, and a bare
# repo beside the fixture is what makes "it pushed nothing" checkable against a
# real artefact rather than against the driver's own words.
#
# `docker` and `gh` are STUBBED through a FAKE_BIN directory prepended to PATH,
# and both stubs FAIL CLOSED (exit 64) on any invocation they were not built to
# answer — including a wrong `--repo` slug, a wrong tag, or a wrong API path
# (§ 3.1 fail-closed stubs). No case can silently reach a real registry, a real
# GitHub API, or the network. Each stub also records every invocation it gets,
# so "refused before anything is fetched" is asserted against that record. The
# `git` calls are real, against a bare repo created beside the fixture, so the
# branch-and-commit path is exercised without leaving the machine.
#
# The stubs read their canned answers from files under the checkout's own
# `.stub/` directory, located relative to the stub's own path, so a case
# configures a stub by writing a file beside it rather than by exporting
# variables into the driver's environment. Both directories are committed in
# the fixture, so a release worktree carries its own copies and a case
# configures the stubs of the checkout it runs the driver from.
#
# Cases for issue #33 carry its `#33 exp-<nnn>` token in the comment above them,
# and cases for issue #40 its `#40 exp-<nnn>` token.

set -euo pipefail

script_dir="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd -P "${script_dir}/.." && pwd)"
readonly SCRIPT_UNDER_TEST="${repo_root}/scripts/prepare-release.sh"
readonly COMMON_LIB="${repo_root}/scripts/lib/check-common.sh"
readonly CONTEXT_LIB="${repo_root}/scripts/lib/repo-context.sh"
readonly RELEASE_LIB="${repo_root}/scripts/lib/release-context.sh"
readonly PARSER_LIB="${repo_root}/scripts/lib/manifest_data.py"
readonly PATTERNS_LIB="${repo_root}/scripts/lib/secret-patterns.sh"

# The app id, the registry coordinate and both GitHub slugs come from the one
# place that declares them, and the gate list and the release branch's name
# from the one place that declares those, so nothing is written a second time
# here.
for library in "$CONTEXT_LIB" "$RELEASE_LIB"; do
  [[ -f "$library" ]] || {
    printf 'FATAL: library not found at %s\n' "$library" >&2
    exit 1
  }
done
# shellcheck source=SCRIPTDIR/../scripts/lib/repo-context.sh
source "$CONTEXT_LIB"
# shellcheck source=SCRIPTDIR/../scripts/lib/release-context.sh
source "$RELEASE_LIB"

for required in "$SCRIPT_UNDER_TEST" "$COMMON_LIB" "$CONTEXT_LIB" "$RELEASE_LIB" \
  "$PARSER_LIB" "$PATTERNS_LIB"; do
  [[ -f "$required" ]] || {
    printf 'FATAL: file under test not found at %s\n' "$required" >&2
    exit 1
  }
done
for gate in "${RELEASE_GATES[@]}"; do
  [[ -f "${repo_root}/scripts/${gate}.sh" ]] || {
    printf 'FATAL: gate not found at %s\n' "${repo_root}/scripts/${gate}.sh" >&2
    exit 1
  }
done

harness="${script_dir}/lib/bash-test-harness.sh"
[[ -f "$harness" ]] || {
  printf 'FATAL: shared test harness not found at %s\n' "$harness" >&2
  exit 1
}
# shellcheck source=SCRIPTDIR/lib/bash-test-harness.sh
source "$harness"

# The shared stand-in pins come from the harness, which declares them once
# (DECISIONS.md entry 18). The fixture bumps forward, from the lower version to
# the higher one.
readonly PREVIOUS_VERSION="$FIXTURE_VERSION"
readonly TARGET_VERSION="$FIXTURE_OTHER_VERSION"
readonly PREVIOUS_DIGEST="$FIXTURE_DIGEST"
readonly INDEX_DIGEST="$FIXTURE_OTHER_DIGEST"
# The per-platform digest that sits in the indented `Manifests:` list, a value
# only this suite needs. Reading it instead of the index digest is the mistake
# DECISIONS.md entry 4 names, and it is what the fixture inspect output is
# built to tempt.
readonly PLATFORM_DIGEST="sha256:1111111111111111111111111111111111111111111111111111111111111111"

# The release's tracking issue in every case that does not vary it, and the
# branch that issue and the target version name, read from the one function
# that derives it.
readonly ISSUE=1
RELEASE_BRANCH="$(release_branch_name "$ISSUE" "$TARGET_VERSION")"
readonly RELEASE_BRANCH

# ---------------------------------------------------------------------------
# Canned upstream answers.
# ---------------------------------------------------------------------------

INSPECT_OUTPUT="$(cat <<INSPECT
Name:      ${UPSTREAM_IMAGE}:${TARGET_VERSION}
MediaType: application/vnd.oci.image.index.v1+json
Digest:    ${INDEX_DIGEST}

Manifests:
  Name:      ${UPSTREAM_IMAGE}:${TARGET_VERSION}@${PLATFORM_DIGEST}
  Digest:    ${PLATFORM_DIGEST}
  MediaType: application/vnd.oci.image.manifest.v1+json
  Platform:  linux/amd64
INSPECT
)"

RELEASE_BODY="$(cat <<BODY
Miner Fleet ${TARGET_VERSION}

Firmware versions are now visible across the fleet. Each board shows the
firmware it is running alongside the latest release published for its model.

Two fixes to how the app watches your fleet:

  - Warnings now fire for boards found by network discovery.
  - The app now runs a single polling loop.
BODY
)"

PREVIOUS_BODY="$(cat <<BODY
Miner Fleet ${PREVIOUS_VERSION}

The fleet is live.
BODY
)"

CONTRACT_JSON="$(cat <<'CONTRACT'
{
  "documentation": {
    "purpose": "Prose the gate ignores by design.",
    "requiredEnvKeysMeaning": "The keys without which the container fails to start.",
    "packagingAffecting": "The facts the packaging depends on.",
    "nonPackagingAffecting": "Tunables that never need a coordinated release."
  },
  "packagingAffecting": {
    "containerPort": 3000,
    "healthPath": "/api/health",
    "dataDirectory": {
      "envKey": "MINER_FLEET_DATA_DIR",
      "default": "/data"
    },
    "requiredEnvKeys": []
  },
  "nonPackagingAffecting": {
    "optionalEnvKeys": [
      { "key": "MINER_FLEET_SUBNETS" }
    ]
  }
}
CONTRACT
)"

COMPOSE_BODY="$(cat <<COMPOSE
services:
  app_proxy:
    environment:
      APP_HOST: ${APP_ID}_server_1
      APP_PORT: 3000

  server:
    image: ${UPSTREAM_IMAGE}:${PREVIOUS_VERSION}@${PREVIOUS_DIGEST}  # index digest, not per-platform
    restart: on-failure
    healthcheck:
      test: ["CMD", "node", "-e", "fetch('http://127.0.0.1:3000/api/health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"]
      interval: 30s
    volumes:
      - \${APP_DATA_DIR}/data:/data
    env_file:
      - path: \${APP_DATA_DIR}/data/config.env
        required: false
COMPOSE
)"

# ---------------------------------------------------------------------------
# Fixture construction.
# ---------------------------------------------------------------------------

write_docker_stub() {
  cat > "${1}/fake-bin/docker" <<'STUB'
#!/usr/bin/env bash
# Fail-closed docker stub. Answers exactly one invocation shape and refuses
# every other, so no case can reach a real registry by accident. Every
# invocation is recorded first, answered or not.
set -euo pipefail
stub_dir="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
stub="$(cd -P "${stub_dir}/.." && pwd)/.stub"
printf 'docker %s\n' "$*" >> "${stub}/invocations.log"

if [[ "${1:-}" == "buildx" && "${2:-}" == "imagetools" && "${3:-}" == "inspect" && $# -eq 4 ]]; then
  expected="$(cat "${stub}/expected-image-ref")"
  if [[ "$4" != "$expected" ]]; then
    printf 'docker stub: unexpected image reference %s (expected %s)\n' "$4" "$expected" >&2
    exit 64
  fi
  if [[ -f "${stub}/inspect.fail" ]]; then
    printf 'ERROR: %s: not found\n' "$4" >&2
    exit 1
  fi
  cat "${stub}/inspect.out"
  exit 0
fi

printf 'docker stub: refusing unexpected invocation: %s\n' "$*" >&2
exit 64
STUB
  chmod +x "${1}/fake-bin/docker"
}

write_gh_stub() {
  cat > "${1}/fake-bin/gh" <<'STUB'
#!/usr/bin/env bash
# Fail-closed gh stub. Every answer is canned from the checkout's .stub
# directory, and every invocation shape not enumerated here exits 64 — including
# a wrong --repo slug, a wrong tag, or an unpinned contract path. Every
# invocation is recorded first, answered or not.
set -euo pipefail
stub_dir="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
stub="$(cd -P "${stub_dir}/.." && pwd)/.stub"
printf 'gh %s\n' "$*" >> "${stub}/invocations.log"

refuse() {
  printf 'gh stub: %s\n' "$1" >&2
  exit 64
}

flag_value() {
  local wanted="$1"
  shift
  while (( $# > 0 )); do
    if [[ "$1" == "$wanted" ]]; then
      printf '%s' "${2:-}"
      return 0
    fi
    shift
  done
  return 1
}

upstream_slug="$(cat "${stub}/upstream-slug")"
store_slug="$(cat "${stub}/store-slug")"
version="$(cat "${stub}/version")"

command="${1:-}"
sub="${2:-}"

if [[ "$command" == "release" && "$sub" == "view" ]]; then
  repo="$(flag_value --repo "$@")" || refuse "release view carried no --repo"
  [[ "$repo" == "$upstream_slug" ]] || refuse "release view named ${repo}, not ${upstream_slug}"
  [[ "${3:-}" == "v${version}" ]] || refuse "release view named tag ${3:-}, not v${version}"
  if [[ -f "${stub}/release.fail" ]]; then
    printf 'release not found\n' >&2
    exit 1
  fi
  cat "${stub}/release-body.txt"
  exit 0
fi

if [[ "$command" == "api" ]]; then
  api_path=""
  for argument in "$@"; do
    case "$argument" in
      repos/*) api_path="$argument" ;;
    esac
  done
  [[ -n "$api_path" ]] || refuse "api carried no repos/ path"
  expected="repos/${upstream_slug}/contents/deploy/contract.json?ref=v${version}"
  [[ "$api_path" == "$expected" ]] || refuse "api asked for ${api_path}, not ${expected}"
  if [[ -f "${stub}/contract.fail" ]]; then
    printf 'Not Found\n' >&2
    exit 1
  fi
  cat "${stub}/contract.json"
  exit 0
fi

if [[ "$command" == "pr" && "$sub" == "list" ]]; then
  repo="$(flag_value --repo "$@")" || refuse "pr list carried no --repo"
  [[ "$repo" == "$store_slug" ]] || refuse "pr list named ${repo}, not ${store_slug}"
  if [[ -f "${stub}/pr-number" ]]; then
    cat "${stub}/pr-number"
  fi
  exit 0
fi

if [[ "$command" == "pr" && "$sub" == "create" ]]; then
  repo="$(flag_value --repo "$@")" || refuse "pr create carried no --repo"
  [[ "$repo" == "$store_slug" ]] || refuse "pr create named ${repo}, not ${store_slug}"
  head="$(flag_value --head "$@")" || refuse "pr create carried no --head"
  printf '%s\n' "$head" >> "${stub}/pr-created.log"
  printf '77\n' > "${stub}/pr-number"
  printf 'https://github.com/%s/pull/77\n' "$repo"
  exit 0
fi

refuse "refusing unexpected invocation: $*"
STUB
  chmod +x "${1}/fake-bin/gh"
}

# make_fixture <name> — a store repo's MAIN checkout, on `main` at one commit,
# with that commit pushed to a bare remote beside it and fetched back, so
# `origin/main` exists to cut a release worktree from. Returns its root on
# stdout.
make_fixture() {
  local name="$1"
  local root="${scratch}/${name}"
  mkdir -p "${root}/scripts/lib" "${root}/${APP_ID}" \
    "${root}/$(vendor_rel_path "$PREVIOUS_VERSION")" "${root}/fake-bin" "${root}/.stub"

  cp "$SCRIPT_UNDER_TEST" "${root}/scripts/prepare-release.sh"
  chmod +x "${root}/scripts/prepare-release.sh"
  local gate=""
  for gate in "${RELEASE_GATES[@]}"; do
    cp "${repo_root}/scripts/${gate}.sh" "${root}/scripts/${gate}.sh"
    chmod +x "${root}/scripts/${gate}.sh"
  done
  cp "$COMMON_LIB" "${root}/scripts/lib/check-common.sh"
  cp "$CONTEXT_LIB" "${root}/scripts/lib/repo-context.sh"
  cp "$RELEASE_LIB" "${root}/scripts/lib/release-context.sh"
  cp "$PARSER_LIB" "${root}/scripts/lib/manifest_data.py"
  cp "$PATTERNS_LIB" "${root}/scripts/lib/secret-patterns.sh"

  cat > "${root}/${MANIFEST_REL_PATH}" <<EOF
manifestVersion: 1
id: ${APP_ID}
name: Miner Fleet
version: "${PREVIOUS_VERSION}"
port: 3007
releaseNotes: >-
  replaced below by the real emitter
# A load-bearing comment the surgery must not delete.
developer: Pipfox
EOF
  printf '%s\n' "$PREVIOUS_BODY" > "${root}/$(vendor_rel_path "$PREVIOUS_VERSION" "$VENDOR_NOTES_NAME")"
  printf '%s\n' "$CONTRACT_JSON" > "${root}/$(vendor_rel_path "$PREVIOUS_VERSION" "$VENDOR_CONTRACT_NAME")"
  python3 "${root}/scripts/lib/manifest_data.py" set-block \
    "${root}/${MANIFEST_REL_PATH}" releaseNotes \
    "${root}/$(vendor_rel_path "$PREVIOUS_VERSION" "$VENDOR_NOTES_NAME")" \
    "$NOTES_BLOCK_INDENT"

  printf '%s\n' "$COMPOSE_BODY" > "${root}/${COMPOSE_REL_PATH}"

  printf '%s\n' "$INSPECT_OUTPUT" > "${root}/.stub/inspect.out"
  printf '%s\n' "$RELEASE_BODY" > "${root}/.stub/release-body.txt"
  printf '%s\n' "$CONTRACT_JSON" > "${root}/.stub/contract.json"
  printf '%s' "${UPSTREAM_IMAGE}:${TARGET_VERSION}" > "${root}/.stub/expected-image-ref"
  printf '%s' "$UPSTREAM_REPO_SLUG" > "${root}/.stub/upstream-slug"
  printf '%s' "$STORE_REPO_SLUG" > "${root}/.stub/store-slug"
  printf '%s' "$TARGET_VERSION" > "${root}/.stub/version"

  write_docker_stub "$root"
  write_gh_stub "$root"

  git init --quiet "$root"
  git -C "$root" symbolic-ref HEAD refs/heads/main
  git -C "$root" config user.email "release-driver-tests@example.invalid"
  git -C "$root" config user.name "Release Driver Tests"
  # The store repo ignores its worktree directory in its own .gitignore; the
  # fixture ignores it the same way, so the main checkout's status stays clean
  # with a release worktree inside it.
  printf '.worktrees/\n' >> "${root}/.git/info/exclude"
  git -C "$root" add --all
  git -C "$root" commit --quiet -m "fixture: the store at ${PREVIOUS_VERSION}"
  git init --quiet --bare "${root}.git"
  git -C "$root" remote add origin "${root}.git"
  git -C "$root" push --quiet origin main
  git -C "$root" fetch --quiet origin

  printf '%s' "$root"
}

# make_worktree <main checkout> <branch> — the operator's first step: a linked
# worktree on a new <branch>, cut from `origin/main` with a real `git worktree
# add`, at `<main checkout>/.worktrees/<branch>`. Returns its path on stdout.
make_worktree() {
  local main="$1" branch="$2"
  git -C "$main" worktree add --quiet -b "$branch" "${main}/.worktrees/${branch}" origin/main
  printf '%s' "${main}/.worktrees/${branch}"
}

# make_release_fixture <name> — a fresh fixture with its release worktree on
# RELEASE_BRANCH, the starting point of every case that runs a release. Returns
# the worktree's path on stdout; main_checkout_of gives back the main checkout.
make_release_fixture() {
  local main=""
  main="$(make_fixture "$1")"
  make_worktree "$main" "$RELEASE_BRANCH"
}

# main_checkout_of <worktree> — the main checkout a fixture worktree was cut
# from. Every fixture worktree sits at <main>/.worktrees/<branch>.
main_checkout_of() {
  printf '%s' "${1%/.worktrees/*}"
}

# $1 = description, $2 = expected exit, $3 = substring, $4 = the checkout whose
# driver runs, $5... = the driver's own arguments, forwarded verbatim. Each
# caller passes --repo and --issue itself, so a case can omit or malform them.
run_release() {
  local desc="$1" expected="$2" substring="$3" root="$4"
  shift 4
  local saved_path="$PATH"
  export PATH="${root}/fake-bin:${saved_path}"
  assert_case "$desc" "$expected" "$substring" bash "${root}/scripts/prepare-release.sh" "$@"
  export PATH="$saved_path"
}

# A snapshot-run-compare helper, so "the tree is untouched" is asserted against
# the actual bytes rather than against the driver's own claim.
readonly UNTOUCHED_CHECK="${scratch}/assert-tree-untouched.sh"
cat > "$UNTOUCHED_CHECK" <<'UNTOUCHED'
#!/usr/bin/env bash
# $1 = the checkout whose driver runs, $2... = the driver's own arguments,
# forwarded verbatim, so a refusal of a missing or malformed --repo is checked
# the same way as every other refusal.
set -euo pipefail
root="$1"
shift

# The fixture's own copy of the context library names the two directories a
# release bump may write to, so this helper reads them from the same
# declaration the driver does.
source "${root}/scripts/lib/repo-context.sh"

snapshot() {
  cd "$root"
  find "${APP_ID}" "${VENDOR_REL_DIR}" -type f | sort | while read -r entry; do
    printf '=== %s\n' "$entry"
    cat "$entry"
  done
}

before="$(snapshot)"
driver_exit=0
PATH="${root}/fake-bin:${PATH}" bash "${root}/scripts/prepare-release.sh" "$@" \
  > "${root}/.stub/driver.out" 2>&1 || driver_exit=$?
after="$(snapshot)"

if [[ "$before" != "$after" ]]; then
  printf 'the driver modified the tree; it should not have\n' >&2
  exit 1
fi
printf 'tree untouched, driver exited %d\n' "$driver_exit"
UNTOUCHED

# The driver's own run-and-check-absence helper. assert_case can require a
# substring to be PRESENT; the property here is that one is ABSENT, because a
# refusal that quoted the credential would disclose it into the terminal and the
# CI log of every run that reproduced it.
readonly NO_ECHO_CHECK="${scratch}/assert-driver-secret-not-echoed.sh"
cat > "$NO_ECHO_CHECK" <<'NOECHO'
#!/usr/bin/env bash
# $1 = the checkout whose driver runs, $2 = the literal that must not appear
# anywhere in the driver's output, $3... = the driver's own arguments.
set -euo pipefail
root="$1"
literal="$2"
shift 2
seen=""
seen="$(PATH="${root}/fake-bin:${PATH}" bash "${root}/scripts/prepare-release.sh" "$@" 2>&1)" || true

if [[ "$seen" == *"$literal"* ]]; then
  printf 'the driver echoed the matched credential back into its own output\n' >&2
  exit 1
fi
printf 'driver named the category and not the credential\n'
NOECHO

# capture_release — run the driver with the stubs on PATH and save its combined
# output to the checkout's own .stub/driver.out.
#
# assert_case can require a substring to be PRESENT in the output of the command
# it runs, which covers one string per run. The hand-off has to be asserted on
# several times over — once per declared gate — and once for a string that must
# be ABSENT. Saving the output to a file lets each of those be its own case,
# with `grep` as the command and its exit code as the polarity, rather than
# re-running the driver for every assertion.
#
# $1 = the checkout whose driver runs, $2... = the driver's own arguments,
# forwarded verbatim.
capture_release() {
  local root="$1"
  shift
  local saved_path="$PATH"
  export PATH="${root}/fake-bin:${saved_path}"
  bash "${root}/scripts/prepare-release.sh" "$@" > "${root}/.stub/driver.out" 2>&1 || true
  export PATH="$saved_path"
}

# The number of commits the driver added on top of the `origin/main` the
# worktree was cut from.
count_release_commits() {
  printf 'commits above origin/main: %s\n' \
    "$(git -C "$1" rev-list --count origin/main..HEAD)"
}

# checked_out_is <checkout> <branch> — exit 0 when <checkout> has <branch> checked out.
checked_out_is() {
  local actual=""
  actual="$(git -C "$1" rev-parse --abbrev-ref HEAD)"
  printf 'checked out: [%s]\n' "$actual"
  [[ "$actual" == "$2" ]]
}

# head_is <checkout> <sha> — exit 0 when <checkout>'s HEAD is <sha>.
head_is() {
  local actual=""
  actual="$(git -C "$1" rev-parse HEAD)"
  printf 'HEAD: %s\n' "$actual"
  [[ "$actual" == "$2" ]]
}

# status_is_clean <checkout> — exit 0 when `git status --porcelain` is empty.
status_is_clean() {
  local actual=""
  actual="$(git -C "$1" status --porcelain)"
  if [[ -z "$actual" ]]; then
    printf 'status clean\n'
    return 0
  fi
  printf 'status not clean:\n%s\n' "$actual"
  return 1
}

# local_branches <checkout> — every refs/heads entry, comma-separated, sorted.
local_branches() {
  git -C "$1" for-each-ref --sort=refname --format='%(refname)' refs/heads \
    | sed -n 'H; ${x; s/^\n//; s/\n/, /g; p;}'
}

# local_branches_are <checkout> <expected> — exit 0 when the set of local
# branches is exactly <expected>, as local_branches spells it.
local_branches_are() {
  local actual=""
  actual="$(local_branches "$1")"
  if [[ "$actual" == "$2" ]]; then
    printf 'local branches unchanged: %s\n' "$actual"
    return 0
  fi
  printf 'local branches changed.\nexpected: %s\nactual:   %s\n' "$2" "$actual"
  return 1
}

# no_stub_calls <checkout> — exit 0 when neither the docker stub nor the gh stub
# of <checkout> has been invoked: nothing was fetched.
no_stub_calls() {
  local log="${1}/.stub/invocations.log"
  if [[ -s "$log" ]]; then
    printf 'stubs invoked:\n%s\n' "$(cat "$log")"
    return 1
  fi
  printf 'no docker or gh invocation\n'
}

# The hand-off's own comparison. Every other case built on a captured
# driver.out runs `grep` as its command, which is line-based and so cannot see a
# property spanning two lines of the printed command. This reads the whole
# capture into one string and compares it against an expected value that carries
# its own line breaks, which is what lets a case assert the COMPOSED invocation
# rather than the presence of the words in it.
readonly HANDOFF_CHECK="${scratch}/assert-handoff-command.sh"
cat > "$HANDOFF_CHECK" <<'HANDOFF'
#!/usr/bin/env bash
# $1 = the captured driver output, $2 = the composed invocation it must carry,
# line breaks and all.
set -euo pipefail
if [[ "$(cat "$1")" != *"$2"* ]]; then
  printf 'the hand-off did not carry the expected invocation:\n%s\n' "$2" >&2
  exit 1
fi
printf 'the hand-off carries the composed invocation\n'
HANDOFF

readonly PR_COUNT_CHECK="${scratch}/count-created-prs.sh"
cat > "$PR_COUNT_CHECK" <<'COUNT'
#!/usr/bin/env bash
# $1 = the stub's pr-created log.
set -euo pipefail
if [[ -f "$1" ]]; then
  printf 'pr create invocations: %s\n' "$(grep -c '' "$1")"
else
  printf 'pr create invocations: 0\n'
fi
COUNT

# refused_untouched <desc> <substring> <checkout> <driver args...> — the
# driver refuses with a message carrying <substring>, and the tree is byte for
# byte what it was before the run.
refused_untouched() {
  local desc="$1" substring="$2" root="$3"
  shift 3
  run_release "${desc} is refused" 1 "$substring" "$root" "$@"
  assert_case "${desc} leaves the tree untouched" 0 'tree untouched, driver exited 1' \
    bash "$UNTOUCHED_CHECK" "$root" "$@"
}

# refused_unfetched <desc> <substring> <checkout> <driver args...> — the
# driver refuses with a message carrying <substring>, invoking neither stub, and
# the tree is byte for byte what it was before the run.
refused_unfetched() {
  local desc="$1" substring="$2" root="$3"
  shift 3
  rm -f "${root}/.stub/invocations.log"
  refused_untouched "$desc" "$substring" "$root" "$@"
  assert_case "${desc} fetches nothing" 0 'no docker or gh invocation' no_stub_calls "$root"
}

# The usage line the driver must print, spelled out as a literal so that a
# change to the invocation form turns this suite red until the change is made
# here too. The header's usage line, the refusals and the digest refusal's
# example are each asserted against it, which is what ties the header comment
# to the usage line the driver actually builds.
readonly EXPECTED_USAGE='usage: bash scripts/prepare-release.sh --repo <abs-path> --issue <N> X.Y.Z'

# ---------------------------------------------------------------------------
# REPRO (#33). The driver switched the checkout it ran in onto the release
# branch it created, so a run from the main checkout left it off `main`, and a
# run from a release worktree created and switched to a branch of its own. Both
# cases use the invocation form the driver had then, without --issue, so on the
# old driver they failed on the branch move itself rather than on an argument it
# did not recognise. The fixed driver refuses both runs, so these cases alone do
# not prove the success path; the #33 cases below do.
# ---------------------------------------------------------------------------
# #33 exp-001 (main checkout) and exp-003 (release worktree)

root="$(make_fixture repro_main_checkout)"
fixture_commit="$(git -C "$root" rev-parse HEAD)"
capture_release "$root" --repo "$root" "$TARGET_VERSION"
assert_case 'repro: a run from the main checkout leaves it on main at its starting commit' \
  0 'checked out: [main]' checked_out_is "$root" main
assert_case 'repro: a run from the main checkout leaves it on main at its starting commit (HEAD)' \
  0 '' head_is "$root" "$fixture_commit"

root="$(make_fixture repro_release_worktree)"
repro_wt="$(make_worktree "$root" "$RELEASE_BRANCH")"
branches_before="$(local_branches "$root")"
capture_release "$repro_wt" --repo "$repro_wt" "$TARGET_VERSION"
assert_case 'repro: a run from a release worktree creates and switches no branch' \
  0 "checked out: [${RELEASE_BRANCH}]" checked_out_is "$repro_wt" "$RELEASE_BRANCH"
assert_case 'repro: a run from a release worktree creates and switches no branch (refs/heads)' \
  0 'local branches unchanged' local_branches_are "$root" "$branches_before"

# ---------------------------------------------------------------------------
# THE MAIN CHECKOUT IS REFUSED, before anything is fetched or written, whatever
# else is wrong with the arguments, and the refusal names the step that creates
# the release worktree. The main checkout's branch, HEAD and status are all
# unchanged after it (DECISIONS.md entry 19).
# ---------------------------------------------------------------------------
# #33 exp-001
root="$(make_fixture main_checkout_refused)"
fixture_commit="$(git -C "$root" rev-parse HEAD)"
run_release 'main checkout: a run with --issue is refused naming the worktree step' \
  1 'scripts/worktree-new.sh' "$root" --repo "$root" --issue "$ISSUE" "$TARGET_VERSION"
run_release 'main checkout: a run without --issue is refused naming the worktree step' \
  1 'scripts/worktree-new.sh' "$root" --repo "$root" "$TARGET_VERSION"
run_release 'main checkout: the refusal names the release branch shape' \
  1 "$(release_branch_name '<N>' 'X.Y.Z')" "$root" --repo "$root" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'main checkout: the status is still clean after the refusals' \
  0 'status clean' status_is_clean "$root"
assert_case 'main checkout: still on main after the refusals' \
  0 'checked out: [main]' checked_out_is "$root" main
assert_case 'main checkout: HEAD is still the fixture commit after the refusals' \
  0 '' head_is "$root" "$fixture_commit"
assert_case 'main checkout: the refusals fetched nothing' \
  0 'no docker or gh invocation' no_stub_calls "$root"
refused_unfetched 'main checkout: a run with --issue' 'is this repo'"'"'s main checkout' \
  "$root" --repo "$root" --issue "$ISSUE" "$TARGET_VERSION"
refused_unfetched 'main checkout: a run without --issue' 'is this repo'"'"'s main checkout' \
  "$root" --repo "$root" "$TARGET_VERSION"

# The main-checkout test FAILS CLOSED when git cannot answer it in the form the
# driver asks for. A git older than 2.31 does not know `--path-format`, echoes
# it back as a line of its own and prints the git dirs relative; read naively,
# that answer can never say "main checkout". This fixture's PATH carries a git
# that answers that way and hands every other invocation to the real one.
root="$(make_fixture main_checkout_old_git)"
real_git="$(command -v git)"
cat > "${root}/fake-bin/git" <<OLDGIT
#!/usr/bin/env bash
# A git that predates --path-format: it echoes the flag and answers relative.
for argument in "\$@"; do
  if [[ "\$argument" == '--path-format=absolute' ]]; then
    printf '%s\n.git\n.git\n' "\$argument"
    exit 0
  fi
done
exec '${real_git}' "\$@"
OLDGIT
chmod +x "${root}/fake-bin/git"
refused_unfetched 'main checkout: a git that cannot report absolute git dirs' \
  'did not report two absolute git directories' "$root" --repo "$root" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'main checkout: that refusal leaves the main checkout on main' \
  0 'checked out: [main]' checked_out_is "$root" main

# ---------------------------------------------------------------------------
# ONLY THE DERIVED BRANCH IS ACCEPTED. A linked worktree on the default branch,
# on a detached HEAD, or on the branch of another --issue is refused before
# anything is fetched or written, naming the branch expected and the one found.
# ---------------------------------------------------------------------------
# #33 exp-002
main="$(make_fixture branch_check)"
on_main="${main}/.worktrees/on-main"
git -C "$main" worktree add --quiet --force "$on_main" main
refused_unfetched 'branch check: a linked worktree on main' \
  "is cut on branch ${RELEASE_BRANCH}" "$on_main" --repo "$on_main" --issue "$ISSUE" "$TARGET_VERSION"
run_release 'branch check: the main refusal names the branch found' \
  1 'has branch main checked out' "$on_main" --repo "$on_main" --issue "$ISSUE" "$TARGET_VERSION"

detached="${main}/.worktrees/detached"
git -C "$main" worktree add --quiet --detach "$detached" origin/main
refused_unfetched 'branch check: a linked worktree on a detached HEAD' \
  "is cut on branch ${RELEASE_BRANCH}" "$detached" --repo "$detached" --issue "$ISSUE" "$TARGET_VERSION"
run_release 'branch check: the detached refusal says so' \
  1 'has a detached HEAD checked out' "$detached" --repo "$detached" --issue "$ISSUE" "$TARGET_VERSION"

other_issue_branch="$(release_branch_name 2 "$TARGET_VERSION")"
other_issue_wt="$(make_worktree "$main" "$other_issue_branch")"
refused_unfetched 'branch check: the worktree of another issue' \
  "is cut on branch ${RELEASE_BRANCH}" "$other_issue_wt" --repo "$other_issue_wt" --issue "$ISSUE" "$TARGET_VERSION"
run_release 'branch check: the other-issue refusal names the branch found' \
  1 "has branch ${other_issue_branch} checked out" \
  "$other_issue_wt" --repo "$other_issue_wt" --issue "$ISSUE" "$TARGET_VERSION"

# ---------------------------------------------------------------------------
# --issue IS REQUIRED, ONCE, AND A POSITIVE INTEGER. Every refusal quotes the
# usage line and fires before anything is fetched or written.
# ---------------------------------------------------------------------------
# #33 exp-005
wt="$(make_release_fixture issue_flag_refusals)"
refused_unfetched 'issue flag: no --issue' "--issue is required. ${EXPECTED_USAGE}" \
  "$wt" --repo "$wt" "$TARGET_VERSION"
refused_unfetched 'issue flag: --issue abc' "must be a positive integer, the release's tracking issue: 'abc'. ${EXPECTED_USAGE}" \
  "$wt" --repo "$wt" --issue abc "$TARGET_VERSION"
refused_unfetched 'issue flag: --issue 0' "must be a positive integer, the release's tracking issue: '0'. ${EXPECTED_USAGE}" \
  "$wt" --repo "$wt" --issue 0 "$TARGET_VERSION"
refused_unfetched 'issue flag: --issue 01' "must be a positive integer, the release's tracking issue: '01'. ${EXPECTED_USAGE}" \
  "$wt" --repo "$wt" --issue 01 "$TARGET_VERSION"
refused_unfetched 'issue flag: --issue given twice' "--issue given more than once. ${EXPECTED_USAGE}" \
  "$wt" --repo "$wt" --issue "$ISSUE" --issue "$ISSUE" "$TARGET_VERSION"
refused_unfetched 'issue flag: --issue with no value' "--issue requires a value. ${EXPECTED_USAGE}" \
  "$wt" --repo "$wt" "$TARGET_VERSION" --issue

# ---------------------------------------------------------------------------
# A RUN NEVER ADDS, REMOVES OR SWITCHES A BRANCH. Neither the old invocation
# form nor a successful run changes the set of local branches, the worktree's
# branch or the main checkout's (DECISIONS.md entry 19).
# ---------------------------------------------------------------------------
# #33 exp-003
wt="$(make_release_fixture no_branch_moves)"
main="$(main_checkout_of "$wt")"
branches_before="$(local_branches "$main")"
capture_release "$wt" --repo "$wt" "$TARGET_VERSION"
assert_case 'no branch moves: the old form leaves the local branches as they were' \
  0 'local branches unchanged' local_branches_are "$main" "$branches_before"
run_release 'no branch moves: a run with --issue succeeds' 0 'release: done' \
  "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'no branch moves: the successful run leaves the local branches as they were' \
  0 'local branches unchanged' local_branches_are "$main" "$branches_before"
assert_case 'no branch moves: the worktree is still on the release branch' \
  0 "checked out: [${RELEASE_BRANCH}]" checked_out_is "$wt" "$RELEASE_BRANCH"
assert_case 'no branch moves: the main checkout is still on main' \
  0 'checked out: [main]' checked_out_is "$main" main
# The source check beside the behavioural ones: no `git [-C <dir>] checkout`,
# `switch`, `branch` or `worktree` invocation appears anywhere in the driver.
assert_case 'no branch moves: the driver invokes no branch-moving git command' 1 '' \
  grep -nE 'git[[:space:]]+(-C[[:space:]]+[^[:space:]]+[[:space:]]+)?(checkout|switch|branch|worktree)([[:space:]]|$)' \
  "$SCRIPT_UNDER_TEST"

# ---------------------------------------------------------------------------
# --repo IS REQUIRED AND ASSERTED, NEVER TRUSTED. The driver derives its repo
# root from its own BASH_SOURCE; --repo only has to resolve to that root
# (DECISIONS.md entry 16). Every refusal fires before anything is written. The
# driver under test is the copy inside the release worktree, so the worktree is
# the value the assertion accepts.
# ---------------------------------------------------------------------------
# #33 exp-005 (refusals before any fetch) and exp-004 (the accepted symlinked and
# trailing-slash runs commit at the worktree's HEAD)
assert_case 'usage: the header usage line is the usage line the driver prints' 0 '' \
  grep -qxF "# ${EXPECTED_USAGE}" "$SCRIPT_UNDER_TEST"

wt="$(make_release_fixture repo_flag_refusals)"
refused_untouched 'repo flag: no arguments at all' "--repo is required. ${EXPECTED_USAGE}" "$wt"
refused_untouched 'repo flag: the old version-only form' "--repo is required. ${EXPECTED_USAGE}" \
  "$wt" "$TARGET_VERSION"
refused_untouched 'repo flag: --repo with no value' '--repo requires a value' "$wt" --repo
refused_untouched 'repo flag: --repo with an empty value' '--repo requires a value' \
  "$wt" --repo '' --issue "$ISSUE" "$TARGET_VERSION"
refused_untouched 'repo flag: a relative --repo' 'must be an absolute path' \
  "$wt" --repo 'relative/path' --issue "$ISSUE" "$TARGET_VERSION"
refused_untouched 'repo flag: a nonexistent --repo' 'does not exist or is not a directory' \
  "$wt" --repo "${wt}/does-not-exist" --issue "$ISSUE" "$TARGET_VERSION"
refused_untouched 'repo flag: a --repo naming a file' 'does not exist or is not a directory' \
  "$wt" --repo "${wt}/${MANIFEST_REL_PATH}" --issue "$ISSUE" "$TARGET_VERSION"

# A second, complete store fixture: the --repo a mistaken or hostile invocation
# would most plausibly name. The driver must refuse it rather than write there.
other="$(make_release_fixture repo_flag_other_store)"
refused_untouched 'repo flag: a --repo resolving to another repo' 'does not match the repo this script runs from' \
  "$wt" --repo "$other" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'repo flag: the other repo named by --repo gets no release commit' \
  0 'commits above origin/main: 0' count_release_commits "$other"

# One flag, one value. A second --repo is refused whatever it names, so the
# driver never has to agree with a gate about WHICH of two values is the target.
refused_untouched 'repo flag: a second --repo naming the same root' '--repo given more than once' \
  "$wt" --repo "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
refused_untouched 'repo flag: a second --repo after one naming another repo' '--repo given more than once' \
  "$wt" --repo "$other" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

# A flag-shaped token is named as an unrecognised option rather than taken as the
# version, so the `=` form is refused for what it is.
refused_untouched 'repo flag: the --repo=<path> form' "unrecognised option '--repo=${wt}'" \
  "$wt" "--repo=${wt}" --issue "$ISSUE" "$TARGET_VERSION"

# The flag is compared after `cd -P`, so a symlink to the driver's own root and
# a trailing slash are the same directory and are accepted.
ln -s "$wt" "${scratch}/repo-flag-symlinked-root"
run_release 'repo flag: a --repo symlinked to the driver'"'"'s own root is accepted' 0 'done' \
  "$wt" --repo "${scratch}/repo-flag-symlinked-root" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'repo flag: the symlinked run commits the bump on the release branch' \
  0 "chore(release): pin miner-fleet ${TARGET_VERSION}" \
  git -C "$wt" log -1 --format=%s "refs/heads/${RELEASE_BRANCH}"
run_release 'repo flag: a --repo with a trailing slash is accepted' 0 'no new commit needed' \
  "$wt" --repo "${wt}/" --issue "$ISSUE" "$TARGET_VERSION"

# ---------------------------------------------------------------------------
# THE ARGUMENT IS A VERSION, NEVER A DIGEST. The driver resolves the digest from
# the registry itself, so there is no argument, and no file produced upstream,
# that could carry one in.
# ---------------------------------------------------------------------------
# #33 exp-005
wt="$(make_release_fixture rejects_digest_argument)"
refused_untouched 'argument: a tag@digest argument' 'never accepts a digest' \
  "$wt" --repo "$wt" --issue "$ISSUE" "${TARGET_VERSION}@${INDEX_DIGEST}"
run_release 'argument: the digest refusal'"'"'s example is the expected usage form' 1 \
  "in the form: ${EXPECTED_USAGE#usage: }" "$wt" --repo "$wt" --issue "$ISSUE" "${TARGET_VERSION}@${INDEX_DIGEST}"
run_release 'argument: a bare digest argument is rejected' 1 'never accepts a digest' \
  "$wt" --repo "$wt" --issue "$ISSUE" "$INDEX_DIGEST"
refused_untouched 'argument: a non-semver argument' 'is not a semver' \
  "$wt" --repo "$wt" --issue "$ISSUE" 'latest'
refused_untouched 'argument: a second version argument' "unexpected argument '${PREVIOUS_VERSION}'" \
  "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION" "$PREVIOUS_VERSION"
refused_untouched 'argument: --repo with no version' "no version given. ${EXPECTED_USAGE}" \
  "$wt" --repo "$wt" --issue "$ISSUE"

# ---------------------------------------------------------------------------
# THE HAPPY PATH. One run from the release worktree rewrites the version, the
# image tag and the digest together, vendors both upstream artefacts, commits
# them at the worktree's HEAD — and stops there. The main checkout's tree is
# not touched.
# ---------------------------------------------------------------------------
# #33 exp-004
wt="$(make_release_fixture happy_path)"
main="$(main_checkout_of "$wt")"
run_release 'release: a clean run succeeds' 0 'done' "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

assert_case 'release: the bump is committed at the worktree'"'"'s HEAD' \
  0 "chore(release): pin miner-fleet ${TARGET_VERSION}" \
  git -C "$wt" log -1 --format=%s HEAD

assert_case 'release: exactly one commit sits above origin/main' \
  0 'commits above origin/main: 1' count_release_commits "$wt"

assert_case 'release: the main checkout'"'"'s manifest still pins the previous version' \
  0 "$PREVIOUS_VERSION" python3 "$PARSER_LIB" get "${main}/${MANIFEST_REL_PATH}" version

assert_case 'digest: the pinned digest is the TOP-LEVEL Digest, not the indented per-platform one' \
  0 "${TARGET_VERSION}@${INDEX_DIGEST}" \
  grep -F 'image:' "${wt}/${COMPOSE_REL_PATH}"

assert_case 'digest: the per-platform digest from the Manifests list is never pinned' \
  1 '' grep -F "$PLATFORM_DIGEST" "${wt}/${COMPOSE_REL_PATH}"

assert_case 'bump: the manifest version is rewritten' 0 "$TARGET_VERSION" \
  python3 "$PARSER_LIB" get "${wt}/${MANIFEST_REL_PATH}" version

assert_case 'bump: the listing carries the upstream Release body' 0 'Firmware versions are now visible' \
  python3 "$PARSER_LIB" get "${wt}/${MANIFEST_REL_PATH}" releaseNotes

assert_case 'bump: the manifest surgery preserved the surrounding comment' 0 'load-bearing comment' \
  grep -F '# A load-bearing comment' "${wt}/${MANIFEST_REL_PATH}"

assert_case 'bump: version drift passes against the written tree' 0 'OK' \
  bash "${wt}/scripts/check-version-drift.sh"

assert_case 'bump: release-notes drift passes against the written tree' 0 'OK' \
  bash "${wt}/scripts/check-release-notes-drift.sh"

assert_case 'bump: the deployment contract passes against the written tree' 0 'OK' \
  bash "${wt}/scripts/check-deploy-contract.sh"

assert_case 'bump: the credential gate passes against the written tree' 0 'OK' \
  bash "${wt}/scripts/check-secret-leak.sh"

assert_case 'vendor: the new version directory is written' 0 '' \
  test -f "${wt}/$(vendor_rel_path "$TARGET_VERSION" "$VENDOR_CONTRACT_NAME")"

assert_case 'vendor: the previous version directory is removed' 1 '' \
  test -d "${wt}/$(vendor_rel_path "$PREVIOUS_VERSION")"

assert_case 'vendor: the main checkout keeps the previous version directory' 0 '' \
  test -d "${main}/$(vendor_rel_path "$PREVIOUS_VERSION")"

# ---------------------------------------------------------------------------
# THE DRIVER STOPS SHORT OF THE PUSH (DECISIONS.md entry 16). No push-time
# gate fires on the driver's invocation, and the bump does not exist until the
# driver commits it, so a push from inside the driver would carry a SHA no gate
# had seen. The driver commits and hands the push back. These cases assert
# that against real artefacts: the bare remote beside the fixture, the
# fixture's own git history, and the stub's log of every `gh pr create` it was
# asked for. The NO PUSH section below pins the push half on a run of its own.
# ---------------------------------------------------------------------------
# #33 exp-004
assert_case 'stop-short: the driver pushed nothing to the remote' 1 '' \
  git -C "${main}.git" rev-parse --verify --quiet "refs/heads/${RELEASE_BRANCH}"

assert_case 'stop-short: the driver opened no PR' 0 'pr create invocations: 0' \
  bash "$PR_COUNT_CHECK" "${wt}/.stub/pr-created.log"

assert_case 'stop-short: the bump IS committed on the release branch' \
  0 "chore(release): pin miner-fleet ${TARGET_VERSION}" \
  git -C "$wt" log -1 --format=%s "refs/heads/${RELEASE_BRANCH}"

run_release 'stop-short: the run says nothing has been pushed' 0 'NOTHING has been pushed' \
  "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

run_release 'hand-off: the run prints the push command the operator runs next' \
  0 'push --set-upstream' "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

# ---------------------------------------------------------------------------
# NO PUSH, OBSERVED RATHER THAN READ (DECISIONS.md entry 20). The driver's name
# keeps it outside the basename the codespace reserves for release drivers
# that push, so no codespace gate fires on its invocation, and a push added
# inside it would reach the remote with no gate in front of it. Two
# observations of one full successful run pin that it pushes nothing:
#
#   - the bare remote's COMPLETE ref listing, every ref and not only the
#     release branch, is byte-identical before and after the run. That catches
#     a push to the remote however it is spelled, including one that does not
#     go through the `git` on PATH.
#   - the worktree's fake-bin carries a `git` wrapper that hands every
#     invocation to the real git except one with an argument equal to `push`,
#     which it records under .stub/ and refuses. That catches an attempted
#     push through the `git` on PATH, to any remote, including one that fails.
#
# The wrapper follows the old-git wrapper above: the real git is resolved
# once, when the wrapper is written, and exec'd. A control at the end pushes
# through the same PATH by hand, so the empty log is shown to come from a
# wrapper that was live rather than from one the driver never reached.
# ---------------------------------------------------------------------------
# #40 exp-003 and exp-004
wt="$(make_release_fixture no_push)"
main="$(main_checkout_of "$wt")"
real_git="$(command -v git)"
cat > "${wt}/fake-bin/git" <<PUSHGUARD
#!/usr/bin/env bash
# A git that refuses to push: any invocation with an argument equal to 'push'
# is recorded in the checkout's .stub/push.log and exits non-zero. Every other
# invocation is the real git's.
set -euo pipefail
stub_dir="\$(cd -P "\$(dirname "\${BASH_SOURCE[0]}")" && pwd)"
stub="\$(cd -P "\${stub_dir}/.." && pwd)/.stub"
for argument in "\$@"; do
  if [[ "\$argument" == 'push' ]]; then
    printf 'git %s\n' "\$*" >> "\${stub}/push.log"
    printf 'git wrapper: refusing a push\n' >&2
    exit 64
  fi
done
exec '${real_git}' "\$@"
PUSHGUARD
chmod +x "${wt}/fake-bin/git"
: > "${wt}/.stub/push.log"

# remote_refs <bare remote> — every ref the remote holds, in for-each-ref's
# default format: object name, type and full ref name, one per line.
remote_refs() {
  git -C "$1" for-each-ref
}

# same_bytes <before> <after> — exit 0 when the two files are byte-identical,
# printing both when they are not.
same_bytes() {
  if cmp -s "$1" "$2"; then
    printf 'byte-identical\n'
    return 0
  fi
  printf 'before:\n%s\nafter:\n%s\n' "$(cat "$1")" "$(cat "$2")"
  return 1
}

# push_log_lines <log> — the number of push attempts the wrapper recorded.
push_log_lines() {
  printf 'push attempts: %s\n' "$(grep -c '' "$1" || true)"
}

remote_refs "${main}.git" > "${scratch}/no-push-refs-before"
# Two identical empty listings would compare equal and pass, so the listing
# the comparison starts from is required to hold the remote's main first.
assert_case 'no push: the remote ref listing is captured, not empty' \
  0 'refs/heads/main' cat "${scratch}/no-push-refs-before"

run_release 'no push: a full run succeeds' 0 'release: done' \
  "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'no push: the bump is committed on the release branch' \
  0 "chore(release): pin miner-fleet ${TARGET_VERSION}" \
  git -C "$wt" log -1 --format=%s "refs/heads/${RELEASE_BRANCH}"

remote_refs "${main}.git" > "${scratch}/no-push-refs-after"
assert_case 'no push: every ref on the remote is byte-identical after the run' \
  0 'byte-identical' same_bytes "${scratch}/no-push-refs-before" "${scratch}/no-push-refs-after"
assert_case 'no push: the run made no push attempt through git' \
  0 'push attempts: 0' push_log_lines "${wt}/.stub/push.log"

# The control. The same PATH the driver ran with, and a real push of the
# release branch: the wrapper refuses it, logs it, and the remote is unchanged.
saved_path="$PATH"
export PATH="${wt}/fake-bin:${saved_path}"
assert_case 'no push: control — a push through the same PATH is refused' \
  64 'refusing a push' git -C "$wt" push origin "$RELEASE_BRANCH"
export PATH="$saved_path"
assert_case 'no push: control — the refused push is recorded' \
  0 'push attempts: 1' push_log_lines "${wt}/.stub/push.log"
remote_refs "${main}.git" > "${scratch}/no-push-refs-control"
assert_case 'no push: control — the remote is unchanged by the refused push' \
  0 'byte-identical' same_bytes "${scratch}/no-push-refs-before" "${scratch}/no-push-refs-control"

# ---------------------------------------------------------------------------
# RESUMABLE, OFF REAL ARTEFACTS. A second run for the same version in the same
# worktree rewrites the same content, makes no second commit — decided by the
# index against HEAD, not by anything the first run wrote down — and still
# pushes and opens nothing.
# ---------------------------------------------------------------------------
# #33 exp-007
run_release 'resume: a re-run for the same version succeeds' 0 'no new commit needed' \
  "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

assert_case 'resume: the re-run added no second commit' \
  0 'commits above origin/main: 1' count_release_commits "$wt"

assert_case 'resume: still nothing pushed' 1 '' \
  git -C "${main}.git" rev-parse --verify --quiet "refs/heads/${RELEASE_BRANCH}"

assert_case 'resume: still no PR opened' 0 'pr create invocations: 0' \
  bash "$PR_COUNT_CHECK" "${wt}/.stub/pr-created.log"

# What exp-109 was protecting — a resumed release must not be handed a second
# PR — is kept, and is read from GitHub's own open-PR list rather than from a
# state file. Seeding the stub's pr-number is the operator having opened the PR
# between the two runs.
printf '77\n' > "${wt}/.stub/pr-number"
run_release 'resume: with the PR already open the driver names it' 0 'already open' \
  "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

capture_release "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'resume: and does not hand back a command that would open a second' \
  1 '' grep -F 'gh pr create' "${wt}/.stub/driver.out"

assert_case 'resume: the PR-open re-run still added no second commit' \
  0 'commits above origin/main: 1' count_release_commits "$wt"

# ---------------------------------------------------------------------------
# CRASH BEFORE COMMIT — the resume case the block above does NOT cover. Every
# assertion up to here starts from a run that already committed, so the tree is
# clean and the driver's cleanliness guard is never exercised. A run killed
# between the tree write (step 7) and the commit (step 9) leaves a complete
# bump sitting UNCOMMITTED, and that is the state the guard exists for: without
# it a retry failing early would print "nothing has been written — the working
# tree is exactly as it was" over the top of those leftovers, and then write
# over them.
#
# The state is reproduced from a REAL run rather than hand-written. Cutting a
# release and then moving HEAD back one commit while keeping the working tree
# leaves byte-for-byte what the driver leaves behind when it dies before
# committing: the new vendored files untracked, the previous version's deleted,
# and the manifest and compose modified.
# ---------------------------------------------------------------------------
# #33 exp-006 and exp-007
wt="$(make_release_fixture crash_before_commit)"
run_release 'crash-before-commit: the first run commits normally' 0 'done' \
  "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
git -C "$wt" reset --quiet HEAD~1

run_release 'crash-before-commit: a retry refuses to write over the leftovers' \
  1 'are not clean' "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
run_release 'crash-before-commit: the refusal names the manifest it would bury' \
  1 'umbrel-app.yml' "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
run_release 'crash-before-commit: the refusal says how to resolve it' \
  1 'commit it' "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

# The refusal must send the operator to the status markers it just printed, NOT
# to a single inspection command — `git diff` is silent on untracked paths, and
# the newly-vendored directory is exactly the untracked half an operator most
# needs to see before deciding whether the leftovers are a complete bump. An
# earlier version of this message named `git diff` and was wrong for that half.
run_release 'crash-before-commit: the refusal explains the status markers' \
  1 "'??' is a file this driver wrote" "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

capture_release "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'crash-before-commit: and does not send the operator to git diff' \
  1 '' grep -F 'diff --' "${wt}/.stub/driver.out"

# ORDERING, proven rather than asserted from the source. With the registry stub
# armed to fail, a driver that reached step 1 would die naming the inspect
# failure. It dies naming the dirty tree instead, so the guard demonstrably runs
# before a single network call — which is what makes a dirty tree cost nothing.
printf 'armed\n' > "${wt}/.stub/inspect.fail"
run_release 'crash-before-commit: the guard fires before the registry is touched' \
  1 'are not clean' "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
rm -f "${wt}/.stub/inspect.fail"

# And the guard is a refusal to proceed blindly, not a dead end: committing the
# leftovers is one of the two resolutions the message offers, and the same retry
# then resumes exactly as the clean-tree resume case does.
git -C "$wt" add --all -- "$VENDOR_REL_DIR" "$MANIFEST_REL_PATH" "$COMPOSE_REL_PATH"
git -C "$wt" commit --quiet -m "chore(release): pin miner-fleet ${TARGET_VERSION}"
run_release 'crash-before-commit: committing the leftovers lets the retry resume' \
  0 'no new commit needed' "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

# ---------------------------------------------------------------------------
# A MISSING OR EMPTY RELEASE IS A HARD FAILURE, and it leaves the tree alone.
# There is no fall-through to hand-written notes.
# ---------------------------------------------------------------------------
# #33 exp-006
wt="$(make_release_fixture missing_release)"
touch "${wt}/.stub/release.fail"
run_release 'release notes: a missing upstream Release is a hard failure' 1 'A missing Release is a hard failure' \
  "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'release notes: a missing Release leaves the tree untouched' 0 'tree untouched' \
  bash "$UNTOUCHED_CHECK" "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

wt="$(make_release_fixture empty_release)"
: > "${wt}/.stub/release-body.txt"
run_release 'release notes: an empty upstream Release body is a hard failure' 1 'empty body' \
  "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'release notes: an empty Release body leaves the tree untouched' 0 'tree untouched' \
  bash "$UNTOUCHED_CHECK" "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

# ---------------------------------------------------------------------------
# MARKDOWN IS REFUSED, with the verified community-store rationale. All three
# shapes the acceptance criteria name.
# ---------------------------------------------------------------------------
# #33 exp-006
wt="$(make_release_fixture markdown_bold)"
printf 'Discovery is **live** now.\n' > "${wt}/.stub/release-body.txt"
run_release 'markdown: a bold body is refused' 1 "contains '**'" "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
run_release 'markdown: the refusal cites the community-store bypass' 1 'bypasses react-markdown' \
  "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'markdown: a refused bold body leaves the tree untouched' 0 'tree untouched' \
  bash "$UNTOUCHED_CHECK" "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'markdown: a refused bold body makes no release commit' \
  0 'commits above origin/main: 0' count_release_commits "$wt"

wt="$(make_release_fixture markdown_link)"
printf 'See [the docs](https://example.invalid/docs).\n' > "${wt}/.stub/release-body.txt"
run_release 'markdown: a link body is refused' 1 'markdown link' "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
run_release 'markdown: the link refusal cites the community-store bypass' 1 'whitespace-pre-line' \
  "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

wt="$(make_release_fixture markdown_heading)"
printf '# Heading\n\nBody text.\n' > "${wt}/.stub/release-body.txt"
run_release 'markdown: a heading body is refused' 1 'markdown heading' "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'markdown: a refused body leaves the tree untouched' 0 'tree untouched' \
  bash "$UNTOUCHED_CHECK" "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

# ---------------------------------------------------------------------------
# THE CONTRACT ASSERTION RUNS BEFORE ANY FILE IS WRITTEN. A mismatch leaves the
# tree completely untouched — including the vendored artefacts themselves, which
# is what the temp-staging design buys.
# ---------------------------------------------------------------------------
# #33 exp-006
wt="$(make_release_fixture contract_mismatch)"
printf '%s\n' "$CONTRACT_JSON" \
  | sed -E 's/"containerPort": 3000/"containerPort": 4000/' \
  > "${wt}/.stub/contract.json"
run_release 'contract: a mismatch fails the release' 1 'is not satisfied by the current' \
  "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
run_release 'contract: the failure names the container-port mismatch' 1 'container-port mismatch' \
  "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'contract: a mismatch leaves the tree completely untouched' 0 'tree untouched' \
  bash "$UNTOUCHED_CHECK" "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'contract: a mismatch makes no release commit' \
  0 'commits above origin/main: 0' count_release_commits "$wt"

wt="$(make_release_fixture contract_missing_at_tag)"
touch "${wt}/.stub/contract.fail"
run_release 'contract: a tag whose tree carries no contract is a hard failure' 1 'at tag v' \
  "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'contract: an absent contract leaves the tree untouched' 0 'tree untouched' \
  bash "$UNTOUCHED_CHECK" "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

# ---------------------------------------------------------------------------
# A CREDENTIAL IN EITHER FETCHED ARTEFACT IS REFUSED BEFORE ANYTHING IS WRITTEN.
# This repo is public and its history is permanent; the repo these two artefacts
# are copied FROM is private. The refusal names the CATEGORY and never the
# matched text, and it leaves the tree untouched, exactly as the markdown and
# contract refusals do (DECISIONS.md entry 15).
#
# The fixture values are not credentials: the AWS row is the key id AWS
# publishes in its own documentation as the example value, and the GitHub row is
# EXAMPLE filler at the length the shape requires.
# ---------------------------------------------------------------------------
# #33 exp-006
readonly EXAMPLE_AWS_KEY='AKIAIOSFODNN7EXAMPLE'
readonly EXAMPLE_GITHUB_TOKEN='ghp_EXAMPLEEXAMPLEEXAMPLEEXAMPLEEXAMPL0'

wt="$(make_release_fixture release_body_credential)"
printf 'The fleet is live.\n\nPasted by mistake: %s\n' "$EXAMPLE_GITHUB_TOKEN" \
  > "${wt}/.stub/release-body.txt"
run_release 'credential: a Release body carrying a GitHub token is refused' \
  1 'Release body contains a GitHub token' "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
run_release 'credential: the refusal says the tree was not written' \
  1 'Nothing has been written' "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'credential: a refused Release body leaves the tree untouched' 0 'tree untouched' \
  bash "$UNTOUCHED_CHECK" "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'credential: the Release-body refusal never echoes the matched token' \
  0 'driver named the category and not the credential' \
  bash "$NO_ECHO_CHECK" "$wt" "$EXAMPLE_GITHUB_TOKEN" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

# The contract, whose `documentation.*` fields are free prose, had no content
# check at all before this refusal existed.
wt="$(make_release_fixture contract_credential)"
printf '%s\n' "$CONTRACT_JSON" \
  | sed -E "s|\"purpose\": \"[^\"]*\"|\"purpose\": \"deploy with ${EXAMPLE_AWS_KEY}\"|" \
  > "${wt}/.stub/contract.json"
run_release 'credential: a contract carrying an AWS access-key ID is refused' \
  1 'contains an AWS access-key ID' "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'credential: a refused contract leaves the tree untouched' 0 'tree untouched' \
  bash "$UNTOUCHED_CHECK" "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'credential: the contract refusal never echoes the matched key' \
  0 'driver named the category and not the credential' \
  bash "$NO_ECHO_CHECK" "$wt" "$EXAMPLE_AWS_KEY" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

# The refusal is a SHAPE check, not an address check: a body naming a
# private-range subnet must still cut a release (DECISIONS.md entry 15).
wt="$(make_release_fixture private_range_body_allowed)"
printf 'Miner Fleet %s\n\nSet MINER_FLEET_SUBNETS=192.168.1.0/24 in config.env on the box.\nThe health probe answers on 127.0.0.1 inside the container.\n' \
  "$TARGET_VERSION" > "${wt}/.stub/release-body.txt"
run_release 'credential: a body naming a private-range subnet still releases' \
  0 'done' "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

# ---------------------------------------------------------------------------
# A REGISTRY THAT CANNOT ANSWER IS A HARD FAILURE, never a fall-through to a
# digest carried in from somewhere else.
# ---------------------------------------------------------------------------
# #33 exp-006
wt="$(make_release_fixture missing_image)"
touch "${wt}/.stub/inspect.fail"
run_release 'digest: an unresolvable tag is a hard failure' 1 'imagetools inspect' \
  "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"
assert_case 'digest: an unresolvable tag leaves the tree untouched' 0 'tree untouched' \
  bash "$UNTOUCHED_CHECK" "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

wt="$(make_release_fixture no_top_level_digest)"
printf 'Name: %s:%s\n\nManifests:\n  Digest:    %s\n' \
  "$UPSTREAM_IMAGE" "$TARGET_VERSION" "$PLATFORM_DIGEST" > "${wt}/.stub/inspect.out"
run_release 'digest: inspect output with no top-level Digest line fails closed' 1 'found 0' \
  "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

# ---------------------------------------------------------------------------
# ONE DECLARATION OF THE VENDORED DIRECTORY NAME. The driver WRITES the vendored
# directory and the gates it re-runs in step 8 READ it, so a name spelled twice
# would let the writer and the readers disagree. This case redeclares the name in
# the worktree's own copy of the context library: the driver must write under
# the redeclared name, and its own post-write verification must then find it
# there, or the run fails.
#
# It also pins the boundary the other way. The upstream git tag is spelled
# `v${version}` too but is miner-fleet's, not this repo's, so the driver does NOT
# route its `gh` reads through the vendored-name derivation — and the fail-closed
# `gh` stub refuses any tag other than `v${TARGET_VERSION}`, so a driver that did
# would fail this case rather than pass it quietly.
# ---------------------------------------------------------------------------
# #33 exp-004
wt="$(make_release_fixture redeclared_dir_name)"
redeclare_vendor_dir_name "${wt}/scripts/lib/repo-context.sh" 'rel-'
run_release 'one declaration: the driver vendors under a redeclared directory name' \
  0 'done' "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

assert_case 'one declaration: both artefacts land under the redeclared name' 0 '' \
  test -f "${wt}/${VENDOR_REL_DIR}/rel-${TARGET_VERSION}/${VENDOR_CONTRACT_NAME}"

assert_case 'one declaration: nothing is left under the old spelling' 1 '' \
  test -e "${wt}/${VENDOR_REL_DIR}/v${TARGET_VERSION}"

# ---------------------------------------------------------------------------
# ONE DECLARATION OF THE RELEASE BRANCH'S NAME. The driver's branch check and
# its hand-off both read `release_branch_name` from the release-context library.
# This case redeclares the function in the worktree's own copy of that library,
# APPENDED so the later definition supersedes the earlier one when the driver
# sources the file, and cuts the worktree on the redeclared name: the driver
# must accept that worktree and name that branch in the hand-off. A branch check
# or a hand-off that spelled the name itself would refuse the worktree, or hand
# back a branch that does not exist.
# ---------------------------------------------------------------------------
# #33 exp-009
main="$(make_fixture redeclared_branch_name)"
redeclared_branch="cut-${ISSUE}-${TARGET_VERSION//./-}"
wt="$(make_worktree "$main" "$redeclared_branch")"
printf '\nrelease_branch_name() {\n  printf '"'"'cut-%%s-%%s'"'"' "$1" "${2//./-}"\n}\n' \
  >> "${wt}/scripts/lib/release-context.sh"
capture_release "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

assert_case 'one declaration: the branch check follows a redeclared branch name' 0 '' \
  grep -F 'release: done' "${wt}/.stub/driver.out"

assert_case 'one declaration: the hand-off pushes the redeclared branch' 0 '' \
  grep -F "push --set-upstream origin ${redeclared_branch}" "${wt}/.stub/driver.out"

assert_case 'one declaration: the hand-off opens the PR from the redeclared branch' 0 '' \
  grep -F -- "--head ${redeclared_branch}" "${wt}/.stub/driver.out"

assert_case 'one declaration: the hand-off never names the undeclared spelling' 1 '' \
  grep -F "$RELEASE_BRANCH" "${wt}/.stub/driver.out"

# ---------------------------------------------------------------------------
# THE HAND-OFF'S GATE SENTENCE IS BUILT FROM THE ONE DECLARATION, NOT TYPED
# BESIDE IT. The PR body the driver hands back names the gates the run verified
# with, and a sentence written out there is a second copy of RELEASE_GATES in
# prose — the copy this replaced had already drifted, naming three gates while
# the array ran four, having missed check-secret-leak.sh when that gate was
# added.
#
# The first case requires every declared gate to be named. That alone would stay
# green against a hand-written sentence that happened to agree today, so the
# second REDECLARES the array in the worktree's own copy of the release-context
# library and requires the sentence to follow it — which only a built one can
# do. The redeclaration is APPENDED: the declarations in that library are plain
# assignments precisely so a later one supersedes an earlier one, and the driver
# sources the file once.
# ---------------------------------------------------------------------------
# #33 exp-008
wt="$(make_release_fixture hand_off_gate_list)"
capture_release "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

for gate in "${RELEASE_GATES[@]}"; do
  assert_case "hand-off: the PR body names ${gate}.sh" 0 '' \
    grep -F "\`${gate}.sh\`" "${wt}/.stub/driver.out"
done

wt="$(make_release_fixture redeclared_gate_list)"
printf '\nRELEASE_GATES=(\n  check-version-drift\n)\n' \
  >> "${wt}/scripts/lib/release-context.sh"
capture_release "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

assert_case 'one declaration: the redeclared run still succeeds' 0 '' \
  grep -F 'release: done' "${wt}/.stub/driver.out"

assert_case 'one declaration: the PR body follows a redeclared gate list' 0 '' \
  grep -F '`check-version-drift.sh`' "${wt}/.stub/driver.out"

assert_case 'one declaration: a gate no longer declared is not named' 1 '' \
  grep -F '`check-secret-leak.sh`' "${wt}/.stub/driver.out"

# ---------------------------------------------------------------------------
# THE HAND-OFF NAMES THE RIGHT WORKTREE, BRANCH AND PR. The driver prints the
# push and the `gh pr create` command and runs neither (DECISIONS.md entry 16),
# so those printed commands are the SOLE path by which the release reaches the
# remote and its PR is opened, and nothing else in this repo checks how they
# are composed. A wrong `-C` would push from another checkout, a wrong `--repo`
# would open the PR against another repo, a wrong `--head` against another
# branch, and a wrong `--title` would carry a squash-merge subject naming the
# wrong version or issue — none of which any gate or any other case here would
# catch, because the commands are text the operator runs later rather than calls
# this suite's fail-closed `gh` stub ever sees. The PR closes the release's
# tracking issue, so its body opens with `Closes #N`.
#
# The WHOLE composed invocation is asserted rather than the presence of the
# flags, so a value substituted for another fails the case. The slug is read
# from the one declaration and the branch from the one function; the title is
# the driver's own spelling, and a change to it goes red here.
# ---------------------------------------------------------------------------
# #33 exp-008
wt="$(make_release_fixture hand_off_command)"
capture_release "$wt" --repo "$wt" --issue "$ISSUE" "$TARGET_VERSION"

expected_push="$(printf '  git -C %q push --set-upstream origin %q\n' "$wt" "$RELEASE_BRANCH")"
assert_case 'hand-off: the printed push names the worktree and the release branch' \
  0 'the hand-off carries the composed invocation' \
  bash "$HANDOFF_CHECK" "${wt}/.stub/driver.out" "$expected_push"

expected_handoff="$(printf '  gh pr create --repo %s --head %s \\\n    --title "chore(release): pin miner-fleet %s (#%s)" \\\n    --body "$(cat <<'"'"'PR_BODY'"'"'\nCloses #%s\n\nPins ' \
  "$STORE_REPO_SLUG" "$RELEASE_BRANCH" "$TARGET_VERSION" "$ISSUE" "$ISSUE")"

assert_case 'hand-off: the printed gh pr create carries the right --repo, --head, --title and Closes line' \
  0 'the hand-off carries the composed invocation' \
  bash "$HANDOFF_CHECK" "${wt}/.stub/driver.out" "$expected_handoff"

assert_case 'hand-off: the commit subject carries no issue number' \
  0 "chore(release): pin miner-fleet ${TARGET_VERSION}" \
  git -C "$wt" log -1 --format=%s HEAD
assert_case 'hand-off: the commit subject is exactly the release subject' 0 '' \
  test "$(git -C "$wt" log -1 --format=%s HEAD)" = "chore(release): pin miner-fleet ${TARGET_VERSION}"

# ---------------------------------------------------------------------------
# EVERY DECLARED GATE ALSO RUNS AT PUSH TIME. `.local-ci.yml` is the one site
# naming these gates that can neither read RELEASE_GATES nor be built from it —
# it is YAML, it can source nothing, and it carries a named step, a timeout and a
# rationale per gate as well as its test suites. So the agreement is asserted
# instead of assumed: a gate added to the array and forgotten there would run at
# bump time and never at push time, which is the silent half of exactly the drift
# the single declaration exists to end.
#
# This case reads the REAL .local-ci.yml at the repo root rather than a fixture
# copy, because the property is about this repo's own wiring.
# ---------------------------------------------------------------------------
local_ci_step_count() {
  printf 'steps running %s: %s\n' "$1" \
    "$(grep -cE "^[[:space:]]+run:[[:space:]]+bash[[:space:]]+scripts/${1}\.sh[[:space:]]*$" \
      "${repo_root}/.local-ci.yml" || true)"
}

for gate in "${RELEASE_GATES[@]}"; do
  assert_case "push-time: ${gate}.sh runs as a .local-ci.yml step" \
    0 "steps running ${gate}: 1" local_ci_step_count "$gate"
done

report_summary

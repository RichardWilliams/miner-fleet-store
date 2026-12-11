#!/usr/bin/env bash
#
# Suite for tests/lib/bash-test-harness.sh: what a process that sources the
# harness keeps of the git environment it inherited (issue #29).
#
# A suite started from inside a git hook, or from any wrapper that exports them,
# inherits variables that select a repository, such as GIT_DIR and GIT_INDEX_FILE, and
# every git call it makes then reads or writes that repository instead of its
# own fixture. Each case hands such variables, or a throwaway global git config,
# to a child bash process that sources the harness, and asserts:
#
#   - none of the names `git rev-parse --local-env-vars` prints, nor
#     GIT_NAMESPACE, is still set (exp-001);
#   - GIT_CONFIG_GLOBAL is exported as /dev/null and GIT_CONFIG_NOSYSTEM as 1
#     (exp-002);
#   - the child's git writes to its own fixture leave the inherited repo's refs,
#     HEAD, index and local config byte-identical, and the fixture holds the
#     child's commit (exp-003).
#
# The variables reach the child through `env`, an external command, never
# through this process's environment: this suite sources the harness too, and a
# prefix on a bash function would not reach the child at all (codespace
# docs/coding-standards.md § 9.1). Each child first checks that it received
# them, so a case cannot pass because nothing was handed over.
#
# Every repo the suite builds, the inherited "outer" repo included, lives under
# the harness scratch dir (codespace docs/testing-standards.md § 4.2).

set -euo pipefail

command -v git >/dev/null 2>&1 || {
  printf 'FATAL: git is required and was not found on PATH\n' >&2
  exit 1
}

script_dir="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd -P "${script_dir}/.." && pwd)"

# The scratch dir, its single cleanup trap, the counters, assert_case and the
# summary line are shared with the sibling suites. The harness is also the code
# under test: each child process sources this same file.
harness="${repo_root}/tests/lib/bash-test-harness.sh"
[[ -f "$harness" ]] || {
  printf 'FATAL: shared test harness not found at %s\n' "$harness" >&2
  exit 1
}
# shellcheck source=SCRIPTDIR/lib/bash-test-harness.sh
source "$harness"

# A local identity for the fixture commits. Nothing real.
readonly FIXTURE_GIT_NAME="Bash Test Harness Tests"
readonly FIXTURE_GIT_EMAIL="bash-test-harness-tests@example.invalid"
readonly CHILD_COMMIT_SUBJECT="fixture: commit made by the child"

# The repository-selection variables, as git itself names them.
repo_vars_list=""
repo_vars_list="$(git rev-parse --local-env-vars)" || {
  printf 'FATAL: git rev-parse --local-env-vars failed\n' >&2
  exit 1
}
mapfile -t repo_vars <<< "$repo_vars_list"
if (( ${#repo_vars[@]} == 0 )) || [[ -z "${repo_vars[0]}" ]]; then
  printf 'FATAL: git rev-parse --local-env-vars printed no variable names\n' >&2
  exit 1
fi
repo_vars+=(GIT_NAMESPACE)

# plain_git <args> — git with every variable above removed and no global or
# system config. The suite builds and reads the outer repo through it, so what
# it observes does not depend on the harness under test.
unset_repo_vars=()
for name in "${repo_vars[@]}"; do
  unset_repo_vars+=(-u "$name")
done
plain_git() {
  env "${unset_repo_vars[@]}" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git "$@"
}

# The outer repo: the one an inherited GIT_DIR / GIT_INDEX_FILE selects.
outer="${scratch}/outer"
outer_git_dir="${outer}/.git"
plain_git init --quiet "$outer"
printf 'outer\n' > "${outer}/outer.txt"
plain_git -C "$outer" add outer.txt
plain_git -C "$outer" -c user.name="$FIXTURE_GIT_NAME" -c user.email="$FIXTURE_GIT_EMAIL" \
  commit --quiet -m "fixture: outer repo"

# Each child script reads its arguments as positional parameters after sourcing
# the harness, never from a variable it set before: the harness runs in the
# child's own shell and may assign any name.

# --- exp-001 -----------------------------------------------------------------

# $1 = harness, $2... = the names handed in.
readonly CHILD_REPORT_LEFT_SET='
  missing=()
  for name in "${@:2}"; do
    [[ -n "${!name+x}" ]] || missing+=("$name")
  done
  if (( ${#missing[@]} > 0 )); then
    printf "not handed to the child: %s\n" "${missing[*]}"
    exit 2
  fi
  source "$1"
  left_set=()
  for name in "${@:2}"; do
    if [[ -n "${!name+x}" ]]; then
      left_set+=("$name")
    fi
  done
  if (( ${#left_set[@]} > 0 )); then
    printf "still set after sourcing the harness: %s\n" "${left_set[*]}"
    exit 1
  fi
'

# Every name is handed to the child. The value is a path inside the outer repo;
# the case asserts only whether the name is still set after the harness is
# sourced.
inherited_repo_env=()
for name in "${repo_vars[@]}"; do
  inherited_repo_env+=("${name}=${outer_git_dir}")
done

assert_case "exp-001: none of the ${#repo_vars[@]} repository-selection variables is set after sourcing the harness" \
  0 "" \
  env "${inherited_repo_env[@]}" bash -c "$CHILD_REPORT_LEFT_SET" _ "$harness" "${repo_vars[@]}"

# --- exp-002 -----------------------------------------------------------------

# $1 = harness, $2 = the GIT_CONFIG_GLOBAL handed in, $3 = the variable to
# read, $4 = its expected exported value. `printenv` sees only what the child's
# own children would inherit.
readonly CHILD_REPORT_EXPORTED='
  if [[ "$(printenv GIT_CONFIG_GLOBAL)" != "$2" ]] || printenv GIT_CONFIG_NOSYSTEM >/dev/null; then
    printf "not handed to the child: GIT_CONFIG_GLOBAL=%s with GIT_CONFIG_NOSYSTEM unset\n" "$2"
    exit 2
  fi
  source "$1"
  actual="$(printenv "$3")" || actual="<not exported>"
  if [[ "$actual" != "$4" ]]; then
    printf "%s after sourcing the harness: %s, expected %s\n" "$3" "$actual" "$4"
    exit 1
  fi
'

global_config="${scratch}/global.gitconfig"
printf '[user]\n\tname = Throwaway Global\n\temail = throwaway-global@example.invalid\n' > "$global_config"

assert_case "exp-002: GIT_CONFIG_GLOBAL is exported as /dev/null after sourcing the harness" \
  0 "" \
  env -u GIT_CONFIG_NOSYSTEM GIT_CONFIG_GLOBAL="$global_config" \
  bash -c "$CHILD_REPORT_EXPORTED" _ "$harness" "$global_config" GIT_CONFIG_GLOBAL /dev/null

assert_case "exp-002: GIT_CONFIG_NOSYSTEM is exported as 1 after sourcing the harness" \
  0 "" \
  env -u GIT_CONFIG_NOSYSTEM GIT_CONFIG_GLOBAL="$global_config" \
  bash -c "$CHILD_REPORT_EXPORTED" _ "$harness" "$global_config" GIT_CONFIG_NOSYSTEM 1

# --- exp-003 -----------------------------------------------------------------

# $1 = harness, $2 = the outer git dir handed in as GIT_DIR, $3 = the fixture
# dir, $4 / $5 = the commit identity, $6 = the commit subject.
readonly CHILD_BUILD_FIXTURE='
  if [[ "${GIT_DIR-}" != "$2" || "${GIT_INDEX_FILE-}" != "$2/index" ]]; then
    printf "not handed to the child: GIT_DIR=%s GIT_INDEX_FILE=%s/index\n" "$2" "$2"
    exit 2
  fi
  source "$1"
  set -e
  git init --quiet "$3"
  printf "fixture\n" > "$3/fixture.txt"
  git -C "$3" add fixture.txt
  git -C "$3" config fixture.marker written-by-child
  git -C "$3" -c user.name="$4" -c user.email="$5" commit --quiet -m "$6"
'

# record_outer — print the outer repo's refs, HEAD, index bytes and local
# config.
record_outer() {
  printf '== refs\n'
  plain_git --git-dir="$outer_git_dir" --work-tree="$outer" for-each-ref
  printf '== HEAD\n'
  plain_git --git-dir="$outer_git_dir" --work-tree="$outer" rev-parse HEAD
  printf '== index\n'
  cksum < "${outer_git_dir}/index"
  printf '== local config\n'
  plain_git --git-dir="$outer_git_dir" --work-tree="$outer" config --local --list
}

fixture="${scratch}/fixture"
outer_before="${scratch}/outer.before"
outer_after="${scratch}/outer.after"
child_log="${scratch}/exp-003-child.log"

record_outer > "$outer_before"
child_rc=0
env GIT_DIR="$outer_git_dir" GIT_INDEX_FILE="${outer_git_dir}/index" \
  bash -c "$CHILD_BUILD_FIXTURE" _ "$harness" "$outer_git_dir" "$fixture" \
  "$FIXTURE_GIT_NAME" "$FIXTURE_GIT_EMAIL" "$CHILD_COMMIT_SUBJECT" \
  > "$child_log" 2>&1 || child_rc=$?
record_outer > "$outer_after"

# fixture_holds_child_commit — succeed when the fixture's HEAD is the child's
# commit; otherwise print what HEAD is and what the child reported.
fixture_holds_child_commit() {
  local subject=""
  subject="$(plain_git --git-dir="${fixture}/.git" log -1 --format=%s 2>&1)" || true
  if [[ "$subject" == "$CHILD_COMMIT_SUBJECT" ]]; then
    return 0
  fi
  printf 'fixture HEAD subject: %s\nchild exit %d, output: %s\n' "$subject" "$child_rc" "$(cat "$child_log")"
  return 1
}

assert_case "exp-003: the outer repo's refs, HEAD, index and local config are unchanged by the child's git writes" \
  0 "" \
  diff -u "$outer_before" "$outer_after"

assert_case "exp-003: the child's commit is in its own fixture" \
  0 "" \
  fixture_holds_child_commit

report_summary

#!/usr/bin/env bash
#
# Shared harness for this repo's bash check suites. It owns the scratch
# directory every fixture is built under, the single cleanup trap, the fixture
# versions and digests, the pass/fail counters, the case runner, and the summary
# line.
#
# It knows nothing about any individual check: `assert_case` takes the command
# to run as trailing arguments, so each suite resolves its own script under test
# and builds its own check-specific fixtures.
#
# SOURCE this file, never execute it — the scratch dir and the traps have to
# belong to the suite's own process. A suite sources it before its first git
# call, because it also clears the git environment the suite inherited (see
# "The inherited git environment" below).

# ONE cleanup handler for the suite process (codespace docs/coding-standards.md
# § 9.3 — a second `trap ... EXIT` at this scope would silently replace it).
# INT and TERM exit rather than clean up themselves, so the single EXIT handler
# is the only thing that removes the scratch dir.
scratch=""
cleanup() {
  [[ -n "$scratch" && -d "$scratch" ]] && rm -rf "$scratch"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

scratch="$(mktemp -d)"

# The inherited git environment. GIT_DIR and its siblings override the
# repository git would otherwise find from `-C <dir>` or the cwd, and git
# exports them to every hook (githooks(5)). A suite that inherited them would
# send its fixture git calls, and every script it runs, to that outer
# repository. So the suite process unsets every name `git rev-parse
# --local-env-vars` prints, read from the git that will run, plus GIT_NAMESPACE,
# which is not on that list but changes which refs a fetch or push through git's
# transport sees (gitnamespaces(7)). It also pins git to no global or system
# config, so an operator's own settings (commit signing, a global hooks path, a
# default branch name) cannot reach a fixture. Every child of the suite inherits
# both the unset names and the two pins.
#
# With no git on PATH, no git process can act on any repository and the list
# cannot be read, so the unsetting is skipped: suites that run no git do not
# need git installed.
if command -v git >/dev/null 2>&1; then
  git_repo_vars="$(git -C "$scratch" rev-parse --local-env-vars)" || {
    printf 'FATAL: git rev-parse --local-env-vars failed; the inherited git environment cannot be cleared\n' >&2
    exit 1
  }
  while IFS= read -r git_repo_var; do
    if [[ -n "$git_repo_var" ]]; then
      unset "$git_repo_var"
    fi
  done <<< "$git_repo_vars"
  unset git_repo_vars git_repo_var GIT_NAMESPACE
fi
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1

# The stand-in release pins the suites share: two versions and two image
# digests, declared here once (DECISIONS.md entry 18). None is a real store
# release. The versions sit in 0.0.x, below the store's first release, and the
# digests name no image. A suite spelled with a real release would be coupled to
# the release history. The pre-commit dangling-reference check would then read
# a scratch path such as `v<outgoing>/release-notes.txt` as a reference to the
# file scripts/prepare-release.sh deletes, and refuse the release commit
# (issue #26).
#
# `export` marks them as read beyond this file, by the suites that source it.
# That is the convention scripts/lib/repo-context.sh states for its own
# constants.
export FIXTURE_VERSION="0.0.0"
export FIXTURE_OTHER_VERSION="0.0.1"
export FIXTURE_DIGEST="sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
export FIXTURE_OTHER_DIGEST="sha256:fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"

failures=0
passes=0

# $1 = case description, $2 = expected exit (0 pass / 1 fail), $3 = substring
# expected in the combined output (empty to skip), $4... = the command to run.
assert_case() {
  local desc="$1" expected="$2" expect_substr="$3"
  shift 3
  local out="" rc=0
  out="$("$@" 2>&1)" || rc=$?

  if (( rc != expected )); then
    printf 'FAIL: %s — expected exit %d, got %d\n' "$desc" "$expected" "$rc" >&2
    printf '      output: %s\n' "$out" >&2
    failures=$(( failures + 1 ))
    return
  fi

  if [[ -n "$expect_substr" && "$out" != *"$expect_substr"* ]]; then
    printf 'FAIL: %s — exit %d correct, but output did not contain %q\n' "$desc" "$rc" "$expect_substr" >&2
    printf '      output: %s\n' "$out" >&2
    failures=$(( failures + 1 ))
    return
  fi

  printf 'PASS: %s\n' "$desc"
  passes=$(( passes + 1 ))
}

# redeclare_vendor_dir_name <fixture-context-lib> <prefix> — rewrite the ONE
# declaration of the vendored artefact directory name inside a fixture's own
# copy of scripts/lib/repo-context.sh.
#
# It exists so a case can require the script under test to FOLLOW the
# declaration rather than a spelling of its own. `vendor_dir_name` is compared
# against a directory found on disk as well as used to build the paths inside
# it, so a join re-inlined at any ONE of those sites leaves every fixture that
# spells the name the current way green — the drift would be invisible until a
# release read the wrong artefacts. A fixture that redeclares the name goes red
# the moment a site stops following it.
#
# This is repo-context knowledge shared by three suites rather than knowledge of
# any one check, which is why it lives beside the other shared machinery instead
# of being written out three times.
#
# A rewrite that matched nothing would turn every case built on it into a case
# that asserts nothing, so a marker that is not present exactly once is FATAL.
redeclare_vendor_dir_name() {
  local lib="$1" prefix="$2"
  local marker="printf 'v%s'"
  local occurrences=0
  occurrences="$(grep -cF "$marker" "$lib" || true)"
  if (( occurrences != 1 )); then
    printf 'FATAL: expected exactly one %q in %s, found %d\n' "$marker" "$lib" "$occurrences" >&2
    exit 1
  fi
  # A temp file plus a copy back, rather than `sed -i`, which is a GNU
  # extension.
  local rewritten="${lib}.redeclared"
  sed "s|printf 'v%s'|printf '${prefix}%s'|" "$lib" > "$rewritten"
  cat "$rewritten" > "$lib"
  rm -f "$rewritten"
}

# Last statement of every suite: print the tally and exit non-zero on failures.
report_summary() {
  printf '\n%d passed, %d failed\n' "$passes" "$failures"
  (( failures == 0 )) || exit 1
}

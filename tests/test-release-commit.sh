#!/usr/bin/env bash
#
# Regression suite: the commit a release bump makes passes this repo's own
# pre-commit hook (issue #26).
#
# scripts/release.sh deletes the vendored directory of the outgoing version and
# writes the directory of the incoming one. The pre-commit dangling-reference
# step (scripts/check-dangling-refs.sh, run by .githooks/pre-commit) then
# searches the tracked tree for each deleted file's shortest unique path suffix
# as a literal string. Any tracked file spelling that suffix refuses the release
# commit, so the bump cannot land without bypassing the hook.
#
# The suite is behavioural, not a source grep. It copies this repo's TRACKED
# files, as they stand in the working tree, into a fresh fixture git repo, makes
# the release commit there through the real hook, and asserts the hook accepts
# it. Whatever a future edit puts into the tree, the suite answers the one
# question that matters: can the next release commit be made?
#
# Reading the real tree is the point of this suite, not a leak of ambient state
# into it (codespace docs/testing-standards.md § 4): the defect lives in the
# tracked content, so the fixture is built from that content. The suite only
# READS the checkout; every write lands in the harness scratch dir.
#
# It names no version of its own. The current version is read from the single
# vendored directory and the next one is derived from it, so the suite follows
# each release rather than pinning one.

set -euo pipefail

command -v git >/dev/null 2>&1 || {
  printf 'FATAL: git is required and was not found on PATH\n' >&2
  exit 1
}

script_dir="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd -P "${script_dir}/.." && pwd)"

git -C "$repo_root" rev-parse --is-inside-work-tree >/dev/null 2>&1 || {
  printf 'FATAL: %s is not a git work tree; the tracked files cannot be listed\n' "$repo_root" >&2
  exit 1
}

readonly PRE_COMMIT_HOOK="${repo_root}/.githooks/pre-commit"
readonly CONTEXT_LIB_REL="scripts/lib/repo-context.sh"

[[ -f "$PRE_COMMIT_HOOK" ]] || {
  printf 'FATAL: pre-commit hook not found at %s\n' "$PRE_COMMIT_HOOK" >&2
  exit 1
}
[[ -f "${repo_root}/${CONTEXT_LIB_REL}" ]] || {
  printf 'FATAL: repo-context lib not found at %s\n' "${repo_root}/${CONTEXT_LIB_REL}" >&2
  exit 1
}

# The scratch dir, its single cleanup trap, the counters, assert_case and the
# summary line are shared with the sibling suites.
harness="${script_dir}/lib/bash-test-harness.sh"
[[ -f "$harness" ]] || {
  printf 'FATAL: shared test harness not found at %s\n' "$harness" >&2
  exit 1
}
# shellcheck source=SCRIPTDIR/lib/bash-test-harness.sh
source "$harness"

# A local identity for the fixture's commits. Nothing real.
readonly FIXTURE_GIT_NAME="Release Commit Tests"
readonly FIXTURE_GIT_EMAIL="release-commit-tests@example.invalid"

# copy_tracked_tree <src-repo> <dest-dir> — copy every file <src-repo> tracks,
# with its working-tree content, into <dest-dir>.
#
# `cp -P -p` keeps a symlink a symlink and keeps the mode bits. The `.claude/`
# entries are tracked symlinks into an untracked `.engine-context/` snapshot, so
# they dangle in the fixture; dereferencing them would fail, and copying their
# targets would put content in the fixture that the repo does not track. The
# step scripts the hook calls must stay executable, or the hook refuses the
# commit for that reason instead.
copy_tracked_tree() {
  local src="$1" dest="$2"
  local listing="${scratch}/tracked-files.list"
  git -C "$src" ls-files -z > "$listing" || {
    printf 'FATAL: could not list the files tracked in %s\n' "$src" >&2
    exit 1
  }
  local -a tracked=()
  mapfile -d '' -t tracked < "$listing"
  if (( ${#tracked[@]} == 0 )); then
    printf 'FATAL: %s tracks no files\n' "$src" >&2
    exit 1
  fi
  local rel=""
  for rel in "${tracked[@]}"; do
    mkdir -p "${dest}/$(dirname "$rel")"
    cp -P -p "${src}/${rel}" "${dest}/${rel}"
  done
}

# current_vendored_version <store> — print the version of the ONE vendored
# directory under the fixture's vendored root.
#
# The directory name is derived from a version by `vendor_dir_name` in the
# fixture's own repo-context.sh, and only there (INVARIANTS.md § Encapsulation).
# So the prefix is read from that function rather than spelled here, and the
# version found is accepted only if `vendor_dir_name` maps it back to the
# directory it was read from.
current_vendored_version() {
  local store="$1"
  local vendor_root="${store}/${VENDOR_REL_DIR}"
  local -a vendored_dirs=()
  local entry=""
  # A glob rather than `find -printf`, which is a GNU extension.
  shopt -s nullglob
  for entry in "${vendor_root}"/*/; do
    vendored_dirs+=("$(basename "$entry")")
  done
  shopt -u nullglob

  if (( ${#vendored_dirs[@]} != 1 )); then
    printf 'FATAL: expected exactly one vendored directory under %s/, found %d (%s)\n' \
      "$VENDOR_REL_DIR" "${#vendored_dirs[@]}" "${vendored_dirs[*]}" >&2
    exit 1
  fi

  local name="${vendored_dirs[0]}"
  local prefix=""
  prefix="$(vendor_dir_name "")"
  local version="${name#"$prefix"}"
  if [[ ! "$version" =~ ^${SEMVER_ERE}$ || "$(vendor_dir_name "$version")" != "$name" ]]; then
    printf 'FATAL: %s/%s/ is not a vendored directory name vendor_dir_name produces for any version\n' \
      "$VENDOR_REL_DIR" "$name" >&2
    exit 1
  fi
  printf '%s' "$version"
}

# next_minor_version <X.Y.Z> — print X.(Y+1).0, the shape of the next release.
next_minor_version() {
  local major="" minor=""
  IFS=. read -r major minor _ <<< "$1"
  printf '%s.%s.0' "$major" "$(( minor + 1 ))"
}

store="${scratch}/store"
mkdir -p "$store"
copy_tracked_tree "$repo_root" "$store"

# Every fixture git call below runs with no global or system git config, so an
# operator's own settings (commit signing, a global hooks path, a default
# branch name) cannot change what the hook is asked to accept.
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1

# The seed commit: the tree as tracked, on `main`. The hook is enabled only
# after it, so the seed is not itself a commit to `main` through the hook.
# `--force` adds a tracked file even if a .gitignore pattern also covers it, so
# the seed holds exactly the tracked set.
git init --quiet "$store"
git -C "$store" symbolic-ref HEAD refs/heads/main
git -C "$store" add --all --force
git -C "$store" -c user.name="$FIXTURE_GIT_NAME" -c user.email="$FIXTURE_GIT_EMAIL" \
  commit --quiet -m "fixture: the store as tracked"
git -C "$store" config core.hooksPath .githooks

# The vendored-directory naming comes from the fixture's own copy of the one
# declaration of it, never from a spelling in this file.
# shellcheck source=SCRIPTDIR/../scripts/lib/repo-context.sh
source "${store}/${CONTEXT_LIB_REL}"

current_version="$(current_vendored_version "$store")" || exit 1
next_version="$(next_minor_version "$current_version")"
current_rel="$(vendor_rel_path "$current_version")"
next_rel="$(vendor_rel_path "$next_version")"

# The tree scripts/release.sh leaves for the release commit: the outgoing
# vendored directory deleted, the incoming one written with both artefacts.
# The manifest and compose rewrites are left out: the dangling-reference step
# is driven by what the commit deletes, and the hook's other steps look only at
# staged agent files, settings inputs and env files.
git -C "$store" checkout --quiet -b "release-${next_version}"
git -C "$store" rm --quiet -r "$current_rel"
mkdir -p "${store}/${next_rel}"
printf 'Stub release notes for the release-commit suite.\n' > "${store}/${next_rel}/${VENDOR_NOTES_NAME}"
printf '{}\n' > "${store}/${next_rel}/${VENDOR_CONTRACT_NAME}"
git -C "$store" add "$next_rel"

# Exit 0 alone cannot tell "the hook accepted the commit" from "no hook ran":
# git skips a hook it cannot execute and still commits. So the case also
# requires the dangling-reference step's own success line, which only a run of
# that step prints.
assert_case "pre-commit accepts the release commit for ${next_version} that deletes ${current_rel}/" \
  0 "No dangling references found." \
  git -C "$store" -c user.name="$FIXTURE_GIT_NAME" -c user.email="$FIXTURE_GIT_EMAIL" \
  commit --quiet -m "chore(release): pin miner-fleet ${next_version}"

report_summary

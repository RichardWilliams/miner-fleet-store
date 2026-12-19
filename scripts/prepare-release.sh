#!/usr/bin/env bash
#
# Cut a store release for miner-fleet X.Y.Z.
#
# A release starts in miner-fleet, not here. Once that repo has published the
# image and the GitHub Release, the store-side procedure is two steps: create
# the release worktree, then run THIS script from inside it. The script
# resolves the digest from the registry, fetches the Release body and the
# deployment contract, asserts the contract against the current compose, and
# only then rewrites the pinned version, the image reference and the listing's
# release notes, commits them, and hands the operator the push. DEPLOY.md § 3
# documents both steps and keeps the equivalent hand-edit as the recovery path
# for when this script cannot run.
#
# IT RUNS IN THE RELEASE WORKTREE AND NEVER MOVES A BRANCH. The release branch,
# `release_branch_name` in scripts/lib/release-context.sh, exists before the
# script runs, in its own linked worktree that the operator created from the
# remote's default branch. The script contains no command that creates,
# deletes or switches a branch or a worktree. Before it fetches anything it
# refuses two checkouts: the repo's main checkout, which stays on its default
# branch, and a checkout on any branch but the one derived from `--issue` and
# the version. DECISIONS.md entry 19 records why.
#
# WHAT IT DOES. The body below is divided into numbered steps and THESE ARE
# THOSE NUMBERS, so a reference here lands on the section it names rather than
# on a parallel numbering of its own. Each step's reasoning sits at that step;
# the decisions behind them are in DECISIONS.md.
#
#   1      Resolve the multi-arch INDEX digest from the registry, reading the
#          top-level `Digest:` line rather than the indented per-platform
#          entries under `Manifests:` (entry 4).
#   2      Fetch the upstream Release body. A missing Release, an empty body or
#          a `gh` failure stops the run (entry 10).
#   3      Refuse markdown in that body — `**`, a `[text](url)` link, or a
#          leading `#` — and refuse a body the folded-scalar emitter cannot
#          represent faithfully (entry 11).
#   4      Fetch `deploy/contract.json` at tag `vX.Y.Z`.
#   5      Refuse either staged artefact carrying one of the four credential
#          shapes declared in `scripts/lib/secret-patterns.sh`. That set is the
#          whole of what it looks for, so a secret carrying none of those
#          prefixes is not covered (entry 15).
#   6      Assert the contract against the current compose.
#   7      Write the bump.
#   8      Re-run every gate in `RELEASE_GATES` against what was written.
#   9-10   Commit, and stop — printing the commands the operator runs next,
#          without pushing and without opening a PR (entry 16).
#
# Steps 1-6 all complete before step 7 writes anything, which is what leaves the
# tree as it was when a run refuses. The guard further down keeps that true
# across a crashed previous run.
#
# VENDOR-AT-BUMP-TIME. The two networked reads happen HERE, once, on the
# operator's machine where `gh`, `docker` and the network exist. Both artefacts
# are committed under `upstream/vX.Y.Z/` and the push-time gates compare against
# those copies textually. The version-encoded directory name is the staleness
# guard. DECISIONS.md entry 13 carries the policy and its limits.
#
# RESUMABLE, off real artefacts rather than off anything this script wrote down
# on a previous run. Re-running for the same version after a mid-sequence
# failure rewrites the same files with the same content, so the index has
# nothing new to record and no second commit is made; and it asks GitHub itself
# whether a PR is already open for the branch, printing the push alone and
# naming that PR when there is one.
#
# usage: bash scripts/prepare-release.sh --repo <abs-path> --issue <N> X.Y.Z
#
# --repo is REQUIRED, and it is asserted, never trusted. The repo root stays
# derived from this script's own BASH_SOURCE, and --repo must resolve to that
# same directory or the run is refused before anything is fetched or written.
# Run from the release worktree, both name that worktree. The flag is kept so
# the operator's command and a Claude session's command are one command, and
# because it is asserted it can never point this script at another checkout.
# No codespace push gate reads it: this script does not push, so none fires on
# its invocation (DECISIONS.md entry 20). DECISIONS.md entry 16 records the
# contract and its precedent.
#
# --issue is REQUIRED: the release's own tracking issue, a positive integer. It
# names the release branch the checkout must be on, and the PR the hand-off
# composes closes it.
#
# Environment: RELEASE_REMOTE overrides the git remote named in the push command
# this script hands back; with it unset the first configured remote is used.
# Neither the remote name nor the default branch is hardcoded.

set -euo pipefail

# This script's own location anchors the repo root, so it behaves the same from
# the repo root, from a worktree, or from an absolute path.
script_dir="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_root="$(cd -P "${script_dir}/.." && pwd)"

# fail() is shared with this repo's gates — see scripts/lib/check-common.sh.
source "${script_dir}/lib/check-common.sh"
# The GitHub coordinates, the registry coordinate, the shared paths and the
# patterns derived from them are declared once — see scripts/lib/repo-context.sh
# and INVARIANTS.md § Encapsulation.
source "${script_dir}/lib/repo-context.sh"
# The gates a release is verified by (RELEASE_GATES), the one rendering of that
# list this script's hand-off prints (render_gate_list) and the form this script
# is invoked in (RELEASE_DRIVER_INVOCATION) are the release procedure's own
# knowledge rather than a coordinate, so they are declared in the domain-scoped
# sibling that same invariant provides for — see scripts/lib/release-context.sh.
source "${script_dir}/lib/release-context.sh"
# The credential shapes this repo refuses to publish, and the scan itself, are
# shared with scripts/check-secret-leak.sh — see scripts/lib/secret-patterns.sh.
source "${script_dir}/lib/secret-patterns.sh"

# This script's usage line, built from the invocation form the release-context
# library declares. Every argument refusal below quotes it, the digest
# refusal's example is built from the same form, and
# tests/test-prepare-release.sh asserts the header's usage line and these
# refusals against a literal of it.
readonly USAGE_LINE="usage: ${RELEASE_DRIVER_INVOCATION} X.Y.Z"

readonly HELPER="${script_dir}/lib/manifest_data.py"

# POSIX ERE only — no \d, \s or \b (INVARIANTS.md § Tool invocation correctness).
# Anchored at line start, which is the entire reason the indented `Manifests:`
# entries in the inspect output can never be read as the index digest.
readonly TOP_LEVEL_DIGEST_ERE="^Digest:[[:space:]]+${DIGEST_ERE}[[:space:]]*$"

# The verified finding this script refuses markdown on. Stated once, quoted by
# each of the three refusals.
readonly MARKDOWN_RATIONALE="Umbrel's Markdown component short-circuits for community app stores: on a /community-app-store page it renders the raw string in a plain whitespace-pre-line div and bypasses react-markdown entirely, so '**' renders as literal asterisks, a [text](url) link as literal brackets and parens, and a leading '#' as literal hashes. The updates dialog renders the SAME string through the same component but keys on the CURRENT route, so opened from outside /community-app-store it DOES render markdown. Two surfaces, two results — plain prose is the only spelling correct on both (DECISIONS.md entry 11). Edit the Release body upstream, then re-run."

# --- guards: CLI, then work tree, then files ---------------------------------

for tool in docker gh git python3; do
  command -v "$tool" >/dev/null 2>&1 \
    || fail "${tool} not found on PATH; the release driver needs it (the push-time gates do not — see DECISIONS.md entry 13)"
done

git -C "$repo_root" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
  || fail "${repo_root} is not a git work tree; the release driver commits on a release branch"

# The remote is resolved HERE, with the other guards, because the only thing this
# script does with it is NAME it in the push command it hands back at the end. An
# unresolvable remote is therefore a guard failure like any other, caught before
# a byte is fetched rather than after the tree has been rewritten and committed.
remote="${RELEASE_REMOTE:-}"
if [[ -z "$remote" ]]; then
  remote="$(git -C "$repo_root" remote | head -n 1)"
fi
[[ -n "$remote" ]] || fail "no git remote is configured, so the release branch has nowhere to be pushed; set RELEASE_REMOTE or add a remote"

manifest="${repo_root}/${MANIFEST_REL_PATH}"
compose="${repo_root}/${COMPOSE_REL_PATH}"
[[ -f "$HELPER" ]] || fail "shared manifest parser not found at ${HELPER}"
[[ -f "$manifest" ]] || fail "app manifest not found at ${manifest}"
[[ -f "$compose" ]] || fail "compose file not found at ${compose}"
for gate in "${RELEASE_GATES[@]}"; do
  [[ -f "${script_dir}/${gate}.sh" ]] || fail "gate script not found at ${script_dir}/${gate}.sh"
done

# --- the arguments: an asserted --repo, an issue number, and a version -------

repo_arg=""
issue=""
issue_given=0
version=""
while (( $# > 0 )); do
  case "$1" in
    --repo)
      [[ -z "$repo_arg" ]] || fail "--repo given more than once. ${USAGE_LINE}"
      [[ $# -ge 2 && -n "$2" ]] || fail "--repo requires a value. ${USAGE_LINE}"
      repo_arg="$2"
      shift 2
      ;;
    --issue)
      (( issue_given == 0 )) || fail "--issue given more than once. ${USAGE_LINE}"
      [[ $# -ge 2 && -n "$2" ]] || fail "--issue requires a value. ${USAGE_LINE}"
      issue_given=1
      issue="$2"
      shift 2
      ;;
    -*)
      fail "unrecognised option '$1': the driver takes only --repo <abs-path>, --issue <N> and one version. ${USAGE_LINE}"
      ;;
    *)
      [[ -z "$version" ]] || fail "unexpected argument '$1': the driver takes exactly one version. ${USAGE_LINE}"
      version="$1"
      shift
      ;;
  esac
done

[[ -n "$repo_arg" ]] || fail "--repo is required. ${USAGE_LINE}"
[[ "$repo_arg" == /* ]] || fail "--repo must be an absolute path: ${repo_arg}. ${USAGE_LINE}"
[[ -d "$repo_arg" ]] || fail "--repo path does not exist or is not a directory: ${repo_arg}. ${USAGE_LINE}"
resolved_repo_arg="$(cd -P "$repo_arg" && pwd)" \
  || fail "--repo path cannot be entered: ${repo_arg}. ${USAGE_LINE}"
[[ "$resolved_repo_arg" == "$repo_root" ]] \
  || fail "--repo (${repo_arg}) resolves to ${resolved_repo_arg}, which does not match the repo this script runs from (${repo_root}). The flag is asserted against the script's own BASH_SOURCE-derived location and never trusted on its own. ${USAGE_LINE}"

# --- never the main checkout ---------------------------------------------------
#
# A release is cut in its own linked worktree, never in the repo's main
# checkout, which stays on its default branch (DECISIONS.md entry 19). The main
# checkout is the one whose git dir IS the common git dir; a linked worktree has
# a git dir of its own under the common one. Both are asked for as absolute
# paths, so the comparison does not depend on where git was run from.
#
# The answer is checked for its shape before it is compared, and anything but
# exactly two absolute paths is a refusal. A git older than 2.31 does not know
# `--path-format` and echoes it back as a line of its own, and two values that
# can never be equal would otherwise let the main checkout through.
#
# This refusal comes before the --issue and version checks below, so a run from
# the main checkout is pointed at the worktree step whatever else is wrong with
# its arguments. Its message prints the branch's shape from the one function
# that derives it, with placeholders in place of the issue and the version.
if ! git_dirs="$(git -C "$repo_root" rev-parse --path-format=absolute --git-dir --git-common-dir)"; then
  fail "git could not report the git directories of ${repo_root}, so the driver cannot tell whether it is running in the main checkout"
fi
own_git_dir="$(printf '%s\n' "$git_dirs" | sed -n '1p')"
common_git_dir="$(printf '%s\n' "$git_dirs" | sed -n '2p')"
extra_git_dir_lines="$(printf '%s\n' "$git_dirs" | sed -n '3,$p')"
if [[ "$own_git_dir" != /* || "$common_git_dir" != /* || -n "$extra_git_dir_lines" ]]; then
  fail "git did not report two absolute git directories for ${repo_root}, so the driver cannot tell whether it is running in the main checkout. It answered:

${git_dirs}

The driver asks for them with 'git rev-parse --path-format=absolute', which needs git 2.31 or later. Nothing has been fetched or written."
fi
if [[ "$own_git_dir" == "$common_git_dir" ]]; then
  branch_shape="$(release_branch_name '<N>' 'X.Y.Z')"
  fail "${repo_root} is this repo's main checkout, and a release is never cut there: the main checkout stays on its default branch (DECISIONS.md entry 19). Nothing has been fetched or written. Cut the release in its own worktree, in two steps (DEPLOY.md § 3):

  1. Create the release worktree on ${branch_shape}, where <N> is the release's tracking issue. In a codespace session, run the codespace's scripts/worktree-new.sh --repo ${repo_root} --branch ${branch_shape}. On a machine without a codespace, DEPLOY.md § 3 gives the plain git equivalent.
  2. Run the driver from inside that worktree, with --repo naming it: ${RELEASE_DRIVER_INVOCATION} X.Y.Z"
fi

[[ "$issue_given" -eq 1 ]] || fail "--issue is required. ${USAGE_LINE}"
[[ "$issue" =~ ^[1-9][0-9]*$ ]] \
  || fail "--issue must be a positive integer, the release's tracking issue: '${issue}'. ${USAGE_LINE}"

[[ -n "$version" ]] || fail "no version given. ${USAGE_LINE}"
if [[ "$version" == *"@"* || "$version" == *"sha256:"* ]]; then
  fail "'${version}' carries an image digest. This script never accepts a digest as an argument and never reads one from a file the upstream repo produced — it resolves the multi-arch index digest from the registry itself (DECISIONS.md entry 4). Pass the semver alone, in the form: ${RELEASE_DRIVER_INVOCATION} X.Y.Z"
fi
[[ "$version" =~ ^${SEMVER_ERE}$ ]] || fail "'${version}' is not a semver of the form X.Y.Z. ${USAGE_LINE}"

# --- only on the derived release branch --------------------------------------
#
# The checkout must already be on the branch this release is cut on. The driver
# never creates or switches one, so a checkout on the default branch, on another
# release's branch, or on this release's branch under a different --issue is
# refused here, before anything is fetched or written (DECISIONS.md entry 19).
branch="$(release_branch_name "$issue" "$version")"
if found_branch="$(git -C "$repo_root" symbolic-ref --quiet --short HEAD)"; then
  found_description="branch ${found_branch}"
else
  found_description="a detached HEAD"
fi
if [[ "$found_description" != "branch ${branch}" ]]; then
  fail "a release of ${version} for issue #${issue} is cut on branch ${branch}, but ${repo_root} has ${found_description} checked out. The driver never creates or switches a branch. Nothing has been fetched or written. Run it from the worktree on ${branch}, creating that worktree first as DEPLOY.md § 3 describes, or pass the --issue the worktree you are in was created for."
fi

# --- the tree this run is about to write must start clean --------------------
#
# The refusals in steps 5 and 6 each end by telling the operator the working
# tree is exactly as it was. That sentence is true of THIS run's own writes by
# construction — nothing is written before them — but it is a claim about the
# TREE, and the tree is only untouched if it was clean when this run started.
#
# A previous run killed between the tree write (step 7) and the commit (step 9)
# leaves a bump sitting uncommitted. Without this guard a retry that then failed
# early would print "nothing has been written — the working tree is exactly as
# it was" over the top of those leftovers, which is false about the tree the
# operator is looking at, and the retry would go on to write over them without
# noticing.
#
# The guard makes the claim true by construction rather than narrowing the
# claim to match what the code happened to do. It is scoped to the three paths
# this driver writes: unrelated dirt elsewhere in the repo is not its business.
dirty="$(git -C "$repo_root" status --porcelain -- \
  "$VENDOR_REL_DIR" "$MANIFEST_REL_PATH" "$COMPOSE_REL_PATH")"
if [[ -n "$dirty" ]]; then
  fail "the release driver writes ${VENDOR_REL_DIR}/, ${MANIFEST_REL_PATH} and ${COMPOSE_REL_PATH}, and they are not clean:

${dirty}

This driver refuses to write over an uncommitted change it cannot account for — a run interrupted between writing the tree and committing it leaves exactly this state, and re-running blindly would bury it.

The lines above are git's own status markers, and they are what to read: '??' is a file this driver wrote and never committed, ' M' a modified tracked file, ' D' a tracked file it removed. No single inspection command covers both halves of that — 'git diff' is silent on untracked paths — so judge it from the markers themselves. If it is a complete bump left by an interrupted run, commit it; if it is unwanted, discard the tracked paths with 'git -C ${repo_root} restore --source=HEAD --staged --worktree -- <path>' and delete the untracked ones. Then re-run."
fi

# --- staging ------------------------------------------------------------------
#
# Everything fetched lands here first. The tree is written only after the
# credential refusal and the contract assertion have both passed, which — with
# the cleanliness guard above — is what makes "a refusal leaves the tree
# untouched" literally true rather than merely intended.
#
# ONE cleanup handler for this scope (codespace docs/coding-standards.md § 9.3 —
# a second `trap ... EXIT` here would silently replace it). INT and TERM exit so
# the single EXIT handler stays the only thing that removes the staging dir.
staging=""
cleanup() {
  if [[ -n "$staging" && -d "$staging" ]]; then
    rm -rf "$staging"
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

staging="$(mktemp -d)"
staged_notes="${staging}/${VENDOR_NOTES_NAME}"
staged_contract="${staging}/${VENDOR_CONTRACT_NAME}"

# --- 1. resolve the index digest from the registry ---------------------------

printf 'release: resolving the index digest for %s:%s\n' "$UPSTREAM_IMAGE" "$version"
if ! docker buildx imagetools inspect "${UPSTREAM_IMAGE}:${version}" \
     > "${staging}/inspect.out" 2> "${staging}/inspect.err"; then
  fail "docker buildx imagetools inspect ${UPSTREAM_IMAGE}:${version} failed: $(cat "${staging}/inspect.err")"
fi

digest_matches="$(grep -cE "$TOP_LEVEL_DIGEST_ERE" "${staging}/inspect.out" || true)"
if (( digest_matches != 1 )); then
  fail "expected exactly one top-level 'Digest:' line in the inspect output for ${UPSTREAM_IMAGE}:${version}, found ${digest_matches}. The index digest is the ONLY value this script pins; the indented entries under 'Manifests:' are per-platform manifests and are never used (DECISIONS.md entry 4)."
fi
digest="$(grep -E "$TOP_LEVEL_DIGEST_ERE" "${staging}/inspect.out" \
  | sed -E 's/^Digest:[[:space:]]+//; s/[[:space:]]*$//')"
printf 'release: index digest %s\n' "$digest"

# --- 2. fetch the upstream Release body --------------------------------------

printf 'release: fetching the %s Release body for v%s\n' "$UPSTREAM_REPO_SLUG" "$version"
if ! gh release view "v${version}" --repo "$UPSTREAM_REPO_SLUG" --json body -q .body \
     > "$staged_notes" 2> "${staging}/release.err"; then
  fail "gh release view v${version} --repo ${UPSTREAM_REPO_SLUG} failed: $(cat "${staging}/release.err"). A missing Release is a hard failure: the listing's releaseNotes is a copy of the Release and is never authored here (DECISIONS.md entry 10). Publish the Release upstream, then re-run."
fi
if [[ ! -s "$staged_notes" ]]; then
  fail "the ${UPSTREAM_REPO_SLUG} Release v${version} has an empty body. There is no fall-through to hand-written text (DECISIONS.md entry 10) — write the Release body upstream, then re-run."
fi

# --- 3. refuse markdown -------------------------------------------------------

if grep -qF '**' "$staged_notes"; then
  fail "the v${version} Release body contains '**' (bold markdown). ${MARKDOWN_RATIONALE}"
fi
if grep -qE '\[[^]]+\]\([^)]+\)' "$staged_notes"; then
  fail "the v${version} Release body contains a [text](url) markdown link. ${MARKDOWN_RATIONALE}"
fi
if grep -qE '^#' "$staged_notes"; then
  fail "the v${version} Release body contains a line beginning with '#' (a markdown heading). ${MARKDOWN_RATIONALE}"
fi

# The body must also be something the folded-scalar emitter can represent. This
# runs against the staged copy, so a body carrying a tab, a CRLF ending or
# trailing whitespace fails before the tree is touched rather than after.
emitter_check="$(python3 "$HELPER" round-trip "$staged_notes" "$NOTES_BLOCK_INDENT" 2>&1 >/dev/null)" \
  || fail "the v${version} Release body cannot be written as a YAML folded scalar: ${emitter_check}"

# --- 4. fetch the deployment contract AT THE PINNED TAG ----------------------

printf 'release: fetching %s at tag v%s\n' "$UPSTREAM_CONTRACT_PATH" "$version"
if ! gh api -H "Accept: application/vnd.github.raw" \
     "repos/${UPSTREAM_REPO_SLUG}/contents/${UPSTREAM_CONTRACT_PATH}?ref=v${version}" \
     > "$staged_contract" 2> "${staging}/contract.err"; then
  fail "could not fetch ${UPSTREAM_CONTRACT_PATH} from ${UPSTREAM_REPO_SLUG} at tag v${version}: $(cat "${staging}/contract.err"). The contract is read at the PINNED TAG, never at main and never at an unpinned ref — a tag whose tree carries no contract cannot be pinned by this store."
fi
if [[ ! -s "$staged_contract" ]]; then
  fail "${UPSTREAM_CONTRACT_PATH} at ${UPSTREAM_REPO_SLUG} tag v${version} is empty"
fi

# --- 5. refuse a credential in either staged artefact ------------------------
#
# BOTH artefacts, not just the Release body. The contract is JSON generated
# upstream, but its `documentation.*` fields are free prose a human writes, and
# until this check existed it was copied into the tree verbatim with no content
# check of any kind.
#
# WHY THIS CHECK ALSO EXISTS AS A PUSH-TIME GATE. This one runs where the text
# ENTERS the tree; `scripts/check-secret-leak.sh` runs where the tree becomes
# PUBLIC. A control at only one of those leaves the other open: a hand edit made
# by DEPLOY.md § 3.1's recovery path never reaches this script at all, and it
# satisfies `check-release-notes-drift.sh` as long as it changes the manifest and
# the vendored copy together. Both places, one definition of the shapes
# (scripts/lib/secret-patterns.sh). See that gate's header and DECISIONS.md
# entry 15 for the full reasoning.
#
# It runs HERE, on the staged copies, rather than only in the post-write
# verification below, so a refusal leaves the working tree exactly as it was —
# the same ordering rule the contract assertion follows. A credential written
# into the tree and only then refused would already be sitting in the checkout.

staged_category=""
if ! secret_scan_file staged_category "$staged_notes"; then
  fail "the v${version} Release body contains ${staged_category}. ${SECRET_LEAK_RATIONALE} Nothing has been written — the working tree is exactly as it was. Edit the Release body upstream, then re-run."
fi
if ! secret_scan_file staged_category "$staged_contract"; then
  fail "${UPSTREAM_CONTRACT_PATH} at ${UPSTREAM_REPO_SLUG} tag v${version} contains ${staged_category}. ${SECRET_LEAK_RATIONALE} Nothing has been written — the working tree is exactly as it was. Correct the contract upstream, re-tag, then re-run."
fi

# --- 6. assert the contract BEFORE any file is written -----------------------

printf 'release: asserting the v%s deployment contract against the current compose\n' "$version"
if ! bash "${script_dir}/check-deploy-contract.sh" --contract "$staged_contract" --compose "$compose"; then
  fail "the v${version} deployment contract is not satisfied by the current ${COMPOSE_REL_PATH}. NOTHING has been written — the working tree is exactly as it was. Reconcile the compose with the contract (this repo asserts against the contract and never generates from it, DECISIONS.md entry 12), then re-run."
fi

# --- 7. write the tree --------------------------------------------------------

vendor_root="${repo_root}/${VENDOR_REL_DIR}"
mkdir -p "$vendor_root"
# Every previous vendored version directory goes, so exactly one survives and
# the gates' staleness guard has one answer to read.
shopt -s nullglob
for previous in "${vendor_root}"/*/; do
  rm -rf "$previous"
done
shopt -u nullglob

vendor_dir="${repo_root}/$(vendor_rel_path "$version")"
mkdir -p "$vendor_dir"
cp "$staged_notes" "${vendor_dir}/${VENDOR_NOTES_NAME}"
cp "$staged_contract" "${vendor_dir}/${VENDOR_CONTRACT_NAME}"
chmod 644 "${vendor_dir}/${VENDOR_NOTES_NAME}" "${vendor_dir}/${VENDOR_CONTRACT_NAME}"

set_scalar_out="$(python3 "$HELPER" set-scalar "$manifest" version "$version" 2>&1)" \
  || fail "$set_scalar_out"
set_block_out="$(python3 "$HELPER" set-block "$manifest" releaseNotes "${vendor_dir}/${VENDOR_NOTES_NAME}" "$NOTES_BLOCK_INDENT" 2>&1)" \
  || fail "$set_block_out"

# The image reference carries the tag AND the digest, and both halves move
# together (DECISIONS.md entry 3). COMPOSE_IMAGE_ERE is the whole-line pattern
# for that reference, declared in scripts/lib/repo-context.sh and shared with
# check-version-drift — the gate that reads the tag back out matches on exactly
# the pattern this rewrite emits.
image_matches="$(grep -cE "$COMPOSE_IMAGE_ERE" "$compose" || true)"
if (( image_matches != 1 )); then
  fail "expected exactly one pinned '${UPSTREAM_IMAGE}' image line in ${COMPOSE_REL_PATH}, found ${image_matches}; cannot determine which to rewrite"
fi
# A temp file plus a copy back, rather than `sed -i`, which is a GNU extension.
# \1 is the line through to the image name and \3 is whatever trailed the
# digest, so a comment beside the pin survives the rewrite untouched.
sed -E "s|${COMPOSE_IMAGE_ERE}|\\1:${version}@${digest}\\3|" "$compose" > "${staging}/compose.out"
cat "${staging}/compose.out" > "$compose"

printf 'release: wrote version %s, image tag %s and digest %s\n' "$version" "$version" "$digest"

# --- 8. verify the written tree ----------------------------------------------

printf 'release: re-running the gates against the written tree\n'
for gate in "${RELEASE_GATES[@]}"; do
  bash "${script_dir}/${gate}.sh" \
    || fail "post-write verification failed: ${gate}.sh does not pass against the tree this run just wrote. The tree is on branch ${branch} and nothing has been committed."
done

# --- 9. commit, and stop short of the push -----------------------------------
#
# The driver COMMITS and STOPS. It does not push, and it does not open the PR.
# That boundary is a recorded decision rather than a missing step: no push-time
# gate fires on this script's invocation, and the commit below does not exist
# until this script makes it. A push issued from in here would therefore carry a
# SHA no gate had seen, verified by the gates re-run in step 8 and by none of
# `.local-ci.yml`'s test suites. The operator runs the push, where every gate
# evaluates the actual commit (DECISIONS.md entry 16, and INVARIANTS.md § Local
# CI Equivalence, which is the system-wide rule that decides it). This script's
# name stays outside the basename the codespace reserves for release drivers
# that push, so it must never gain a push; tests/test-prepare-release.sh pins
# that behaviourally (DECISIONS.md entry 20).
#
# The re-run case is decided by reading the index against HEAD — a real artefact,
# never a state file this script wrote on a previous run.

git -C "$repo_root" add --all -- \
  "$VENDOR_REL_DIR" "$MANIFEST_REL_PATH" "$COMPOSE_REL_PATH"

if git -C "$repo_root" diff --cached --quiet; then
  printf 'release: the tree already matches %s; no new commit needed\n' "$version"
else
  git -C "$repo_root" commit -m "chore(release): pin miner-fleet ${version}"
fi

# --- 10. hand back the commands the operator runs next -----------------------
#
# Whether a PR is already open is read from GitHub itself, which is the artefact
# that actually decides it. A re-run after the operator has opened one prints the
# push alone and names that PR, so a resumed release is never handed an
# invitation to open a second.

existing_pr="$(gh pr list --repo "$STORE_REPO_SLUG" --head "$branch" --state open \
  --json number -q '.[0].number' 2>&1)" \
  || fail "gh pr list --repo ${STORE_REPO_SLUG} --head ${branch} failed: ${existing_pr}"

# An UNQUOTED heredoc, so this run's own values interpolate. The backticks are
# escaped because they are prose in the body, not command substitution here; the
# gate sentence is the one part built rather than written (render_gate_list).
pr_body="$(cat <<PR_BODY
Closes #${issue}

Pins ${UPSTREAM_IMAGE}:${version}@${digest}.

The digest is the multi-arch INDEX digest read from the registry's top-level \`Digest:\` line, never a per-platform manifest digest (DECISIONS.md entry 4).

\`releaseNotes\` is the ${UPSTREAM_REPO_SLUG} Release body for v${version}, fetched and vendored at \`$(vendor_rel_path "$version" "$VENDOR_NOTES_NAME")\` — it is never authored here (DECISIONS.md entry 10).

The deployment contract at tag v${version} was asserted against \`${COMPOSE_REL_PATH}\` before any file was written, and is vendored at \`$(vendor_rel_path "$version" "$VENDOR_CONTRACT_NAME")\`.

Verified after the write by $(render_gate_list).
PR_BODY
)"

printf '\nrelease: %s is committed on branch %s. NOTHING has been pushed.\n' "$version" "$branch"
printf 'release: run the push yourself, so every push-time gate evaluates this commit (DECISIONS.md entry 16):\n\n'
printf '  git -C %q push --set-upstream %q %q\n\n' "$repo_root" "$remote" "$branch"

if [[ -n "$existing_pr" ]]; then
  printf 'PR #%s is already open for %s — the push updates it in place, so do not open a second one.\n' \
    "$existing_pr" "$branch"
else
  cat <<NEXT
Then open the PR:

  gh pr create --repo ${STORE_REPO_SLUG} --head ${branch} \\
    --title "chore(release): pin miner-fleet ${version} (#${issue})" \\
    --body "\$(cat <<'PR_BODY'
${pr_body}
PR_BODY
)"
NEXT
fi

printf '\nrelease: done — %s prepared on branch %s, ready for the push above\n' "$version" "$branch"

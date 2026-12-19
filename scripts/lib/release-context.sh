#!/usr/bin/env bash
#
# The release procedure's own knowledge: the fail-closed gates a release bump is
# verified by, the one rendering of that list the driver's hand-off prints, the
# branch a release is cut on, and the form the release driver is invoked in.
#
# A SIBLING of scripts/lib/repo-context.sh, not a part of it. THAT FILE'S HEADER
# OWNS the coordinate-versus-procedure split, the INVARIANTS.md § Encapsulation
# text behind it, and the clause providing for this file — read it there rather
# than here. Restating it in both places would be two copies of one rationale,
# free to drift, in a pair of files whose whole subject is not doing that.
#
# What is true of THIS file and nowhere else: it declares no coordinate and
# READS none, so it sources nothing. Every value below is a gate-script
# basename, the release branch's name or the driver's invocation form, and a
# `source` of repo-context.sh
# would bind a dependency no line uses. A consumer needing both sources both —
# scripts/prepare-release.sh and scripts/check-release-notes-drift.sh do, and so
# does DEPLOY.md § 3.1's hand path.
#
# Its file conventions are repo-context.sh's, for the reasons stated there:
# source it and never execute it (mode 644), and its assignments are plain
# rather than `readonly`.

# --- The gates a release is verified by --------------------------------------

# The fail-closed gates a release bump is verified by, named ONCE. The release
# driver guards their existence before it fetches anything and re-runs every one
# of them against the tree it just wrote; the hand-off it prints names them in
# its PR body; DEPLOY.md § 3.1's hand path sources this file and loops over the
# same array; and tests/test-prepare-release.sh copies exactly these gates into
# every fixture it builds.
#
# The list lived in scripts/prepare-release.sh until a second, hand-written copy
# of it in that script's own PR body drifted: the body named three gates while
# the array ran four, having missed check-secret-leak.sh when that gate was
# added. A driver can be sourced by nothing, so a doc or a suite that wanted the
# list had no choice but to spell it out again. Declaring it in a sourceable
# library is what lets every consumer READ it instead
# (INVARIANTS.md § Encapsulation).
#
# Two sites still name these gates and can read neither this array nor anything
# derived from it, so each is held true by its own mechanism rather than by care:
#
#   - `.local-ci.yml` runs each gate as its own named step with its own timeout
#     and its own rationale, and runs the repo's test suites besides. It is the
#     operator-authored CI step set (INVARIANTS.md § Local CI Equivalence) rather
#     than a copy of this list, and YAML can source nothing.
#     tests/test-prepare-release.sh asserts that every entry here has a step
#     there, so a gate added to this array and forgotten there goes red instead
#     of running at bump time and never at push time.
#   - DEPLOY.md § 3.1 step 5's prose names two of them individually, to say why
#     the SET has to be run together rather than to enumerate the set. Adding a
#     gate here does not date it.
RELEASE_GATES=(
  check-version-drift
  check-release-notes-drift
  check-deploy-contract
  check-secret-leak
)

# --- The one rendering of that list ------------------------------------------

# render_gate_list — the declared gates as one backticked English list.
#
# The driver's hand-off PR body has to name the gates the run verified with, and
# a sentence typed beside RELEASE_GATES is a second copy of it in prose. The
# copy this replaced had already drifted, in the same way and for the same
# reason the array's own history above records. Building the sentence from the
# array removes the second copy — change the array and the sentence moves with
# it (INVARIANTS.md § Encapsulation).
#
# It sits beside the array rather than in the driver because it renders that
# array and nothing else, and because a function declared in the driver can be
# read by no other consumer — the same property that kept the array itself out
# of every consumer's reach until it was declared somewhere sourceable.
render_gate_list() {
  local rendered="" index=0
  local last=$(( ${#RELEASE_GATES[@]} - 1 ))
  for (( index = 0; index <= last; index++ )); do
    if (( index == last && index > 0 )); then
      rendered+=" and "
    elif (( index > 0 )); then
      rendered+=", "
    fi
    rendered+="\`${RELEASE_GATES[index]}.sh\`"
  done
  printf '%s' "$rendered"
}

# --- The branch a release is cut on ------------------------------------------

# release_branch_name <issue> <version> — the branch a release of <version>,
# tracked by issue <issue>, is cut on: `chore-<issue>-release-<version>`, with
# the version's dots as hyphens, e.g. `chore-31-release-0-5-0`.
#
# The release is cut in its own worktree, created on this branch before the
# driver runs (DECISIONS.md entry 19). The driver refuses a checkout on any
# other branch, and it names this branch in the push and the PR it hands back.
# The name has this shape because the codespace worktree creator refuses a
# branch without a conventional type and an issue number, or with a `.` in it;
# entry 19 records that. The driver's check, its hand-off and the test suite
# all read the name from here, so none of them spells it a second time.
#
# The arguments are not validated here. The driver validates both before it
# calls this, and its refusal message calls it with the placeholders `<N>` and
# `X.Y.Z` to print the name's shape.
release_branch_name() {
  printf 'chore-%s-release-%s' "$1" "${2//./-}"
}

# --- How the release driver is invoked ---------------------------------------

# The driver's invocation form, everything but the version, named ONCE. The
# driver builds its usage line from it, and check-release-notes-drift.sh builds
# the re-run instruction its two drift failures print from it. When the driver
# came to require --repo (DECISIONS.md entry 16), the gate's own spelling of the
# command named a form the driver would refuse and had to be found and rewritten
# by hand; reading the form from here keeps the two in step. `--issue` joined it
# when the release branch came to carry the issue number (entry 19).
export RELEASE_DRIVER_INVOCATION='bash scripts/prepare-release.sh --repo <abs-path> --issue <N>'

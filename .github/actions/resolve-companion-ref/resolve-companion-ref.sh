#!/bin/bash

## Copyright (C) 2026 - 2026 ENCRYPTED SUPPORT LLC <adrelanos@whonix.org>
## See the file COPYING for copying conditions.

## AI-Assisted

## Decide which companion repo ref a CI job should check out, and emit it
## as `ref=` on $GITHUB_OUTPUT. dist-ai is the default companion.
##
## WHY THIS EXISTS: dist-ai was pinned to 'master' for every consumer.
## dist-ai holds the tests; the consumers hold the behaviour those tests
## assert. So a change that alters behaviour AND its expectations could
## not be tested atomically:
##
##   * the consumer PR runs against dist-ai@master, which still has the
##     OLD expectations -> red;
##   * pushing the new expectations to dist-ai master first breaks
##     dist-ai's own CI against the consumer's unchanged master -> red.
##
## Chicken-and-egg, with no green path between the two states. Observed
## on a coordinated developer-meta-files + dist-ai change where the
## policy side landed on a branch and the test side had nowhere to go.
##
## THE RULE: a COMPANION BRANCH wins. If dist-ai has a branch with the
## same name as the branch under test, use it; otherwise master. So the
## two halves of a cross-repo change travel under one branch name and are
## tested together, and a lone consumer branch is unaffected because no
## companion exists.
##
## dist-ai itself always tests its own commit -- it is the repo under
## test there, not a dependency.
##
## Read-only: a single `git ls-remote` against a public repo, no token,
## no checkout. Unresolvable for ANY reason -> 'master', because the
## fallback must be the state of the world, never a hard failure of an
## unrelated job.

set -o errexit
set -o nounset
set -o pipefail
set -o errtrace
shopt -s inherit_errexit
shopt -s shift_verbose
export LC_ALL=C

me="${0##*/}"

## Expected env (all set by the calling action):
##   THIS_REPO      github.repository
##   THIS_SHA       github.sha
##   BRANCH_NAME    github.head_ref (PR) or github.ref_name (push)
##   COMPANION_REPO   owner/repo of the companion (default dist-ai)
[ -v THIS_REPO ] || THIS_REPO=''
[ -v THIS_SHA ] || THIS_SHA=''
[ -v BRANCH_NAME ] || BRANCH_NAME=''
[ -v COMPANION_REPO ] || COMPANION_REPO='org-ai-assisted/dist-ai'

## Remote to probe. Defaults to the public GitHub URL for COMPANION_REPO;
## override to point at a mirror, or at a local repository so a test can
## assert the companion-branch path without depending on which branches
## happen to exist on github.com right now.
##
## That dependency is not hypothetical: the first version of the test
## probed a real repo for a real branch, and merging the PR that carried
## that branch auto-deleted it, so the test began reporting the fallback
## and failed. An assertion whose subject can be deleted by unrelated
## work is not an assertion.
[ -v COMPANION_REMOTE_URL ] || COMPANION_REMOTE_URL="https://github.com/${COMPANION_REPO}.git"

emit() {
   printf '%s\n' "${me}: companion ref -> $1 ($2)" >&2
   printf '%s\n' "ref=$1" >> "${GITHUB_OUTPUT}"
   exit 0
}

## The companion is testing itself: its own commit is the subject.
if [ "${THIS_REPO}" = "${COMPANION_REPO}" ]; then
   emit "${THIS_SHA}" 'this IS the companion; testing its own commit'
fi

## A branch name we cannot use is not an error, just no companion.
case "${BRANCH_NAME}" in
   ''|'master'|*' '*|-*)
      emit 'master' "no usable branch name ('${BRANCH_NAME}')"
      ;;
   *)
      true
      ;;
esac

## ls-remote rather than the REST API: no token, no rate limit, and it
## answers the exact question (does this ref exist) without a checkout.
##
## Do NOT split ls-remote's exit status to fail-hard on a non-"no-match"
## error: by design (see header) ANY probe failure -- a transient network
## error included -- falls through to 'master', never reddening this
## unrelated job.
## No --heads/--branches: --branches (the modern spelling of --heads) is unknown to
## git < 2.46 and errors on old container images (debian oldstable, ubuntu 22.04/24.04),
## where -- errors swallowed to 'master' by design -- it would silently defeat resolution.
## Without it, ls-remote's <pattern> is NOT a scoped refspec: it tail-matches at any '/'
## boundary across ALL ref namespaces, so a tag refs/tags/refs/heads/<b>, a nested branch,
## or a glob metacharacter in <b> would false-positive. Require an EXACT refs/heads/<b>
## line in the output (awk field compare), never a bare zero-exit probe. A probe error
## yields no stdout, so awk exits nonzero and the fail-open fallthrough to 'master' holds.
if git ls-remote -- "${COMPANION_REMOTE_URL}" "refs/heads/${BRANCH_NAME}" 2>/dev/null \
      | awk -v ref="refs/heads/${BRANCH_NAME}" '$2 == ref { found = 1 } END { exit !found }'
then
   emit "${BRANCH_NAME}" "companion branch exists in ${COMPANION_REPO}"
fi

emit 'master' "no companion branch '${BRANCH_NAME}' in ${COMPANION_REPO}"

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
## line in the output, never a bare zero-exit probe.
##
## The compare is pure bash, not awk, for two reasons:
##   * awk is an EXTERNAL dependency. Fedora 42+ base images ship no awk,
##     and the installer-cli build lanes install only 'git ca-certificates';
##     'awk: command not found' (127) is a nonzero pipe under pipefail,
##     which fails OPEN to 'master' and silently defeats resolution even
##     when the companion branch exists.
##   * 'awk -v ref=...' C-unescapes its value (as git wildmatch unescapes
##     the <pattern>), so a backslash in BRANCH_NAME could unescape the
##     compare target into a DIFFERENT ref that ls-remote returned and
##     false-positive, emitting an invalid ref instead of falling to
##     'master'. A byte-exact bash compare keeps the raw name.
##
## ls-remote output is '<sha>\t<ref>'; split on TAB and compare the second
## field exactly. Capture to a var, never pipe-to-while: a flag set inside
## a piped 'while' is lost to the subshell.
##
## Gate the match on ls-remote's EXIT STATUS, not just its stdout: git can
## print matched refs and THEN exit nonzero on a mid-stream transport
## disconnect, so trusting partial stdout would select a branch on a FAILED
## probe -- the opposite of the fail-open contract (ANY probe error ->
## 'master'). The 'if var=$(...)' reads the exit status in a condition
## context (errexit does not kill the script on a probe failure) and
## iterates the captured refs ONLY on success; a failure falls through to
## the 'master' below, discarding the partial stdout. (emit exits, so a hit
## ends the script in-loop; an empty capture yields one empty iteration that
## cannot match.)
want="refs/heads/${BRANCH_NAME}"
if companion_refs="$(git ls-remote -- "${COMPANION_REMOTE_URL}" "refs/heads/${BRANCH_NAME}" 2>/dev/null)"; then
   while IFS=$'\t' read -r _ ref; do
      if [ "${ref}" = "${want}" ]; then
         emit "${BRANCH_NAME}" "companion branch exists in ${COMPANION_REPO}"
      fi
   done <<< "${companion_refs}"
fi

emit 'master' "no companion branch '${BRANCH_NAME}' in ${COMPANION_REPO}"

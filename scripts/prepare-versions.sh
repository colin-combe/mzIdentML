#!/bin/bash
# Prepare every v* branch for the Antora build (antora-playbook.yml publishes
# the v* branches, reading each from its worktree: 'worktrees: true').
#
# For each local v* branch this:
#   1. uses the current checkout if it is that branch, otherwise adds a linked
#      worktree for it under build/worktrees/<branch>;
#   2. puts that branch's specification PDF/DOCX in its Antora attachments
#      folder, with its own copy-spec-docs.sh, from its
#      specification_document-releases/<version>/. A released branch has them
#      committed there (by release.yml), so they are copied, not rebuilt; any
#      other branch has them built there first with its own build-spec-docs.sh;
#   3. writes the branch's last commit hash and date into its antora.yml, so the
#      pages and the PDF/DOCX of each version name the commit they come from
#      (a released version's committed PDF/DOCX name the tagged commit, which
#      their text comes from; its pages name the release commit on top of it);
#   4. if the branch has "changes" pages (developers/pages/changes/), generates
#      their content with its own gen-docs.sh (never committed either). On a
#      feature branch of a development version, named vX.Y.Z-dev-<anything>
#      (e.g. v1.3.1-dev-minoccurs-fix), gen-docs.sh --branch vX.Y.Z-dev also
#      writes pages with this branch's own changes since it left vX.Y.Z-dev,
#      and antora.yml gets the attribute this-branch-base, which lists them in
#      the developers nav;
#   5. sets the branch's Antora version from its name, whatever its antora.yml
#      declares: the name without the leading 'v' ('/' becomes '-'), a
#      prerelease unless the name is exactly vX.Y.Z:
#        v1.3.0                    1.3.0                    released
#        v1.3.1-dev                1.3.1-dev                prerelease
#        v1.3.1-dev-minoccurs-fix  1.3.1-dev-minoccurs-fix  prerelease
#      So every v* branch, a feature branch made from a version branch
#      included, has its own version (Antora rejects two sources with the same
#      one) and URL (/mzidentml/<version>/), and only a released version can
#      be the latest. This comes last: build-spec-docs.sh, copy-spec-docs.sh and
#      gen-docs.sh read the version the branch's antora.yml declares.
#
# Used by CI. It edits antora.yml in each worktree, so run it locally only in a
# throwaway clone; for a local preview use scripts/build-site.sh instead.
#
# Usage: scripts/prepare-versions.sh

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT}"

CURRENT="$(git rev-parse --abbrev-ref HEAD)"
mapfile -t BRANCHES < <(git for-each-ref --format='%(refname:short)' 'refs/heads/v*')
if [ "${#BRANCHES[@]}" -eq 0 ]; then
  echo "ERROR: no local v* branches, so there is nothing to publish." >&2
  exit 1
fi

for branch in "${BRANCHES[@]}"; do
  echo "==> ${branch}"
  if [ "${branch}" = "${CURRENT}" ]; then
    wt="${ROOT}"
  else
    wt="${ROOT}/build/worktrees/${branch}"
    [ -d "${wt}" ] || git worktree add --quiet "${wt}" "${branch}"
  fi

  # Full ref, in case a tag has the same name as the branch.
  sha="$(git rev-parse --short "refs/heads/${branch}")"
  date="$(TZ=UTC git log -1 --format=%cd --date=format-local:'%Y-%m-%d %H:%M:%S UTC' "refs/heads/${branch}")"
  component="${wt}/docs/mzidentml"

  # Named after spec-basename / xl-basename in the branch's antora.yml.
  if ! "${wt}/scripts/copy-spec-docs.sh" --check "${wt}"; then
    "${wt}/scripts/build-spec-docs.sh" -c "${sha}" -d "${date}"
  fi
  "${wt}/scripts/copy-spec-docs.sh" "${wt}"

  sed -i -E \
    -e "s|^( *commit-hash:).*|\1 '${sha}'|" \
    -e "s|^( *build-date:).*|\1 '${date}'|" \
    "${component}/antora.yml"

  # A feature branch's base: v1.3.1-dev for v1.3.1-dev-minoccurs-fix. Only
  # with a gen-docs.sh that knows --branch, and a base branch to compare with.
  gen_args=()
  if [[ "${branch}" =~ ^(v[0-9]+\.[0-9]+\.[0-9]+-dev)-.+$ ]]; then
    base="${BASH_REMATCH[1]}"
    if ! grep -q -- '--branch' "${wt}/scripts/gen-docs.sh"; then
      echo "    no changes pages for this branch: its gen-docs.sh has no --branch option"
    elif ! git rev-parse --verify --quiet "refs/heads/${base}^{commit}" > /dev/null; then
      echo "    no changes pages for this branch: no branch ${base}"
    else
      gen_args=(--branch "${base}")
      sed -i "/^  attributes:/a \    this-branch-base: '${base}'" "${component}/antora.yml"
    fi
  fi

  # Only branches with changes pages: older ones (e.g. v1.3.0) have only a
  # placeholder gen-docs.sh. It reads the commit hash and date written above.
  if [ "${#gen_args[@]}" -gt 0 ] ||
     grep -qs '^:changes-from:' "${component}"/modules/developers/pages/changes/*.adoc; then
    "${wt}/scripts/gen-docs.sh" ${gen_args[@]+"${gen_args[@]}"}
  fi

  version="${branch#v}"
  version="${version//\//-}"
  sed -i -E -e "s|^version:.*|version: '${version}'|" -e '/^prerelease:/d' "${component}/antora.yml"
  if [[ ! "${branch}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    sed -i '/^version:/a prerelease: true' "${component}/antora.yml"
  fi
  echo "    version ${version}$(grep -q '^prerelease:' "${component}/antora.yml" && echo ' (prerelease)')"
done

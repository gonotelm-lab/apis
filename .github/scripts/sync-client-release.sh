#!/usr/bin/env bash
set -euo pipefail
# Publish an apis GitHub Release to a client repo as the same tag.
#
# Env:
#   SOURCE_REPO      - apis repo full name (e.g. gonotelm-lab/apis)
#   CLIENT_REPO      - client repo full name (e.g. gonotelm-lab/apis-go-client)
#   TAG              - release tag (e.g. v0.0.1)
#   SOURCE_GH_TOKEN  - token that can read SOURCE_REPO releases
#   CLIENT_GH_TOKEN  - GitHub App token with contents:write on CLIENT_REPO
#   WAIT_SECONDS     - max seconds to wait for tag-sync (default 300)

SOURCE_REPO="${SOURCE_REPO:?}"
CLIENT_REPO="${CLIENT_REPO:?}"
TAG="${TAG:?}"
SOURCE_GH_TOKEN="${SOURCE_GH_TOKEN:?}"
CLIENT_GH_TOKEN="${CLIENT_GH_TOKEN:?}"
WAIT_SECONDS="${WAIT_SECONDS:-300}"

source_sha="$(GH_TOKEN="${SOURCE_GH_TOKEN}" gh api "repos/${SOURCE_REPO}/commits/${TAG}" --jq '.sha')"
short_sha="${source_sha:0:7}"

# tag-sync creates the client tag from the same apis commit. Wait until the
# client tag exists *and* records that commit, so a stale tag left by an
# earlier sync can never produce a release for the wrong code.
client_tag_ready() {
  local client_sha apis_sha
  client_sha="$(GH_TOKEN="${CLIENT_GH_TOKEN}" gh api "repos/${CLIENT_REPO}/commits/${TAG}" --jq '.sha' 2>/dev/null)" || return 1
  [[ -n "${client_sha}" ]] || return 1
  apis_sha="$(GH_TOKEN="${CLIENT_GH_TOKEN}" gh api "repos/${CLIENT_REPO}/contents/APIS_SOURCE?ref=${client_sha}" --jq '.content' 2>/dev/null \
    | base64 -d 2>/dev/null | sed -n 's/^sha=//p')" || return 1
  [[ "${apis_sha}" == "${source_sha}" ]]
}

deadline=$((SECONDS + WAIT_SECONDS))
until client_tag_ready; do
  if (( SECONDS >= deadline )); then
    echo "ERROR: ${CLIENT_REPO} tag ${TAG} is not synced to ${source_sha} after ${WAIT_SECONDS}s" >&2
    exit 1
  fi
  echo "waiting for ${CLIENT_REPO} tag ${TAG} to point at ${short_sha}..."
  sleep 15
done

release_json="$(GH_TOKEN="${SOURCE_GH_TOKEN}" gh release view "${TAG}" --repo "${SOURCE_REPO}" --json name,body,url)"
title="$(jq -r '.name // empty' <<<"${release_json}")"
[[ -n "${title}" ]] || title="${TAG}"
body="$(jq -r '.body // empty' <<<"${release_json}")"
release_url="$(jq -r '.url' <<<"${release_json}")"

footer="Generated from [${SOURCE_REPO} ${TAG}](${release_url}) ([${short_sha}](https://github.com/${SOURCE_REPO}/commit/${source_sha}))."
if [[ -n "${body}" ]]; then
  notes="${body}

---

${footer}"
else
  notes="${footer}"
fi

export GH_TOKEN="${CLIENT_GH_TOKEN}"
if gh release view "${TAG}" --repo "${CLIENT_REPO}" >/dev/null 2>&1; then
  gh release edit "${TAG}" --repo "${CLIENT_REPO}" --title "${title}" --notes "${notes}"
  echo "updated release ${CLIENT_REPO}@${TAG}"
else
  gh release create "${TAG}" --repo "${CLIENT_REPO}" --title "${title}" --notes "${notes}" --verify-tag
  echo "created release ${CLIENT_REPO}@${TAG}"
fi

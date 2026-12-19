#!/usr/bin/env bash
# Print a reason to review, or "skip". Git errors must fail the job.
set -euo pipefail
range=${1:?Pass a base...head revision range}
changed=(git diff --no-ext-diff --no-textconv --no-renames --name-only)

# With rename detection off, moving something out of a UI directory still
# counts as removing it. The API's JSON templates are not pages.
surfaces=$("${changed[@]}" "$range" -- \
  app/views app/javascript app/components app/helpers app/decorators app/mailers \
  app/assets/{stylesheets,images,javascripts} config/locales public \
  ':!app/views/api' ':!public/robots.txt' ':!public/sitemap.xml' ':!public/llms.txt')
if [[ -n "$surfaces" ]]; then
  echo surface
  exit 0
fi

# -G considers both added and removed lines. Context lines and API payloads
# that happen to contain "message:" should not start a review.
messages=$("${changed[@]}" \
  -G '(^|[^[:alnum:]_])(flash(\.now)?\[|flash:|notice:|alert:|errors\.add|message:)' \
  "$range" -- app/controllers app/models app/services app/validators ':!app/controllers/api')
if [[ -n "$messages" ]]; then
  echo message
else
  echo skip
fi

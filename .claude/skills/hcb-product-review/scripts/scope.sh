#!/usr/bin/env bash
# Print the reason for an automatic review, or "skip". A Git error is fatal.
set -euo pipefail
range=${1:?Pass a base...head revision range}
changed=(git diff --no-ext-diff --no-textconv --no-renames --name-only)

# Renaming a view out of the UI tree removes a surface. API templates are data.
surfaces=$("${changed[@]}" "$range" -- \
  app/views app/javascript app/components app/helpers app/decorators app/mailers \
  app/assets/{stylesheets,images,javascripts} config/locales public tailwind.config.js \
  ':!app/views/api' ':!public/robots.txt' ':!public/sitemap.xml' ':!public/llms.txt')
if [[ -n "$surfaces" ]]; then
  echo surface
  exit 0
fi

# Git -G checks additions and deletions only. Notifications often start in a
# job or service, and some rejection letters and CSV headers live in models.
message='(^|[^[:alnum:]_])(flash(\.now)?\[|flash:|notice:|alert:|errors\.add|message:|subject:|render_pdf|deliver_(later|now)|[[:alnum:]_]+Mailer[.:]|<<[-~]?(MSG|MESSAGE|EMAIL|BODY|TEXT))'
messages=$("${changed[@]}" -G "$message" "$range" -- \
  app/controllers app/models app/services app/validators app/jobs app/mailboxes ':!app/controllers/api')
if [[ -n "$messages" ]]; then
  echo message
  exit 0
fi

# Returned labels, fallback strings and Comma column headings. Restrict the
# heuristic to models so diagnostics, SQL and service logs stay out.
labels=$("${changed[@]}" -G '(^[[:space:]]*|\|\|[[:space:]]*)"[^"]+ [[:alpha:]][^"]*"[[:space:]]*$|^[[:space:]]+[a-z_]+[[:space:]]+"[[:upper:]][^"]*"[[:space:]]+do[[:space:]]+\|' \
  "$range" -- app/models)
if [[ -n "$labels" ]]; then
  echo label
  exit 0
fi

# Compare the people a notification reaches and the items a web list returns.
# Standalone policy rewrites without entry points stay with code review.
recipients='[.](managers|organizers|organizer_positions|members|recipients|subscribers|followers|cardholders)([^a-z_]|$)'
visibility='(auditor_signed_in\?|admin_signed_in\?|organizer_signed_in\?|role_at_least\?|policy_scope|@[a-z_]+s[[:space:]]*=.*\.(where|select|reject|filter|order|visible|accessible)|[.](where|order|select|reject|filter)\(.*(\.(where|order|select|reject|filter)\(| (if|unless) @))'
web=$("${changed[@]}" -G "$recipients|$visibility" "$range" -- app/controllers ':!app/controllers/api')
delivery=$("${changed[@]}" -G "$recipients" "$range" -- app/jobs app/services)
if [[ -n "$web" || -n "$delivery" ]]; then
  echo audience
else
  echo skip
fi

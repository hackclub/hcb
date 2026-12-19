#!/usr/bin/env bash
# On a cold VM, prefetch the files the app actually reads. Bootsnap opens
# source files to check them even when it reads only the compiled copy.
set -euo pipefail
trace=$(mktemp)
trap 'rm -f "$trace"' EXIT
strace -f -qq -y -s 0 -e trace=openat,read,pread64,mmap -o "$trace" ruby -r/app/.railway/preload.rb -e '
  require "/app/config/environment"
  Rails.application.reload_routes!
  I18n.t("x")
'

# Bootsnap and fontconfig also open temporary files during the build.
# Keep only regular files that still exist when the trace finishes.
existing_files() {
  while read -r f; do
    if [[ -f $f ]]; then echo "$f"; fi
  done
}

skip='^/(proc|sys|dev|tmp)/|^/app/(app/assets/builds|public/assets)/'
{
  # -y annotates each file descriptor with its absolute path in angle brackets.
  grep -v 'openat(' "$trace" | grep -oE '</[^>]+>' | tr -d '<>' | grep -vE "$skip"
  # The build has no database, so include the first login's templates separately.
  find app/views/{application,layouts,logins} app/assets/images/icons -type f -printf '/app/%p\n'
} | awk '!seen[$0]++' | existing_files >tmp/railway-boot-files.txt

# A successful open ends in the returned descriptor and its path. Warm the
# directory entries for files Ruby checks without reading their contents.
sed -nE 's|.* = [0-9]+<(/[^>]+)>$|\1|p' "$trace" | grep -vE "$skip" |
  awk 'NR == FNR { seen[$0] = 1; next } !seen[$0]++' tmp/railway-boot-files.txt - |
  existing_files >tmp/railway-boot-paths.txt
wc -l tmp/railway-boot-{files,paths}.txt

#!/usr/bin/env bash
# See action.yml.
set -euo pipefail

mark='<!-- layered-checks [^>]*-->'
end="BODY_$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
{
  echo "body<<$end"
  printf '%s\n' "$BODY" | sed -E "s#$mark##g"
  echo "$end"
} >> "$GITHUB_OUTPUT"

encoded=$(printf '%s\n' "$BODY" | grep -oE "$mark" | tail -n 1 | sed -E 's#^<!-- layered-checks (.*)-->$#\1#; s# +$##' || true)
printf '%s\n' "$BODY" | grep -qE "$mark" || exit 0

file="$RUNNER_TEMP/layered-checks.json"
if ! printf '%s' "$encoded" | base64 -d > "$file" 2>/dev/null ||
   ! jq -e '(.checks | type == "array" and length > 0) and all(.checks[]; (.title | type) == "string" and (.title | test("\\S")) and (.prompt | type) == "string")' "$file" > /dev/null 2>&1; then
  echo "::error::Couldn't read the checks this issue asks for."
  exit 1
fi

jq -r '.checks[] | "To run: \(.title | gsub("[\\r\\n]"; " "))"' "$file"
{
  echo "any=true"
  echo "only=$(jq -r '.only == true' "$file")"
  echo "file=$file"
} >> "$GITHUB_OUTPUT"

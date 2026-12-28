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
# Not from a pipe, which grep may close before it's all written, and fail.
grep -qE "$mark" <<<"$BODY" || exit 0

if ! asked=$(printf '%s' "$encoded" | base64 -d 2>/dev/null) ||
   ! jq -e '(.checks | type == "array" and length > 0) and all(.checks[]; (.title | type) == "string" and (.title | test("\\S")) and (.prompt | type) == "string")' <<<"$asked" > /dev/null 2>&1; then
  echo "::error::Couldn't read the checks this issue asks for."
  exit 1
fi

jq -r '.checks[] | "To run: \(.title | gsub("[\\r\\n]"; " "))"' <<<"$asked"
{
  echo "any=true"
  echo "only=$(jq -r '.only == true' <<<"$asked")"
  echo "asked=$encoded"
} >> "$GITHUB_OUTPUT"

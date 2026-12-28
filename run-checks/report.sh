#!/usr/bin/env bash
# Pushes the checks' commits and says on the issue what each found. See
# action.yml.
set -euo pipefail

results="$RUNNER_TEMP/check-results.json"
usage="$RUNNER_TEMP/check-usage.json"
comment="$RUNNER_TEMP/check-comment.md"

pushed=true
if [ -n "${COMMITTED:-}" ]; then
  auth="AUTHORIZATION: basic $(printf 'x-access-token:%s' "$GH_TOKEN" | base64 | tr -d '\n')"
  echo "::add-mask::${auth##* }"
  # In place of the header the checkout may have left, as two are refused. No
  # hook of the repository's runs with the token.
  git -c core.hooksPath=/dev/null -c "http.https://github.com/.extraheader=" -c "http.https://github.com/.extraheader=$auth" \
    push -q "https://github.com/$GITHUB_REPOSITORY.git" "HEAD:refs/heads/$COMMITTED" || pushed=false
fi

{
  jq -r '.results | to_entries[] | "\(.key + 1). **\(.value.title)**: " +
    (if .value.ran | not then "didn\u0027t run." elif .value.passed | not then "needs a person." elif .value.changed then "passed after a fix." else "passed." end) +
    (if .value.reply == "" then "" else "\n\n" + (.value.reply | split("\n") | map("   " + .) | join("\n")) + "\n" end)' "$results"
  echo
  if [ "$pushed" = false ]; then
    echo "What they changed couldn't be pushed. See [the run]($RUN_URL)."
  elif [ -n "${COMMITTED:-}" ]; then
    echo "Changes are on [\`$COMMITTED\`](${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/compare/$COMMITTED)."
  fi
  echo
  echo "<!-- $RUN_URL -->"
  if [ -s "$usage" ]; then echo "<!-- layered-usage $(cat "$usage") -->"; fi
  # With nothing pushed, there's nothing they can be said to have found of it.
  if [ "$pushed" = true ]; then echo "<!-- layered-check-results $(base64 < "$results" | tr -d '\n') -->"; fi
} > "$comment"
gh issue comment "$ISSUE_NUMBER" --repo "$GITHUB_REPOSITORY" --body-file "$comment"

if [ "$pushed" = false ]; then
  echo "::error::Couldn't push what the checks changed."
  exit 1
fi

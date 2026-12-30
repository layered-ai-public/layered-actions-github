#!/usr/bin/env bash
# Runs the checks, and leaves what they found in $RUNNER_TEMP/check-results.json
# and what they used in check-usage.json, for report.sh. See action.yml.
set -euo pipefail

# As long as any one check has.
CHECK_SECONDS=1200
# In bytes, so that eight fit in a comment, each there twice.
REPLY_BYTES=3000
# How a check's reply ends.
RESULT_LINE='^[^[:alnum:]]*result[^[:alnum:]]+(passed|needs a person)[^[:alnum:]]*$'

deadline=$((SECONDS + MINUTES * 60))
work="$RUNNER_TEMP/checks"
results="$RUNNER_TEMP/check-results.json"
usage="$RUNNER_TEMP/check-usage.json"
mkdir -p "$work"
# Here, and not in a file, which what runs meanwhile could change.
checks=$(base64 -d <<<"$ASKED")
unset ASKED
found='[]'
echo '[]' > "$work/used.json"

# This repository first, then the app's others, beside it.
repositories=("$GITHUB_WORKSPACE")
names=("$GITHUB_REPOSITORY")
while read -r name _; do
  [ -n "$name" ] || continue
  repositories+=("$(dirname "$GITHUB_WORKSPACE")/${name#*/}")
  names+=("$name")
done <<<"${BASES:-}"

folders=()
while read -r folder; do
  [[ "$folder" == /* ]] && folders+=("$folder")
done <<<"${FOLDERS:-}"

# Not on a branch for this issue already, as after a build, one is started.
branch=$(git branch --show-current)
if [[ "$branch" != "layered/$AGENT/issue-$ISSUE_NUMBER-"* ]]; then
  branch="layered/$AGENT/issue-$ISSUE_NUMBER-$(date -u +%Y%m%d-%H%M)"
  git checkout -q -b "$branch"
fi

# What the work before them left here and never committed isn't a check's to.
git -c core.quotepath=off ls-files --others --exclude-standard | sed -E 's/[][*?\\!#]/\\&/g; s#^#/#' >> "$(git rev-parse --git-path info/exclude)"

commits='{}'
for i in "${!repositories[@]}"; do
  commits=$(jq -c --arg name "${names[$i]}" --arg sha "$(git -C "${repositories[$i]}" rev-parse HEAD)" '. + {($name): $sha}' <<<"$commits")
done

# What a repository holds, committed or not, as a git tree. Its workflows are
# left as committed: the token that pushes can't change them.
tree_of() {
  local index="$work/index"
  rm -f "$index"
  GIT_INDEX_FILE="$index" git -C "$1" read-tree HEAD
  GIT_INDEX_FILE="$index" git -C "$1" add -A -- . ':(exclude).github/workflows' || return
  GIT_INDEX_FILE="$index" git -C "$1" write-tree
}

# The same of only its workflows.
workflows_of() {
  local index="$work/index"
  rm -f "$index"
  GIT_INDEX_FILE="$index" git -C "$1" read-tree HEAD
  GIT_INDEX_FILE="$index" git -C "$1" add -A -- .github/workflows 2>/dev/null || true
  GIT_INDEX_FILE="$index" git -C "$1" write-tree
}

# Puts back any workflow changed since save_place; false when none was.
restore_workflows() {
  local index="$work/index" changed=1
  for i in "${!repositories[@]}"; do
    [ "$(workflows_of "${repositories[$i]}")" != "${workflows[$i]}" ] || continue
    changed=0
    rm -rf "${repositories[$i]}/.github/workflows"
    rm -f "$index"
    GIT_INDEX_FILE="$index" git -C "${repositories[$i]}" read-tree "${workflows[$i]}"
    GIT_INDEX_FILE="$index" git -C "${repositories[$i]}" ls-files -z -- .github/workflows |
      GIT_INDEX_FILE="$index" git -C "${repositories[$i]}" checkout-index -q -f -z --stdin
  done
  return "$changed"
}

# This repository's last commit with what's changed since save_place, and not
# what was changed before it, such as by the app's setup.
tree_with_changes() {
  local index="$work/index" now
  now=$(tree_of "$GITHUB_WORKSPACE")
  rm -f "$index"
  GIT_INDEX_FILE="$index" git read-tree HEAD
  git diff-tree -r --no-renames "${trees[0]}" "$now" | sed -E 's/^:[0-7]+ ([0-7]+) [0-9a-f]+ ([0-9a-f]+) [A-Z]/\1 \2/' |
    GIT_INDEX_FILE="$index" git update-index --index-info
  GIT_INDEX_FILE="$index" git write-tree
}

save_place() {
  heads=() branches=() trees=() workflows=()
  for repository in "${repositories[@]}"; do
    heads+=("$(git -C "$repository" rev-parse HEAD)")
    branches+=("$(git -C "$repository" symbolic-ref -q HEAD || true)")
    tree=$(tree_of "$repository")
    trees+=("$tree")
    workflows+=("$(workflows_of "$repository")")
  done
}

# Back on the branch it was on, if it's left on one that hasn't that one's
# work, such as the default to compare with: otherwise the difference between
# them would be taken for what it changed. False when it can't be, or that
# work has gone from its own branch too.
return_to_branches() {
  local place
  for i in "${!repositories[@]}"; do
    has_its_work "$i" && continue
    place=${branches[$i]#refs/heads/}
    git -C "${repositories[$i]}" checkout -q "${place:-${heads[$i]}}" -- 2>&1 && has_its_work "$i" || return 1
  done
}

has_its_work() { git -C "${repositories[$1]}" merge-base --is-ancestor "${heads[$1]}" HEAD 2>/dev/null; }

# Whether all it left can be read, to be kept.
all_readable() {
  for repository in "${repositories[@]}"; do
    tree_of "$repository" > /dev/null || return 1
  done
}

# Back on the commit and branch it was on, with whatever's changed since left
# uncommitted: an agent may commit, though it's told not to.
restore_heads() {
  for i in "${!repositories[@]}"; do
    if [ -n "${branches[$i]}" ]; then
      git -C "${repositories[$i]}" symbolic-ref HEAD "${branches[$i]}"
    fi
    # Mixed, which a merge it left unfinished doesn't refuse.
    git -C "${repositories[$i]}" reset -q --mixed "${heads[$i]}"
  done
}

discard_changes() {
  restore_heads
  for i in "${!repositories[@]}"; do
    # Everything untracked first, so nothing's in the way.
    git -C "${repositories[$i]}" clean -ffdq
    git -C "${repositories[$i]}" read-tree --reset -u "${trees[$i]}"
    git -C "${repositories[$i]}" checkout-index -q -f -a
    # And what it had ignored, now its .gitignore is back.
    git -C "${repositories[$i]}" clean -ffdq
  done
  restore_workflows || true
}

anything_changed() {
  for i in "${!repositories[@]}"; do
    [ "$(tree_of "${repositories[$i]}")" = "${trees[$i]}" ] || return 0
  done
  return 1
}

# opencode keeps what it used in a database of its own, for every session: a
# check's is what's been added since the one before.
opencode_used() {
  opencode db --format json "
    SELECT CAST(COALESCE(SUM(json_extract(data, '\$.tokens.input')), 0) AS INTEGER) AS input_tokens,
           CAST(COALESCE(SUM(COALESCE(json_extract(data, '\$.tokens.output'), 0)
             + COALESCE(json_extract(data, '\$.tokens.reasoning'), 0)), 0) AS INTEGER) AS output_tokens,
           CAST(COALESCE(SUM(json_extract(data, '\$.tokens.cache.read')), 0) AS INTEGER) AS cache_read_tokens,
           CAST(COALESCE(SUM(json_extract(data, '\$.tokens.cache.write')), 0) AS INTEGER) AS cache_write_tokens,
           COUNT(*) AS turns,
           COALESCE(SUM(json_extract(data, '\$.cost')), 0) AS cost_usd
    FROM message
    WHERE json_extract(data, '\$.role') = 'assistant' AND json_extract(data, '\$.tokens.input') IS NOT NULL" 2>/dev/null |
    jq -c '.[0] // {}' 2>/dev/null || echo '{}'
}

# Runs the agent on a prompt, in a session of its own, leaving its reply in
# reply.md and what it used, if it says, in used.log. It's given no token of
# GitHub's.
run_agent() {
  local prompt=$1 seconds=$2 model=() dirs=() status=0
  local run=(env -u GITHUB_TOKEN -u GH_TOKEN -u ACTIONS_ID_TOKEN_REQUEST_TOKEN -u ACTIONS_ID_TOKEN_REQUEST_URL -u ACTIONS_RUNTIME_TOKEN
             -u GITHUB_OUTPUT -u GITHUB_ENV -u GITHUB_PATH -u GITHUB_STATE timeout --kill-after=30 "$seconds")
  [ -z "${MODEL:-}" ] || model=(--model "$MODEL")
  rm -f "$work/reply.md" "$work/used.log"

  case "$AGENT" in
    claude)
      for folder in ${folders[@]+"${folders[@]}"}; do dirs+=(--add-dir "$folder"); done
      "${run[@]}" claude --print --verbose --output-format json --permission-mode acceptEdits --allowedTools Bash Skill \
        ${dirs[@]+"${dirs[@]}"} ${model[@]+"${model[@]}"} < "$prompt" > "$work/said.json" || status=$?
      # A list of all that happened, with the model it ran on first and the
      # result last, or in some versions only the result.
      jq -c 'if type == "array" then (map(select(.type == "result")) | last) + {model: (map(select(.subtype == "init") | .model // empty) | first)} else . end' "$work/said.json" > "$work/result.json" 2>/dev/null || true
      jq -r '.result // empty' "$work/result.json" > "$work/reply.md"
      jq -c 'select(.usage != null) | {input_tokens: (.usage.input_tokens // 0), output_tokens: (.usage.output_tokens // 0),
        cache_read_tokens: (.usage.cache_read_input_tokens // 0), cache_write_tokens: (.usage.cache_creation_input_tokens // 0),
        turns: (.num_turns // 0), cost_usd: .total_cost_usd,
        model: .model}' "$work/result.json" > "$work/used.log"
      if [ "$status" -eq 0 ] && [ "$(jq -r 'if .is_error == false then "fine" else "failed" end' "$work/result.json")" != fine ]; then status=1; fi
      ;;
    codex)
      local profile=:workspace
      [ ${#folders[@]} -eq 0 ] || profile=layered
      "${run[@]}" codex exec --json --skip-git-repo-check --cd "$GITHUB_WORKSPACE" --output-last-message "$work/reply.md" \
        --config "default_permissions=\"$profile\"" ${model[@]+"${model[@]}"} - < "$prompt" > "$work/said.jsonl" || status=$?
      # OpenAI counts cached input within the input, so it's taken out, to
      # read as Claude's does. Codex gives no cost.
      jq -c -s '[.[] | select(.type == "turn.completed" and .usage != null)] | select(length > 0) | {
        input_tokens: (map([.usage.input_tokens - (.usage.cached_input_tokens // 0), 0] | max) | add),
        output_tokens: (map(.usage.output_tokens) | add), cache_read_tokens: (map(.usage.cached_input_tokens // 0) | add),
        cache_write_tokens: 0, turns: length}' "$work/said.jsonl" > "$work/used.log" 2>/dev/null || true
      # The model's only in the log of its session, which is named after it.
      local session log
      session=$(jq -r 'select(.type == "thread.started") | .thread_id' "$work/said.jsonl" 2>/dev/null | head -n 1 || true)
      log=$(find "${CODEX_HOME:-$HOME/.codex}/sessions" -name "rollout-*-${session:-none}.jsonl" 2>/dev/null | head -n 1 || true)
      if [ -n "$log" ] && jq -c -s --slurpfile used "$work/used.log" '([.[] | select(.type? == "turn_context") | .payload.model // empty] | last) as $model
        | $used[] + {model: $model}' "$log" > "$work/used.next" 2>/dev/null; then mv "$work/used.next" "$work/used.log"; fi
      ;;
    opencode)
      local before
      before=$(opencode_used)
      "${run[@]}" opencode run ${model[@]+"${model[@]}"} "$(cat "$prompt")" < /dev/null > "$work/said.md" || status=$?
      sed $'s/\x1b\\[[0-9;]*m//g' "$work/said.md" > "$work/reply.md"
      opencode_used | jq -c --argjson before "$before" 'select((.turns // 0) > ($before.turns // 0)) |
        with_entries(.value -= ($before[.key] // 0))' > "$work/used.log" || true
      ;;
  esac
  return "$status"
}

total=$(jq '.checks | length' <<<"$checks")
held_by=""
for ((n = 0; n < total; n++)); do
  title=$(jq -r ".checks[$n].title" <<<"$checks")
  blocking=$(jq -r ".checks[$n].blocking == true" <<<"$checks")
  skill=$(jq -r ".checks[$n].skill // empty" <<<"$checks")
  ran=false passed=false changed=false reply=""
  left=$((deadline - SECONDS))

  if [ -n "$held_by" ]; then
    reply="Held back by $held_by."
  elif [ "$left" -lt 60 ]; then
    reply="There was no time left to run it."
  # Without it the agent would make up what the skill says.
  elif [ -n "$skill" ] && [ ! -f "$HOME/.agents/skills/$skill/SKILL.md" ]; then
    reply="Its skill, $skill, wasn't given to this run."
  else
    echo "::group::Check $((n + 1)) of $total: ${title//$'\n'/ }"
    # GitHub takes lines it prints as commands otherwise, whoever wrote them.
    resume=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
    echo "::stop-commands::$resume"
    jq -r "\"\(.about // \"\")\n\n\(.checks[$n].prompt)\"" <<<"$checks" > "$work/prompt.md"
    save_place
    status=0
    run_agent "$work/prompt.md" $((left < CHECK_SECONDS ? left : CHECK_SECONDS)) || status=$?
    if [ -s "$work/used.log" ]; then
      jq -c -s '.[0] + .[1:]' "$work/used.json" "$work/used.log" > "$work/used.next" && mv "$work/used.next" "$work/used.json"
    fi

    if [ "$status" -ne 0 ] || ! grep -q '[^[:space:]]' "$work/reply.md" 2>/dev/null; then
      discard_changes
      if [ "$status" -eq 124 ] || [ "$status" -eq 137 ]; then reply="It ran out of time."; else reply="The agent didn't finish it."; fi
      cat "$work/reply.md" 2>/dev/null || true
    elif ! return_to_branches || ! all_readable; then
      discard_changes
      reply="What it left couldn't be kept, so that was put back."
      cat "$work/reply.md"
    else
      ran=true
      restore_heads
      cat "$work/reply.md"
      result=$(grep '[^[:space:]]' "$work/reply.md" | tail -n 1 | grep -iE "$RESULT_LINE" || true)
      if grep -qi passed <<<"$result"; then passed=true; fi
      # The end of a long one, where it says what's left.
      reply=$(grep -viE "$RESULT_LINE" "$work/reply.md" | tail -c "$REPLY_BYTES" | iconv -c -f utf-8 -t utf-8 || true)
      if restore_workflows; then
        passed=false
        reply="$reply"$'\n\n'"It changed this repository's GitHub workflows, which can't be pushed from here, so that was put back."
      fi
      if anything_changed; then
        changed=true
        tree=$(tree_with_changes)
        if [ "$tree" != "$(git rev-parse 'HEAD^{tree}')" ]; then
          commit=$(git -c user.name="github-actions[bot]" -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
            commit-tree "$tree" -p HEAD -m "Check: $title")
          git reset -q --soft "$commit"
          git read-tree "$tree"
        fi
      fi
    fi
    echo
    echo "::$resume::"
    echo "::endgroup::"
  fi

  echo "$title: ran $ran, passed $passed, changed $changed"
  if [ "$blocking" = true ] && [ "$passed" = false ] && [ -z "$held_by" ]; then held_by="$title"; fi
  found=$(jq -c --arg title "$title" --arg reply "$reply" \
    --argjson ran "$ran" --argjson passed "$passed" --argjson changed "$changed" \
    '. + [{title: $title, ran: $ran, passed: $passed, changed: $changed, reply: ($reply | gsub("^\\s+|\\s+$"; ""))}]' <<<"$found")
done

jq -c --argjson commits "$commits" --arg name "$GITHUB_REPOSITORY" --arg left "$(git rev-parse HEAD)" \
  '{commits: $commits, left: {($name): $left}, results: .}' <<<"$found" > "$results"
# Added up, with no cost where none of them gave one, and the model of the
# last to give one.
jq -c 'select(length > 0) | reduce .[] as $one ({}; reduce ($one | to_entries[] | select(.value != null)) as $entry (.; .[$entry.key] |= if $entry.key == "model" then $entry.value else . + $entry.value end))' \
  "$work/used.json" > "$usage"

if [ "$(git rev-parse HEAD)" != "$(jq -r --arg name "$GITHUB_REPOSITORY" '.[$name]' <<<"$commits")" ]; then
  echo "committed=$branch" >> "$GITHUB_OUTPUT"
fi

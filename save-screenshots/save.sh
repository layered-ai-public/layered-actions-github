#!/usr/bin/env bash
# Picks out the screenshots the agent left in $FOLDER, and copies each to a
# folder of their own under the name Layered reads:
#   layered-screenshot 01 Home page, desktop.png
# with outputs file_1 to file_8 saying where. See action.yml.
set -euo pipefail
export LC_ALL=C.UTF-8

LIMIT=8
BYTE_LIMIT=$((5 * 1024 * 1024))

[ -d "$FOLDER" ] || exit 0
to="$RUNNER_TEMP/layered-screenshots"
rm -rf "$to"
mkdir -p "$to"

# By name, which puts a page's two together.
number=0
while IFS= read -r -d '' path; do
  if [ "$number" -eq "$LIMIT" ]; then
    echo "::warning::Left out the rest, as $LIMIT are kept."
    break
  fi
  file=$(basename "$path")
  if [[ ! "$file" =~ ^(.+),\ *(desktop|phone)\.(png|jpg|jpeg)$ ]]; then
    echo "Left out $file, which isn't named as a screenshot."
    continue
  fi
  page=${BASH_REMATCH[1]} screen=${BASH_REMATCH[2]}
  if [ "$(stat -c %s "$path")" -gt "$BYTE_LIMIT" ]; then
    echo "::warning::Left out $file, which is over 5 MB."
    continue
  fi
  # What it is, by how it starts: Layered shows nothing else.
  case "$(od -An -tx1 -N8 "$path" | tr -d ' \n')" in
    89504e470d0a1a0a) type=png ;;
    ffd8ff*) type=jpg ;;
    *) echo "::warning::Left out $file, which isn't a PNG or a JPEG."; continue ;;
  esac
  # What an artifact's name can't have, or its path is taken for a pattern by.
  page=$(printf '%s' "$page" | tr '":<>|*?/\\[]' ' ' | tr -d '[:cntrl:]' | sed -E 's/ +/ /g; s/^ | $//g')
  page=${page:0:80}
  [ -n "$page" ] || continue
  name="$(printf 'layered-screenshot %02d' $((number + 1))) $page, $screen.$type"
  # A name of long characters can be too long for the disk.
  if ! cp "$path" "$to/$name"; then
    echo "::warning::Left out $file, which couldn't be copied."
    continue
  fi
  number=$((number + 1))
  echo "file_$number=$to/$name" >> "$GITHUB_OUTPUT"
  echo "Saving $name"
done < <(find "$FOLDER" -maxdepth 1 -type f -size +0 -print0 | sort -z)
[ "$number" -gt 0 ] || echo "No screenshots to save."

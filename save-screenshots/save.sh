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

# In the order they were taken, a page's two together.
declare -A places
pages=()
while IFS= read -r -d '' entry; do
  path=${entry#* }
  file=$(basename "$path")
  if [[ ! "$file" =~ ^(.+),\ *(desktop|phone)\.(png|jpg|jpeg)$ ]]; then
    echo "Left out $file, which isn't named as a screenshot."
    continue
  fi
  page=${BASH_REMATCH[1]} screen=${BASH_REMATCH[2]} type=${BASH_REMATCH[3]}
  size=$(stat -c %s "$path")
  if [ "$size" -gt "$BYTE_LIMIT" ]; then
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
  [ -n "${places["$page,desktop"]:-}${places["$page,phone"]:-}" ] || pages+=("$page")
  places["$page,$screen"]="$type $path"
done < <(find "$FOLDER" -maxdepth 1 -type f -size +0 -printf '%T@ %p\0' | sort -zn)

number=0
for page in ${pages[@]+"${pages[@]}"}; do
  for screen in desktop phone; do
    place=${places["$page,$screen"]:-}
    [ -n "$place" ] && [ "$number" -lt "$LIMIT" ] || continue
    number=$((number + 1))
    name="$(printf 'layered-screenshot %02d' "$number") $page, $screen.${place%% *}"
    cp "${place#* }" "$to/$name"
    echo "file_$number=$to/$name" >> "$GITHUB_OUTPUT"
    echo "Saving $name"
  done
done
[ "$number" -gt 0 ] || echo "No screenshots to save."

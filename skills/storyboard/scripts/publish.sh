#!/usr/bin/env bash
# Puts a storyboard on the samples site (ysampley) as a subfolder of a
# project's secret path: https://samples.ycookiey.com/<secret>/<subfolder>/
# (<secret>: the first line of ~/.config/<project>/samples-path, made by
# ysampley on the project's first publish).
#
#   publish.sh <project> <subfolder> <storyboard dir> [--words w1,w2] [--fresh]
#              [--mark-reviewed | --no-review]
#
# - The copy has no developer comments and no notes beside the page
#   (strip.py; --words adds internal words for it to report).
# - ysampley's publish.sh replaces the project's whole folder, so the other
#   samples already under the secret path are copied first from ysampley's
#   site/ on this PC and kept. A project published from another PC has no
#   copy here: then only this subfolder would remain, so it stops and asks
#   for --fresh.
# - Needs what ysampley's publish.sh needs (Node, a wrangler login).
#   YSAMPLEY: the ysampley checkout (default /c/Main/Project/ysampley).
# - Prints the Japanese lines changed since the copy last marked as
#   reviewed (review_diff.py). --mark-reviewed: the wording of this copy has
#   passed review; it becomes the base for the next comparison
#   (~/.cache/storyboard-review/<project>/<subfolder>.html). With 3 or more
#   changed lines it stops before publishing unless one of the two flags is
#   given; --no-review publishes without moving the base (the changed lines
#   were all reviewer's own wording, or only the layout changed).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
ysampley=${YSAMPLEY:-/c/Main/Project/ysampley}
project=${1:?project}
sub=${2:?subfolder}
src=${3:?storyboard dir}
shift 3
words=""
fresh=0
mark=0
noreview=0
while [ $# -gt 0 ]; do
  case $1 in
    --words) words=${2:?}; shift 2 ;;
    --fresh) fresh=1; shift ;;
    --mark-reviewed) mark=1; shift ;;
    --no-review) noreview=1; shift ;;
    *) echo "unknown argument: $1"; exit 1 ;;
  esac
done
case $sub in */* | .* | "") echo "bad subfolder: $sub"; exit 1 ;; esac
[ -f "$src/index.html" ] || { echo "no index.html in $src"; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
python -E -P -B "$here/strip.py" "$src" "$work/out" --words "$words"
base="$HOME/.cache/storyboard-review/$project/$sub.html"
if [ -f "$base" ]; then
  if ! python -E -P -B "$here/review_diff.py" "$base" "$work/out/index.html" &&
     [ "$mark" -eq 0 ] && [ "$noreview" -eq 0 ]; then
    echo "not published: after the review, rerun with --mark-reviewed (or --no-review)"
    exit 1
  fi
else
  echo "no reviewed copy yet: after the wording passes review, publish with --mark-reviewed"
fi

mkdir -p "$work/stage"
secret_file="$HOME/.config/$project/samples-path"
if [ -f "$secret_file" ]; then
  secret=$(head -n 1 "$secret_file" | tr -d '[:space:]')
  if [ -d "$ysampley/site/$secret" ]; then
    cp -r "$ysampley/site/$secret/." "$work/stage/"
  elif [ "$fresh" -eq 0 ]; then
    echo "the project has a secret path but no local copy of its samples in $ysampley/site/"
    echo "publishing now would leave only $sub there; rerun with --fresh if that is intended"
    exit 1
  fi
fi
rm -rf "${work:?}/stage/$sub"
cp -r "$work/out" "$work/stage/$sub"
echo "under the secret path:" $(ls "$work/stage")
(cd "$ysampley" && ./publish.sh "$project" "$work/stage")
secret=$(head -n 1 "$secret_file" | tr -d '[:space:]')
echo "https://samples.ycookiey.com/$secret/$sub/"
if [ "$mark" -eq 1 ]; then
  mkdir -p "$(dirname "$base")"
  cp "$work/out/index.html" "$base"
  echo "marked as reviewed: $base"
fi

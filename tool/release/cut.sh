#!/usr/bin/env bash
set -euo pipefail

main() {
  local tool
  tool=$(mktemp -d)
  cp "$(dirname "$0")"/*.dart "$tool"/
  release() { dart "$tool/cli.dart" "$@"; }

  local version
  version=$(release next)
  if [ "$version" = none ]; then
    echo "No feat, fix or chore(deps) since the last release; nothing to cut."
    return 0
  fi

  git fetch --quiet --prune origin '+refs/heads/rc/*:refs/remotes/origin/rc/*'
  local waiting
  waiting=$(release absorbable)

  release cut-notes "$version"
  release bump "$version"
  git add --all pubspec.yaml docs/release-notes
  if ! git diff --cached --quiet; then
    git commit --quiet --message "chore: release $version"
  fi

  local branch="rc/$version" head name sha current="" absorbed=""
  head=$(git rev-parse HEAD)
  set -- origin HEAD:master
  while read -r name sha; do
    if [ -z "$name" ]; then
      continue
    elif [ "$name" = "$branch" ]; then
      current=$sha
    fi
    if [ "$sha" != "$head" ]; then
      set -- "$@" "--force-with-lease=refs/heads/$name:$sha" ":refs/heads/$name"
      [ "$name" = "$branch" ] || absorbed="$absorbed $name"
    fi
  done <<<"$waiting"
  git push --quiet --atomic "$@"
  if [ "$current" != "$head" ]; then
    git push --quiet --force-with-lease="refs/heads/$branch:" origin "HEAD:refs/heads/$branch"
  fi
  if [ -n "$absorbed" ]; then
    echo "Absorbed${absorbed} into $branch."
  fi

  gh workflow run ci.yml --ref "$branch"
  echo "Cut $branch. ship-release ships it on Saturday."
}

main "$@"

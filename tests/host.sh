#!/bin/bash
# Test what claude-box does on the host: what it mounts read-only, what it
# reports after a session, and that sessions do not overlap. The container
# engines are stand-ins that run the "session" directly on this computer, so
# this needs neither Docker nor Podman.
#   tests/host.sh [SCRIPT...]     (default: the three scripts in this repository)
set -uo pipefail
cd -- "$(dirname -- "$0")/.." || exit 1
[ $# -gt 0 ] || set -- ./claude-box ./claude-box-docker ./claude-box-colima

# Separately: if mktemp fails, cd "" stays here, and the cleanup would delete this repository.
T=$(mktemp -d) && T=$(cd -- "$T" && pwd -P) || exit 1
trap 'rm -rf "${T:?}"' EXIT
export LOG="$T/log" OUT="$T/out"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

mkdir "$T/bin"
cat > "$T/bin/docker" <<'STUB'
#!/bin/bash
# docker, podman and colima in one. $SESSION is what runs "in the container".
printf '%s\n' "${0##*/} $*" >> "$LOG"
case "${0##*/} ${1:-}" in
  'podman info') echo true ;;
  'podman machine') [ "$2" != ssh ] || echo vm-private ;;
  'colima ssh') echo vm-private ;;
  *' build')
    file='' context=''
    while [ $# -gt 0 ]; do
      case "$1" in -f) file=$2; shift ;; -t) shift ;; *) context=$1 ;; esac
      shift
    done
    # Unlike Podman, Docker does not look for a Containerfile by itself.
    [ -n "$file" ] || file="$context/Dockerfile"
    if [ "$file" = - ]; then cat >/dev/null; elif [ ! -f "$file" ]; then echo "no $file" >&2; exit 1; fi ;;
  *' inspect') echo 10.0.0.2 ;;
  *' --version') echo 'Docker version 29.0.0' ;;
  *' run')
    [ "$2" != -d ] || exit 0    # Podman's gateway
    for a in "$@"; do
      case "$a" in *:/probe) echo 1000:1000; touch "${a%:/probe}/file"; exit ;; esac
    done
    while [ $# -gt 0 ] && [ "$1" != -w ]; do shift; done
    cd "$2" && exec bash -c "$SESSION" ;;
esac
STUB
chmod +x "$T/bin/docker"
cp "$T/bin/docker" "$T/bin/podman"
cp "$T/bin/docker" "$T/bin/colima"
printf '#!/bin/sh\necho Darwin\n' > "$T/bin/uname"
chmod +x "$T/bin/uname"

failed=0
ok() { echo "  ok    $1"; }
bad() { echo "  FAIL  $1"; sed 's/^/        | /' "$OUT"; failed=1; }

# A new home directory with one repository, in $repo.
new_repo() {
  H=$(mktemp -d "$T/home.XXXXXX")
  repo="$H/code/r"
  mkdir -p "$repo" "$H/.config/claude-box"
  echo "$H/code" > "$H/.config/claude-box/colima-dir"
  (
    cd "$repo" || exit 1
    git init -q .
    git symbolic-ref HEAD refs/heads/main
    echo 1 > f; git add f; git commit -qm 1
    git checkout -qb side; echo side > f; git commit -qam side
    echo x > g; git add g; git commit -qm side2
    git checkout -q main; echo main > f; git commit -qam main
  ) >/dev/null 2>&1
}

# Run a session that must end within 20 seconds. Sets rc; 142 means it hung.
session() {  # SESSION [ARGS...]
  local commands=$1
  shift
  : > "$LOG"
  rc=0
  (
    cd "$repo" || exit 1
    HOME="$H" PATH="$T/bin:$PATH" SESSION="$commands" \
      exec perl -e 'alarm 20; exec @ARGV' "$script" "$@"
  ) > "$OUT" 2>&1 </dev/null || rc=$?
}

reports() {  # WHAT TEXT
  if [ "$rc" -eq 0 ] && grep WARNING "$OUT" >/dev/null && grep -F -- "$2" "$OUT" >/dev/null; then
    ok "$1"
  else
    bad "$1 (status $rc)"
  fi
}

quiet() {  # WHAT
  if [ "$rc" -eq 0 ] && ! grep WARNING "$OUT" >/dev/null; then ok "$1"; else bad "$1 (status $rc)"; fi
}

test_script() {
  new_repo
  case "$source" in
    *docker*) session true setup ;;
    *) session true setup "$H/code" ;;
  esac
  if [ "$rc" -eq 0 ] && [ "$(grep -c ' build ' "$LOG")" -eq 2 ]; then
    ok 'setup builds both images'
  else
    bad "setup builds both images (status $rc)"
  fi

  new_repo
  session 'echo change >> f; mkdir d; echo x > d/HEAD'
  quiet 'an ordinary session gives no warning'

  new_repo
  session 'git init -q --bare evil'
  reports 'reports a planted bare repository' "$repo/evil"
  session true
  if [ "$rc" -eq 1 ] && grep 'not starting' "$OUT" >/dev/null; then
    ok 'does not start again until you have looked'
  else
    bad "does not start again until you have looked (status $rc)"
  fi

  new_repo
  session 'git init -q --bare evil; rm evil/config; mkfifo evil/config'
  reports 'a named pipe in a planted repository does not hang the check' "$repo/evil"

  new_repo
  session 'mkdir -p sub; git init -q sub'
  reports 'reports a planted nested repository' "$repo/sub/.git"

  new_repo
  git init -q --bare "$repo/bare"
  session true
  if grep -F -- "-v $repo/bare:$repo/bare:ro" "$LOG" >/dev/null; then
    ok 'an existing bare repository is read-only'
  else
    bad 'an existing bare repository is read-only'
  fi

  new_repo
  git init -q --bare "$repo/bare"
  rm "$repo/bare/HEAD"
  ln -s refs/heads/none "$repo/bare/HEAD"
  session true
  if grep -F -- "-v $repo/bare:$repo/bare:ro" "$LOG" >/dev/null; then
    ok 'also when its HEAD is a symbolic link to a missing branch'
  else
    bad 'also when its HEAD is a symbolic link to a missing branch'
  fi

  new_repo
  (cd "$repo" && git checkout -q side && git rebase main) >/dev/null 2>&1
  if [ ! -d "$repo/.git/rebase-merge" ]; then bad 'test setup: no paused rebase'; fi
  session true --allow-commits
  quiet 'an untouched paused rebase gives no warning'
  session 'echo "exec id" >> .git/rebase-merge/git-rebase-todo' --allow-commits
  reports 'reports a command added to a paused rebase' "$repo/.git/rebase-merge/git-rebase-todo"

  new_repo
  (cd "$repo" && git checkout -q side && git rebase main) >/dev/null 2>&1
  session 'echo x/y > .git/rebase-merge/strategy' --allow-commits
  reports 'reports a merge program added to a paused rebase' "$repo/.git/rebase-merge/strategy"

  new_repo
  (cd "$repo" && git cherry-pick main..side) >/dev/null 2>&1
  if [ ! -d "$repo/.git/sequencer" ]; then bad 'test setup: no paused cherry-pick'; fi
  session 'git config -f .git/sequencer/opts options.strategy x/y' --allow-commits
  reports 'reports a merge program added to a paused cherry-pick' "$repo/.git/sequencer/opts"

  new_repo
  (cd "$repo" && git checkout -q side && git rebase main) >/dev/null 2>&1
  session 'echo "exec id" >> .git/rebase-merge/git-rebase-todo; rm .git/HEAD; mkfifo .git/HEAD' --allow-commits
  reports 'a named pipe as .git/HEAD does not hang the check' "$repo/.git/rebase-merge/git-rebase-todo"

  local first second pid i
  for first in claude-box other-name; do
    for second in claude-box claude-box-x other-name; do
      new_repo
      cp "$source" "$T/run/$first"
      cp "$source" "$T/run/$second"
      (
        cd "$repo" || exit 1
        HOME="$H" PATH="$T/bin:$PATH" LOG=/dev/null \
          SESSION='touch started; while [ ! -e stop ]; do sleep 0.1; done' \
          exec "$T/run/$first"
      ) >/dev/null 2>&1 </dev/null &
      pid=$!
      i=0
      until [ -e "$repo/started" ] || [ "$i" -ge 100 ]; do sleep 0.1; i=$((i + 1)); done
      script="$T/run/$second"
      session true
      if [ "$rc" -eq 1 ] && grep 'already open in another session' "$OUT" >/dev/null &&
         ! grep "claude-box-$pid" "$LOG" >/dev/null; then
        ok "a session of '$first' keeps '$second' out of the same repository"
      else
        bad "a session of '$first' keeps '$second' out of the same repository (status $rc)"
      fi
      touch "$repo/stop"
      wait "$pid"
    done
  done
}

mkdir "$T/run"
for source in "$@"; do
  echo "$source"
  script="$T/run/claude-box"
  cp "$source" "$script" || exit 1
  test_script
done
[ "$failed" -eq 0 ] && echo 'All passed.'
exit "$failed"

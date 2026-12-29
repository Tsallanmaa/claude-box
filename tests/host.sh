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

export BOXES="$T/boxes"      # a file for each running container
mkdir "$T/bin" "$BOXES"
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
  *' container') [ ! -e "$BOXES/${!#}" ] || echo true ;;
  *' rm') for a in "$@"; do case "$a" in claude-box-*) rm -f -- "${BOXES:?}/${a:?}" ;; esac; done ;;
  *' exec')
    while [ $# -gt 0 ] && [ "$1" != -w ]; do shift; done
    [ $# -gt 0 ] || exit 0      # not a start of Claude
    [ -e "$BOXES/$3" ] || { echo "no container $3" >&2; exit 1; }
    cd "$2" && exec bash -c "$SESSION" "$3" ;;
  *' --version') echo 'Docker version 29.0.0' ;;
  *' run')
    for a in "$@"; do
      case "$a" in */claude-box-probe.*/config:ro)
        d=${a%%/config:*}
        echo x > "$d/ok"
        [ -z "${LEAK:-}" ] || echo x >> "$d/config"
        exit ;;
      esac
      case "$a" in *:/probe) echo 1000:1000; touch "${a%:/probe}/file"; exit ;; esac
    done
    detached=false name=
    while [ $# -gt 0 ] && [ "$1" != -w ]; do
      case "$1" in -d) detached=true ;; --name) name=$2 ;; esac
      shift
    done
    touch "$BOXES/$name"
    ! $detached || exit 0       # Podman's gateway, or the container of --ide
    cd "$2" && bash -c "$SESSION"
    status=$?
    rm -f -- "${BOXES:?}/${name:?}"
    exit "$status" ;;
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

  new_repo
  git -C "$repo" config include.path ../conf/inc
  git -C "$repo" config core.hooksPath tools/hooks
  session 'ls -d conf/inc tools/hooks > seen'
  quiet 'missing files that git settings name give no warning'
  expect 'they exist during the session' [ "$(grep -c . "$repo/seen")" -eq 2 ]
  expect 'the settings file is read-only' logged "-v $repo/conf/inc:$repo/conf/inc:ro "
  expect 'the hooks folder is read-only' logged "-v $repo/tools/hooks:$repo/tools/hooks:ro "
  expect 'and are gone afterwards' [ ! -e "$repo/conf" -a ! -e "$repo/tools" ]

  new_repo
  rmdir "$repo/.git/branches" 2>/dev/null
  find "$repo/.git" | sort > "$T/before"
  session true --allow-commits
  expect 'legacy remotes are read-only' logged "-v $repo/.git/remotes:$repo/.git/remotes:ro -v $repo/.git/branches:$repo/.git/branches:ro "
  find "$repo/.git" | sort > "$T/after"
  expect '--allow-commits leaves nothing behind in .git' cmp "$T/before" "$T/after"

  new_repo
  session 'mkdir sub; ln -s /nowhere sub/.git'
  session true
  expect 'explains a planted link before refusing it' refused 'since the last session'

  # This process is alive and has claude-box in its command, but started at another time.
  new_repo
  mkdir -p "$H/.config/claude-box/state/active"
  printf '%s\n' claude-box "$repo" start=1 'single x' > "$H/.config/claude-box/state/active/$$"
  session true
  quiet 'a reused process id does not lock a repository'

  new_repo
  background 'touch started; until [ -e stop ]; do sleep 0.1; done'
  until_true exists "$repo/started"
  expect 'test setup: the container runs' exists "$BOXES/claude-box-$pid"
  kill -9 "$pid"
  wait "$pid" 2>/dev/null
  expect 'the container of a killed session is removed' until_true missing "$BOXES/claude-box-$pid"
  touch "$repo/stop"

  # As if the disk ignored case.
  new_repo
  sed 's/^ignores_case() .*/ignores_case() { true; }/' "$source" > "$T/run/claude-box-nocase"
  chmod +x "$T/run/claude-box-nocase"
  script="$T/run/claude-box-nocase"
  session true --allow-commits
  quiet 'ignored case: --allow-commits works if mounts hold'
  LEAK=1 session true --allow-commits
  expect 'ignored case: --allow-commits is refused if they do not' refused 'ignores case'
  expect 'the test file is removed' [ -z "$(find "$repo/.git" -name 'claude-box-probe*')" ]
  session 'git config branch.main.remote origin; git config branch.main.merge refs/heads/main'
  quiet 'ignored case: branch tracking gives no warning'
  session 'git config core.fsmonitor x'
  reports 'ignored case: reports changed git settings' "$repo/.git/config"
  new_repo
  session 'echo x > .git/hooks/pre-commit'
  reports 'ignored case: reports a changed hook' "$repo/.git/hooks/pre-commit"
  script="$T/run/claude-box"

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

# Wait up to 15 seconds.
until_true() {  # COMMAND...
  local i=0
  until "$@"; do i=$((i + 1)); [ "$i" -lt 150 ] || return 1; sleep 0.1; done
}
exists() { [ -e "$1" ]; }
missing() { [ ! -e "$1" ]; }
boxes() { find "$BOXES" -name 'claude-box-[0-9]*' | wc -l | tr -d ' '; }
all_ended() {
  local state="$H/.config/claude-box/state"
  [ -z "$(ls "$state/active")" ] && [ -z "$(ls "$state/ide")" ] && [ "$(boxes)" -eq 0 ]
}
expect() {  # WHAT COMMAND...
  local what=$1
  shift
  if "$@"; then ok "$what"; else bad "$what (status $rc)"; fi
}
refused() { [ "$rc" -eq 1 ] && grep -F -- "$1" "$OUT" >/dev/null; }
logged() { grep -E -- "$1" "$LOG" >/dev/null; }

# Start a session in the background. Sets pid.
background() {  # SESSION [ARGS...]
  local commands=$1
  shift
  (
    cd "$repo" || exit 1
    HOME="$H" PATH="$T/bin:$PATH" SESSION="$commands" exec "$script" "$@"
  ) >> "$OUT" 2>&1 </dev/null &
  pid=$!
}

test_ide() {
  local i pids started old output
  new_repo
  touch "$H/claude"
  CLAUDE_CODE_ENTRYPOINT=x CLAUDE_CODE_OAUTH_TOKEN=y session 'exit 7' --ide -- "$H/claude" auth status
  expect '--ide passes on the exit status' [ "$rc" -eq 7 ]
  expect "--ide leaves out the extension's own claude" logged ' claude auth status$'
  expect "--ide passes on the extension's variables" logged ' exec .*-e CLAUDE_CODE_ENTRYPOINT '
  expect '--ide passes on no other variables' [ "$(grep -c OAUTH "$LOG")" -eq 0 ]
  expect 'the container of --ide ends after its last user' until_true all_ended

  new_repo
  started=$(date +%s)
  # This ends when nothing holds the pipe any more.
  output=$(cd "$repo" && HOME="$H" PATH="$T/bin:$PATH" SESSION='echo hello' "$script" --ide 2>&1 </dev/null)
  expect 'the output of --ide arrives' [ "$output" = hello ]
  expect 'the keeper does not hold on to the pipes' [ $(($(date +%s) - started)) -lt 5 ]
  until_true all_ended

  new_repo
  : > "$OUT"
  pids=()
  for i in 1 2 3 4 5 6; do background 'echo "$0" >> boxes; sleep 1' --ide; pids+=("$pid"); done
  rc=0
  for i in "${pids[@]}"; do wait "$i" || rc=$?; done
  expect 'six starts of --ide at the same moment all work' [ "$rc" -eq 0 ]
  expect 'they share one container' [ "$(sort "$repo/boxes" | uniq -c | awk '{ print NR, $1 }')" = '1 6' ]
  # Not with sleep at the end: bash would become sleep, and look like someone else.
  background 'touch started; sleep 9; true' --ide
  until_true exists "$repo/started"
  sleep 7
  expect 'the container stays while it is used' [ "$(boxes)" -eq 1 ]
  session true --ide --web
  expect '--ide does not join a session with other options' refused 'other options'
  git init -q "$H/code/other"
  session true --ide "$repo" "$H/code/other"
  expect '--ide does not join a session with other repositories' refused 'other repositories'
  wait "$pid"
  until_true all_ended

  new_repo
  background 'touch started; until [ -e stop ]; do sleep 0.1; done' --ide
  until_true exists "$repo/started"
  kill -9 "$pid"
  wait "$pid" 2>/dev/null
  expect 'the container of --ide ends after its last user is killed' until_true all_ended
  expect 'what a killed start left running is ended' logged "exec claude-box-[0-9]+ sh -c .* $pid\$"

  new_repo
  background 'touch started; until [ -e stop ]; do sleep 0.1; done' --ide
  until_true exists "$repo/started"
  old=$(ls "$H/.config/claude-box/state/active")
  kill -9 "$old"
  touch "$repo/stop"
  wait "$pid"
  session true --ide
  expect '--ide recovers from a killed keeper' [ "$rc" -eq 0 ]
  expect 'and removes its container' [ ! -e "$BOXES/claude-box-$old" ]
  expect 'and leaves nothing behind' until_true all_ended

  new_repo
  background 'touch started; until [ -e stop ]; do sleep 0.1; done'
  until_true exists "$repo/started"
  session 'echo "in $0"' --ide
  expect '--ide joins an ordinary session' grep -q "in claude-box-$pid" "$OUT"
  touch "$repo/stop"
  wait "$pid"

  new_repo
  session 'git init -q --bare evil' --ide
  until_true all_ended
  session true --ide
  expect '--ide does not start after git data was planted' refused "$repo/evil"

  new_repo
  session true --ide --allow-commits
  expect '--ide refuses --allow-commits' refused 'does not go with'
}

mkdir "$T/run"
for source in "$@"; do
  echo "$source"
  script="$T/run/claude-box"
  cp "$source" "$script" || exit 1
  test_script
  script="$T/run/claude-box"
  test_ide
done
[ "$failed" -eq 0 ] && echo 'All passed.'
exit "$failed"

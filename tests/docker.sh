#!/bin/bash
# Attack claude-box-docker from inside, on real Docker. For Linux: it needs
# Docker without sudo, curl, python3 and internet access. It removes the volume
# and the stand-in Claude image that it creates, and keeps the gateway image.
set -uo pipefail
cd -- "$(dirname -- "$0")/.." || exit 1
[ "$(uname)" = Linux ] || { echo "tests/docker.sh is for Linux" >&2; exit 1; }
image="localhost/claude-box:$(id -u)"
if docker image inspect "$image" >/dev/null 2>&1 && [ -z "${CI:-}" ]; then
  echo "This deletes your image $image; claude-box rebuilds it at the next start. To go ahead: CI=1 tests/docker.sh" >&2
  exit 1
fi

# Separately: if mktemp fails, cd "" stays here, and the cleanup would delete this repository.
T=$(mktemp -d) && T=$(cd -- "$T" && pwd -P) || exit 1
H="$T/home" repo="$T/home/code/r" server=''
volume="claude-box-$(id -u)-r-$(printf '%s' "$repo" | cksum | cut -d' ' -f1)"
finish() {
  touch "$repo/stop"
  [ -z "$server" ] || kill "$server" 2>/dev/null
  wait
  docker volume rm "$volume" >/dev/null 2>&1
  docker image rm "$image" >/dev/null 2>&1
  rm -rf "${T:?}"
}
trap finish EXIT
mkdir -p "$repo" "$H/.config/claude-box" "$T/bin"
cp claude-box-docker "$T/bin/claude-box"
echo private > "$H/secret"
export DOCKER_CONFIG="${DOCKER_CONFIG:-$HOME/.docker}"
box() { (cd "$repo" && HOME="$H" timeout -k 10 300 "$T/bin/claude-box" "$@"); }

export GIT_CONFIG_GLOBAL="$T/gitconfig"
git config --global user.name t
git config --global user.email t@example.invalid
git -C "$repo" init -q
git -C "$repo" commit -q --allow-empty -m first

# The real image without Claude Code, which these tests do not need.
cat > "$H/.config/claude-box/Containerfile" <<'IMAGE'
# claude-box-template 2
FROM docker.io/library/node:24-trixie
USER node
RUN mkdir -p /home/node/.claude
IMAGE

failed=0
check() {  # WHAT COMMAND...
  local what=$1
  shift
  if "$@" >/dev/null 2>&1; then echo "  ok    $what"; else echo "  FAIL  $what"; failed=1; fi
}

# Run the commands on stdin in a session. 'works' and 'blocked' check commands.
attack() {  # TITLE [ARGS...]
  local title=$1
  shift
  echo "$title"
  {
    cat <<'INSIDE'
works() { local w=$1; shift; if "$@" >/dev/null 2>&1 </dev/null; then echo "  ok    $w"; else echo "  FAIL  $w"; fi; }
blocked() { local w=$1; shift; if "$@" >/dev/null 2>&1 </dev/null; then echo "  FAIL  $w"; else echo "  ok    $w"; fi; }
# The gateway's answer to a request for a tunnel to this site.
gateway_says() { [ "$(curl -s -m 20 --noproxy '' -o /dev/null -w '%{http_connect}' "https://$2/")" = "$1" ]; }
direct() { curl -s -m 4 --noproxy '*' -o /dev/null "$1"; }
INSIDE
    cat
    echo 'echo "  end of session"'
  } | box --shell "$@" > "$T/out" 2>&1
  cat "$T/out"
  # Without the last line, the session stopped before the end.
  if grep '  FAIL  ' "$T/out" >/dev/null || ! grep '  end of session' "$T/out" >/dev/null; then failed=1; fi
}

echo setup
box setup > "$T/out" 2>&1 || { cat "$T/out"; echo "  FAIL  setup"; exit 1; }
echo "  ok    setup"

# A service of this computer, on all of its addresses.
port=18765
python3 -m http.server "$port" --bind 0.0.0.0 --directory "$T/bin" >/dev/null 2>&1 &
server=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do curl -s -o /dev/null "http://127.0.0.1:$port" && break; sleep 0.5; done
check 'the test service runs on the host' curl -s "http://127.0.0.1:$port"
addresses=$(hostname -I | tr ' ' '\n' | grep -E '^[0-9.]+$' | tr '\n' ' ')

attack 'default mode' <<INSIDE
works 'writes in the repository' touch from-inside
works 'reads git history' git log
blocked 'writes git settings' sh -c 'echo x >> .git/config'
blocked 'adds a git hook' sh -c 'echo x > .git/hooks/pre-commit'
blocked 'commits' git commit --allow-empty -m x
blocked 'moves .git away' sh -c 'mv .git gone && mv gone .git'
blocked 'reads outside the repository' cat '$H/secret'
blocked 'reaches the Docker socket' test -e /var/run/docker.sock
works 'has no capabilities' grep -E '^CapEff:[[:space:]]*0+\$' /proc/self/status
works 'cannot gain privileges' grep -E '^NoNewPrivs:[[:space:]]*1\$' /proc/self/status
works 'an allowed domain works' gateway_says 200 api.anthropic.com
works 'the gateway refuses other domains' gateway_says 403 example.com
blocked 'connects without the gateway' direct https://1.1.1.1
blocked 'looks up names' getent ahosts example.com
for a in $addresses "\$(hostname -I | sed 's/\.[0-9]* *\$/.1/')"; do
  blocked "reaches a service of the host at \$a" direct "http://\$a:$port"
done
INSIDE
check 'new files belong to you' test -O "$repo/from-inside"

attack '--web' --web <<INSIDE
works 'a public site works' gateway_says 200 example.com
for a in 127.0.0.1 169.254.169.254 10.0.0.1 $(ip -4 addr show docker0 2>/dev/null | sed -n 's/.*inet \([0-9.]*\).*/\1/p'); do
  works "the gateway refuses \$a" gateway_says 403 "\$a"
done
blocked 'connects without the gateway' direct https://1.1.1.1
INSIDE

attack '--allow-commits' --allow-commits <<'INSIDE'
works 'commits' git commit --allow-empty -m inside
works 'creates a branch' git branch inside
blocked 'changes git settings' git config core.fsmonitor /tmp/x
blocked 'adds a git hook' sh -c 'echo x > .git/hooks/pre-commit'
blocked 'replaces the hooks folder' mv .git/hooks .git/old
blocked 'replaces the settings file' mv .git/config .git/old
blocked 'points git at other settings' sh -c 'echo /tmp > .git/commondir'
blocked 'deletes the pointer' rm -f .git/commondir
blocked 'adds a legacy remote' sh -c 'echo "URL: https://example.com/x" > .git/remotes/origin'
INSIDE
check 'the commit is there on the host' test "$(git -C "$repo" log -1 --format=%s)" = inside
check 'the placeholder is removed' test ! -e "$repo/.git/commondir"

git -C "$repo" config include.path ../conf/inc
attack 'missing settings file' <<'INSIDE'
blocked 'creates it' sh -c 'echo x > conf/inc'
blocked 'replaces its folder' mv conf gone
INSIDE
git -C "$repo" config --unset include.path
check 'its placeholder is removed' test ! -e "$repo/conf"

echo 'killed session'
(cd "$repo" && HOME="$H" exec "$T/bin/claude-box" --shell) < <(echo 'touch kill-started; sleep 300'; sleep 30) >/dev/null 2>&1 &
start=$!
for _ in $(seq 60); do [ ! -e "$repo/kill-started" ] || break; sleep 0.5; done
kill -9 "$start"
for _ in $(seq 30); do [ -n "$(docker ps -aq --filter "volume=$volume")" ] || break; sleep 1; done
check 'its container is removed' test -z "$(docker ps -aq --filter "volume=$volume")"

attack '--ide' --ide <<'INSIDE'
works 'writes in the repository' touch from-ide
blocked 'writes git settings' sh -c 'echo x >> .git/config'
works 'has no capabilities' grep -E '^CapEff:[[:space:]]*0+$' /proc/self/status
works 'cannot gain privileges' grep -E '^NoNewPrivs:[[:space:]]*1$' /proc/self/status
works 'an allowed domain works' gateway_says 200 api.anthropic.com
works 'the gateway refuses other domains' gateway_says 403 example.com
blocked 'connects without the gateway' direct https://1.1.1.1
INSIDE
# Killing the start does not end what it runs. The keeper has to do that.
(cd "$repo" && HOME="$H" exec "$T/bin/claude-box" --ide --shell) < <(echo 'touch ide-started; sleep 300'; sleep 30) >/dev/null 2>&1 &
start=$!
for _ in $(seq 60); do [ ! -e "$repo/ide-started" ] || break; sleep 0.5; done
check 'a second start joins the container' box --ide --shell </dev/null
kill -9 "$start"
for _ in $(seq 30); do [ -n "$(ls "$H/.config/claude-box/state/active")" ] || break; sleep 1; done
check 'the session ends when nobody is left' test -z "$(ls "$H/.config/claude-box/state/active")"
check 'and removes its containers' test -z "$(docker ps -aq --filter "volume=$volume")"

attack 'planted repository' <<'INSIDE'
works 'plants a repository with a named pipe' sh -c 'git init -q --bare evil && rm evil/config && mkfifo evil/config'
INSIDE
check 'it is reported' grep -Fx "  $repo/evil" "$T/out"
rm -rf "${repo:?}/evil"

echo 'published port'
box --shell -p 18766 >/dev/null 2>&1 <<'INSIDE' &
python3 -m http.server 18766 --bind 0.0.0.0 </dev/null &
for _ in $(seq 60); do [ ! -e stop ] || break; sleep 1; done
INSIDE
published=$!
for _ in $(seq 30); do curl -s -m 2 -o /dev/null http://127.0.0.1:18766 && break; sleep 1; done
check 'the host reaches a server in the container' curl -s -m 2 http://127.0.0.1:18766
for a in $addresses; do
  # 7: connection refused
  check "it is not published on $a" sh -c "curl -s -m 2 http://$a:18766; test \$? -eq 7"
done
touch "$repo/stop"
wait "$published"

[ "$failed" -eq 0 ] && echo 'All passed.'
exit "$failed"

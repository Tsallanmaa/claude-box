setup() {
  need_podman
  [ $# -eq 1 ] || die "usage: claude-box setup DIR"
  local dir home
  dir=$(cd -- "$1" 2>/dev/null && pwd -P) || die "no such directory: $1"
  home=$(real_home)
  case "$home/" in "${dir%/}/"*) die "refusing to share $dir: it contains your home directory" ;; esac
  check_path "$dir"
  if [ -n "$(podman machine list --quiet)" ]; then
    die "a Podman machine already exists, so I left it alone. See 'podman machine list'."
  fi
  # An explicit --volume replaces Podman's default mounts (all of /Users).
  podman machine init --cpus 4 --memory 8192 --volume "$dir:$dir"
  podman machine start
  build
  build_gateway
  echo "Ready. cd into a repository under $dir and run: claude-box"
  if [ "$(git config --global --get safe.bareRepository || true)" != explicit ]; then
    echo "Recommended on your Mac: git config --global safe.bareRepository explicit"
  fi
}

ensure_running() {
  need_podman
  if ! podman info >/dev/null 2>&1; then
    [ -n "$(podman machine list --quiet 2>/dev/null)" ] ||
      die "there is no Podman machine yet. Run: claude-box setup DIR"
    podman machine start >&2 || die "could not start the Podman machine (see Podman's message above)"
  fi
  [ "$(podman info --format '{{.Host.Security.Rootless}}')" = true ] ||
    die "Podman is in rootful mode. Run: podman machine stop; podman machine set --rootful=false; podman machine start"
  check_vm_share
}

# The container only sees what this script mounts, but the VM is the second
# wall: say so if it shares the whole home directory (Podman's default).
# 'podman machine inspect' does not report mounts, so look from inside the VM.
check_vm_share() {
  [ "$(uname)" = Darwin ] || return 0
  local lib seen
  lib="$(real_home)/Library"
  seen=$(podman machine ssh "if [ -e $(printf '%q' "$lib") ]; then echo vm-shared; else echo vm-private; fi" </dev/null 2>/dev/null || true)
  case "$seen" in
    *vm-private*) ;;
    *vm-shared*) warn "the Podman machine shares your whole home directory. A VM made by 'claude-box setup DIR' shares only DIR." ;;
    *) warn "could not check which folders the Podman machine shares" ;;
  esac
}


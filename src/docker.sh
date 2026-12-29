setup() {
  [ $# -eq 0 ] || die "setup takes no arguments with Docker"
  ensure_running
  build_gateway
  build
  echo "Ready. cd into a repository and run: claude-box"
  if [ "$(git config --global --get safe.bareRepository || true)" != explicit ]; then
    echo "Recommended on your computer: git config --global safe.bareRepository explicit"
  fi
}

ensure_running() {
  # Root's files would need a container that runs as the real root.
  [ "$(id -u)" != 0 ] || die "do not run claude-box as root or with sudo"
  command -v docker >/dev/null || die "docker not found. Install it from https://docs.docker.com/get-docker/"
  case "$(docker --version 2>/dev/null)" in
    *[Pp]odman*) die "'docker' is Podman here. This version of claude-box needs Docker." ;;
  esac
  docker info >/dev/null 2>&1 ||
    die "cannot reach Docker. Is it running, and may your user use it? 'docker info' shows the error."
}

# SELinux keeps containers away from your files. Relabelling whole repositories
# would change them for everything else, so switch the label off instead.
selinux=()
[ ! -e /sys/fs/selinux/enforce ] || selinux=(--security-opt label=disable)

#@include try-user.sh
# Print the UID:GID that Claude must have in the container for its files to be
# yours outside. That depends on the kind of Docker: usually your own ids on
# Linux, 0:0 in rootless Docker (where root in a container is you), and anything
# in Docker Desktop on a Mac. So try it out.
container_user() {
  local dir="$STATE_DIR/probe.$$" owner ids=''
  mkdir -p "$STATE_DIR"
  rm -rf "$dir"
  mkdir -m 700 "$dir"
  if owner=$(try_user "$dir" 1000:1000); then
    ids=1000:1000
    [ "$(uname)" = Darwin ] || ids="1000:${owner#*:}"
  fi
  case "$ids" in
    ''|*:65534)
      ids=$owner
      case "$ids" in
        ''|*65534*) ids='' ;;
        *) try_user "$dir" "$ids" >/dev/null || ids='' ;;
      esac ;;
  esac
  rm -rf "$dir"
  [ -n "$ids" ] || die "containers cannot write to your files with this Docker setup (userns-remap and remote Docker hosts are not supported)"
  printf '%s\n' "$ids"
}


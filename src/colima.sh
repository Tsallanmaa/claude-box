setup() {
  need_colima
  check_colima_version
  [ $# -eq 1 ] || die "usage: claude-box setup DIR"
  local dir home
  dir=$(cd -- "$1" 2>/dev/null && pwd -P) || die "no such directory: $1"
  home=$(real_home)
  case "$home/" in "${dir%/}/"*) die "refusing to share $dir: it contains your home directory" ;; esac
  check_path "$dir"
  # Colima splits --mount on commas and reads quotes in it.
  case "$dir" in *[,\"]*) die "Colima cannot share a folder with a comma or a double quote in its path: $dir" ;; esac
  if vm_exists; then
    die "the Colima VM '$PROFILE' already exists, so I left it alone. To start over (this deletes the Claude logins and history in it): colima delete --data --profile $PROFILE"
  fi
  mkdir -p "$CONF_DIR"
  printf '%s\n' "$dir" > "$SHARE_FILE"
  shared=$dir
  # --template=false: your own Colima defaults could share more folders.
  start_vm "$dir" --template=false --runtime docker --cpu 4 --memory 8 \
    --ssh-agent=false --ssh-config=false --network-address=false ||
    die "could not create the Colima VM (see Colima's message above). Before you try again: colima delete --data --profile $PROFILE"
  build_gateway
  build
  echo "Ready. cd into a repository under $dir and run: claude-box"
  if [ "$(git config --global --get safe.bareRepository || true)" != explicit ]; then
    echo "Recommended on your Mac: git config --global safe.bareRepository explicit"
  fi
}

need_colima() {
  [ "$(uname)" = Darwin ] || die "this version of claude-box is for Colima on macOS. On Linux, use claude-box-docker."
  [ "$(id -u)" != 0 ] || die "do not run claude-box as root or with sudo"
  command -v colima >/dev/null || die "colima not found. Install it with: brew install colima"
  command -v docker >/dev/null || die "docker not found. Install the command line tool with: brew install docker"
}

# Older versions always share their cache folder too, which is in ~/Library.
check_colima_version() {
  local version major minor patch
  version=$(colima version 2>/dev/null | sed -n '1s/^colima version v\{0,1\}\([0-9][0-9.]*\).*/\1/p') || true
  [ -n "$version" ] || return 0   # a development build
  IFS=. read -r major minor patch _ <<<"$version"
  if [ $((major * 1000000 + ${minor:-0} * 1000 + ${patch:-0})) -lt 10003 ]; then
    die "Colima $version is too old: claude-box needs 0.10.3 or newer. Update it with: brew upgrade colima"
  fi
}

vm_exists() { colima list --json 2>/dev/null | grep "\"name\":\"$PROFILE\"" >/dev/null; }

# Always name the folder: without --mount, Colima could share your whole home
# directory. --activate=false leaves your current Docker context as it is.
start_vm() {  # DIR [COLIMA_ARGS...]
  local dir=$1
  shift
  COLIMA_SAVE_CONFIG=1 colima start --profile "$PROFILE" --activate=false --mount "$dir:w" "$@" </dev/null
}

# Sets 'shared' to the folder that the VM shares.
ensure_running() {
  need_colima
  shared=
  [ ! -f "$SHARE_FILE" ] || IFS= read -r shared < "$SHARE_FILE" || true
  [ -n "$shared" ] || die "there is no Colima VM for claude-box yet. Run: claude-box setup DIR"
  if ! docker info >/dev/null 2>&1; then
    vm_exists || die "there is no Colima VM for claude-box yet. Run: claude-box setup DIR"
    start_vm "$shared" >&2 || die "could not start the Colima VM (see Colima's message above)"
    docker info >/dev/null || die "cannot reach Docker in the Colima VM (see the message above)"
  fi
  check_vm_share
}

# The container only sees what this script mounts, but the VM is the second
# wall: say so if someone changed it to share the whole home directory.
check_vm_share() {
  local seen
  # shellcheck disable=SC2016
  seen=$(colima ssh --profile "$PROFILE" -- sh -c 'if [ -e "$0" ]; then echo vm-shared; else echo vm-private; fi' \
    "$(real_home)/Library" </dev/null 2>/dev/null || true)
  case "$seen" in
    *vm-private*) ;;
    *vm-shared*) warn "the Colima VM '$PROFILE' shares your whole home directory. One made by 'claude-box setup DIR' shares only DIR." ;;
    *) warn "could not check which folders the Colima VM shares" ;;
  esac
}

# Docker would mount an empty folder for a path that the VM does not have.
check_shared() {
  case "$1/" in "${shared%/}/"*) ;; *) die "$1 is outside $shared, the only folder that the Colima VM shares" ;; esac
}

#@include try-user.sh
# Print the UID:GID that Claude must have in the container for its files to be
# yours on the Mac. Prefer the owner that the VM shows, which depends on how it
# shares files: git refuses to work in a repository that someone else owns.
container_user() {
  local dir owner ids=''
  # It has to be in the shared folder, because the VM sees nothing else.
  dir=$(mktemp -d "$shared/.claude-box-probe.XXXXXX") || exit 1
  if owner=$(try_user "$dir" 1000:1000); then ids=1000:1000; fi
  case "$owner" in
    ''|0:*|1000:1000) ;;
    *) if try_user "$dir" "$owner" >/dev/null; then ids=$owner; fi ;;
  esac
  rm -rf "${dir:?}"
  [ -n "$ids" ] || die "containers cannot write to $shared. Does the Colima VM '$PROFILE' share it?"
  printf '%s\n' "$ids"
}


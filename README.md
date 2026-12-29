# claude-box

Run [Claude Code](https://claude.com/claude-code) in a container on macOS or Linux. It is similar to a devcontainer, but built to limit what Claude, and any code it runs, can reach:

- **Files:** only the git repositories you name, with `.git` read-only by default.
- **Network:** only the domains on an allowlist.
- **Credentials:** no SSH keys, tokens or shell environment from your computer.

There are two versions. Each is one self-contained Bash script, and you install the one you need as `claude-box`:

| Script | Container engine | Platform |
| --- | --- | --- |
| `claude-box` | Podman (rootless, in its own VM) | macOS |
| `claude-box-docker` | Docker | Linux, macOS |

On a Mac, prefer the Podman version: its VM sees only the folder you choose.

## Requirements

- Git and Bash (the Bash 3.2 that comes with macOS is enough)
- An account that can log in to Claude Code
- One of:
  - **Podman version:** [Podman](https://podman.io), for example from `brew install podman`, and enough memory for its VM, which `setup` creates with 4 CPUs and 8 GB
  - **Docker version:** [Docker](https://docs.docker.com/get-docker/) 20.10 or newer, usable without `sudo`. On Linux, use an up-to-date release

## Installation

Run these from this directory. Copy the script rather than symlinking it: if you open this repository in claude-box, Claude can edit the script here, and a symlink would run those edits on your computer.

### macOS with Podman

```sh
sudo mkdir -p /usr/local/bin
sudo install -m 755 claude-box /usr/local/bin/claude-box
claude-box setup ~/code
```

`setup` creates the Podman VM, sharing only the folder that holds your repositories, and builds the container images. If you already have a Podman machine, `setup` stops without changing it.

### Linux or macOS with Docker

```sh
sudo mkdir -p /usr/local/bin
sudo install -m 755 claude-box-docker /usr/local/bin/claude-box
claude-box setup
```

`setup` builds the container images and works out which user id lets Claude write to your files. Run `claude-box update` if you later switch to another kind of Docker, such as rootless. Remote Docker hosts and `userns-remap` are not supported.

### Recommended for both

Stop Git on your computer from automatically using bare repositories that may have been planted inside a project:

```sh
git config --global safe.bareRepository explicit
```

## Usage

Start Claude in the current repository:

```sh
cd ~/code/my-project
claude-box
```

Log in the first time you use each repository. Login, settings and history are kept between sessions, separately for each repository.

Other common tasks:

| Task | Command |
| --- | --- |
| Work on several repositories at once | `claude-box ~/code/api ~/code/web` |
| Let Claude commit, branch and stash | `claude-box --allow-commits` |
| Open a dev server at `localhost:3000` on your computer | `claude-box -p 3000` |
| Allow any public HTTPS site | `claude-box --web` |
| Pass arguments to Claude Code | `claude-box -- --continue` |
| Open a shell instead of Claude | `claude-box --shell` |
| Rebuild with the newest Claude Code | `claude-box update` |

Good to know:

- With several repositories, the first one is the working directory, and its login and history are used.
- With `-p`, the server inside the container must listen on `0.0.0.0`, not only on `localhost`.
- While an `--allow-commits` session is open, close editors and git-aware shell prompts in that repository.
- Your Git credentials are not in the container, so push from your computer.

To allow more domains, edit `~/.config/claude-box/allowed-domains`. The change applies from the next start. To add tools to the image, edit `~/.config/claude-box/Containerfile` and run `claude-box update`.

Run `claude-box --help` for all options.

## Security architecture

Each session gets its own Claude container, gateway container and internal network, which are removed when the session ends. The diagram shows the default network mode. The outer container box is a VM on macOS; with Docker Engine on Linux, the containers run directly on your computer.

```mermaid
flowchart LR
    subgraph mac["Your computer"]
        repos["Named repositories"]
        private["Other files, SSH keys, tokens"]
        browser["Browser"]
        subgraph vm["Podman VM, Docker Desktop VM or Linux host"]
            volume[("Per-repository volume:<br/>login, settings, history")]
            subgraph internal["Internal network (no direct internet)"]
                claude["Claude container<br/>non-root, no capabilities"]
                gateway["Gateway container<br/>allowlist proxy"]
            end
        end
    end
    allowed["Allowed domains"]
    other["Other sites, LAN"]

    repos <-->|"working tree: read-write"| claude
    repos -->|".git: read-only"| claude
    volume <--> claude
    claude -->|"only way out"| gateway
    gateway --> allowed
    browser -.->|"-p PORT, 127.0.0.1 only"| gateway
    gateway -.->|"published port"| claude
    private ~~~ claude
    gateway --x|"blocked"| other
```

### Layers

1. **Virtual machine (macOS).** Containers run in a VM, not directly on macOS. A Podman VM made by `claude-box setup` sees only the folder you chose, and claude-box warns if the VM shares your whole home directory. See [Podman and Docker compared](#podman-and-docker-compared) for Docker.
2. **Container.** Claude runs with all Linux capabilities dropped, privilege escalation disabled and a process limit. It runs as a non-root user, or in rootless Docker as a container root that has only your own user's rights outside.
3. **Files.** Only the named repositories are mounted. claude-box refuses to mount your home directory itself, hidden folders directly under it, or `~/Library`.
4. **Git data.** Git hooks and settings can make Git run programs on your computer, so they are always read-only. By default, so is the rest of `.git`. `--allow-commits` opens it for commits but keeps hooks, settings, submodule data and worktree data protected.
5. **Network.** The Claude container is attached only to the internal network. Its only way out is the gateway, which refuses domains that are not on the allowlist.
6. **Check after the session.** claude-box lists new or replaced Git data that could make Git on your computer run programs. If you have not dealt with it by the next start, claude-box asks before opening that repository.

### Network modes

| Mode | Reachable from the container |
| --- | --- |
| Default | Domains in `allowed-domains`, including their subdomains |
| `--web` | Any public IPv4 address, HTTPS on port 443 only; your computer's services and LAN stay blocked |
| `--open-network` | Everything, including your LAN and services on your computer; no gateway is used |

With `--open-network`, the Docker version reaches your computer's services as `host.docker.internal`. On Linux that covers only services that listen on more than `127.0.0.1`.

### Podman and Docker compared

The file, Git and network rules are the same. What differs is the wall behind the container, if code ever breaks out of it:

| Setup | Behind the container |
| --- | --- |
| Podman on macOS | Rootless Podman in a VM that shares only the folder you chose |
| Docker Desktop | A VM, which by default shares your home directory |
| Rootless Docker on Linux | No VM; your own user account |
| Regular Docker on Linux | No VM; the Docker daemon runs as root, so a breakout could take over the computer |

On Linux, [rootless Docker](https://docs.docker.com/engine/security/rootless/) is therefore the safer choice. On systems with SELinux, such as Fedora, the Docker version turns off SELinux separation for the Claude container, because it would otherwise block access to your repositories.

### What it does not protect against

- **Changed project files.** Claude can edit everything in the working tree, including build scripts, `package.json` and editor settings. Review changes before you run them or open the project on your computer.
- **Secrets in the repository.** Files such as `.env` are readable in the container.
- **Data sent to allowed sites.** Any reachable domain can also receive data, including your code and the Claude login stored in the container. The default list includes `github.com`, so keep the list short and use `--web` and `--open-network` with care.
- **Firewalled HTTPS on a public address.** If your computer has a public IP address of its own, as servers do, `--web` can reach its port 443 even if a firewall blocks that port from outside.
- **Git data used during a session.** The check runs after the session ends, so it cannot undo what an editor or shell prompt on your computer has already run.

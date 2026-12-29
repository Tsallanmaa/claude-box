# claude-box

Run [Claude Code](https://claude.com/claude-code) on your Mac inside a rootless Podman container. It is similar to a devcontainer, but built to limit what Claude, and any code it runs, can reach:

- **Files:** only the git repositories you name, with `.git` read-only by default.
- **Network:** only the domains on an allowlist.
- **Credentials:** no SSH keys, tokens or shell environment from your Mac.

Everything is in one Bash script, `claude-box`.

## Requirements

- macOS (the built-in Bash 3.2 is enough)
- [Podman](https://podman.io), for example from `brew install podman`
- Git
- An account that can log in to Claude Code
- Enough memory for the Podman VM, which `setup` creates with 4 CPUs and 8 GB

## Installation

1. From this directory, copy the script to a directory on your `PATH`:

   ```sh
   sudo mkdir -p /usr/local/bin
   sudo install -m 755 claude-box /usr/local/bin/claude-box
   ```

   Copy it rather than symlinking it. If you open this repository in claude-box, Claude can edit the script here, and a symlink would run those edits on your Mac.

2. Create the Podman VM, sharing only the folder that holds your repositories:

   ```sh
   claude-box setup ~/code
   ```

   This also builds the container images. If you already have a Podman machine, `setup` stops without changing it.

3. Recommended: stop Git on your Mac from automatically using bare repositories that may have been planted inside a project:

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
| Open a dev server at `localhost:3000` on your Mac | `claude-box -p 3000` |
| Allow any public HTTPS site | `claude-box --web` |
| Pass arguments to Claude Code | `claude-box -- --continue` |
| Open a shell instead of Claude | `claude-box --shell` |
| Rebuild with the newest Claude Code | `claude-box update` |

Good to know:

- With several repositories, the first one is the working directory, and its login and history are used.
- With `-p`, the server inside the container must listen on `0.0.0.0`, not only on `localhost`.
- While an `--allow-commits` session is open, close editors and git-aware shell prompts in that repository.
- Your Git credentials are not in the container, so push from your Mac.

To allow more domains, edit `~/.config/claude-box/allowed-domains`. The change applies from the next start. To add tools to the image, edit `~/.config/claude-box/Containerfile` and run `claude-box update`.

Run `claude-box --help` for all options.

## Security architecture

Each session gets its own Claude container, gateway container and internal network, which are removed when the session ends. The diagram shows the default mode.

```mermaid
flowchart LR
    subgraph mac["Your Mac"]
        repos["Named repositories"]
        private["Other files, SSH keys, tokens"]
        browser["Browser"]
        subgraph vm["Podman VM (shares only the setup folder)"]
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

1. **Virtual machine.** Containers run in the Podman VM, not directly on macOS. A VM made by `claude-box setup` sees only the folder you chose. claude-box warns if the VM shares your whole home directory.
2. **Container.** Podman runs rootless. Claude runs as a non-root user with all Linux capabilities dropped, privilege escalation disabled and a process limit.
3. **Files.** Only the named repositories are mounted. claude-box refuses to mount your home directory itself, hidden folders directly under it, or `~/Library`.
4. **Git data.** Git hooks and settings can make Git run programs on your Mac, so they are always read-only. By default, so is the rest of `.git`. `--allow-commits` opens it for commits but keeps hooks, settings, submodule data and worktree data protected.
5. **Network.** The Claude container is attached only to the internal network. Its only way out is the gateway, which refuses domains that are not on the allowlist.
6. **Check after the session.** claude-box lists new or replaced Git data that could make Git on your Mac run programs. If you have not dealt with it by the next start, claude-box asks before opening that repository.

### Network modes

| Mode | Reachable from the container |
| --- | --- |
| Default | Domains in `allowed-domains`, including their subdomains |
| `--web` | Any public IPv4 address, HTTPS on port 443 only; your Mac's services and LAN stay blocked |
| `--open-network` | Everything, including your Mac's localhost services and your LAN; no gateway is used |

### What it does not protect against

- **Changed project files.** Claude can edit everything in the working tree, including build scripts, `package.json` and editor settings. Review changes before you run them or open the project on your Mac.
- **Secrets in the repository.** Files such as `.env` are readable in the container.
- **Data sent to allowed sites.** Any reachable domain can also receive data, including your code and the Claude login stored in the container. The default list includes `github.com`, so keep the list short and use `--web` and `--open-network` with care.
- **Git data used during a session.** The check runs after the session ends, so it cannot undo what an editor or shell prompt on your Mac has already run.

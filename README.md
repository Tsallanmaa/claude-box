# claude-box

Runs [Claude Code](https://claude.com/claude-code) in a container that can only access:

- the git repositories you name, with `.git` read-only by default
- the domains on an allowlist

Your SSH keys, tokens and shell environment stay outside.

## Requirements

Git, a Claude Code login, and one of:

| Platform | Engine | Script |
| --- | --- | --- |
| macOS | [Podman](https://podman.io): `brew install podman` | `claude-box` |
| macOS | [Colima](https://github.com/abiosoft/colima) 0.10.3+: `brew install colima docker` | `claude-box-colima` |
| Linux, macOS | [Docker](https://docs.docker.com/get-docker/) 20.10+, usable without `sudo` | `claude-box-docker` |

On macOS, prefer Podman or Colima: their VM sees only the folder you choose. It gets 4 CPUs and 8 GB of memory.

## Installation

1. Install the script for your engine as `claude-box`:

   ```sh
   sudo mkdir -p /usr/local/bin
   sudo install -m 755 claude-box /usr/local/bin/claude-box          # Podman
   sudo install -m 755 claude-box-colima /usr/local/bin/claude-box   # or Colima
   sudo install -m 755 claude-box-docker /usr/local/bin/claude-box   # or Docker
   ```

   Don't symlink it: Claude could then change the installed script when you open this repository in claude-box.

2. Run the setup:

   ```sh
   claude-box setup ~/code   # Podman, Colima: the folder that holds your repositories
   claude-box setup          # Docker
   ```

3. Recommended: stop Git from using bare repositories hidden inside a project.

   ```sh
   git config --global safe.bareRepository explicit
   ```

Notes:

- **Podman:** setup stops if you already have a Podman machine.
- **Colima:** setup creates a separate VM and leaves your other VMs and Docker context alone. Stop it with `colima stop --profile claude-box`; claude-box starts it again when needed.
- **Docker:** remote hosts and `userns-remap` are not supported. Run `claude-box update` after switching between regular and rootless Docker.

## Usage

```sh
cd ~/code/my-project
claude-box
```

Each repository has its own Claude login, settings and history, so you log in once per repository.

| Task | Command |
| --- | --- |
| Open several repositories | `claude-box ~/code/api ~/code/web` |
| Let Claude commit, branch and stash | `claude-box --allow-commits` |
| Open a dev server at `localhost:3000` | `claude-box -p 3000` |
| Allow all public HTTPS sites | `claude-box --web` |
| Pass arguments to Claude Code | `claude-box -- --continue` |
| Open a shell instead of Claude | `claude-box --shell` |
| Join a session that is already open | `claude-box --ide` |
| Update Claude Code | `claude-box update` |

- With several repositories, the login and history of the first one are used.
- With `-p`, the server in the container must listen on `0.0.0.0`. On Linux with Docker older than 28, others on your local network may be able to reach the port.
- With `--allow-commits`, close editors and git-aware shell prompts in that repository during the session.
- Push from your computer; the container has no Git credentials.

Configuration is in `~/.config/claude-box`:

- `allowed-domains`: domains the container can reach. Changes apply at the next start.
- `Containerfile`: add tools here, then run `claude-box update`.

See `claude-box --help` for all options.

### VS Code

The panel of Anthropic's [Claude Code extension](https://marketplace.visualstudio.com/items?itemName=anthropic.claude-code) can run its Claude in claude-box. The extension is required: install it first, for example with `code --install-extension anthropic.claude-code`.

1. Install the wrapper next to `claude-box`:

   ```sh
   sudo install -m 755 claude-box-ide /usr/local/bin/claude-box-ide
   ```

2. Run `claude-box` once in the repository to log in.
3. Add this to your VS Code **user** settings, then run *Developer: Reload Window*:

   ```json
   "claudeCode.claudeProcessWrapper": "/usr/local/bin/claude-box-ide"
   ```

This applies to the panel in every VS Code window, so it only works in folders that belong to a Git repository.

- Panels for the same repository share one container, which stops about 5 seconds after the last one closes. `claude-box --ide` in a terminal joins it, and `claude-box --ide --shell` opens a shell in it.
- A panel can also join an ordinary `claude-box` session with the same repositories and options. It ends when that session ends.
- To give the panel other options, such as `--web`, edit the installed wrapper. `--allow-commits` is refused, because VS Code runs git by itself.
- Warnings about new Git data cannot be shown when the last panel closes. The next start is refused instead: look at the paths it names, then delete them or accept them by running `claude-box` in a terminal.
- Good to have: `"git.autoRepositoryDetection": false`. By default, VS Code looks for repositories in subfolders and runs git in them. If Claude creates one there during a session, its settings could run programs on your computer. With `false`, VS Code only opens the repository of the folder itself.
- Only the panel is sandboxed. VS Code, its tasks and its other extensions run on your computer and read files that Claude can change, such as `.vscode/`. Keep the folder in Restricted Mode, or review those files first.

## Security architecture

Each session has its own Claude container, gateway container and internal network. They are removed when the session ends, within seconds even if claude-box is killed. With `--ide`, several starts share one session.

```mermaid
flowchart LR
    subgraph host["Your computer"]
        repos["Named repositories"]
        browser["Browser"]
        subgraph vm["VM (macOS) or Linux host"]
            volume[("Volume per repository:<br/>login, settings, history")]
            subgraph internal["Internal network"]
                claude["Claude container"]
                gateway["Gateway container<br/>allowlist proxy"]
            end
        end
    end
    allowed["Allowed domains"]
    other["Other sites, LAN"]

    repos <-->|"files: read-write"| claude
    repos -->|".git: read-only"| claude
    volume <--> claude
    claude -->|"only way out"| gateway
    gateway --> allowed
    gateway --x|"blocked"| other
    browser -.->|"-p PORT"| gateway
    gateway -.-> claude
```

- **Container:** no Linux capabilities, no privilege escalation, limited number of processes.
- **Files:** only the named repositories are mounted. Your home directory, its hidden folders and `~/Library` are refused.
- **Git:** hooks and settings are always read-only, because they can run programs on your computer. `--allow-commits` makes the rest of `.git` writable, except submodule and worktree data. If your Git settings name a file or hooks folder that does not exist, an empty one is there during the session.
- **Network:** the gateway is the only way out. Published ports listen on `127.0.0.1` only.
- **After the session:** claude-box lists new or replaced Git data that could run programs on your computer, and asks about it before the next start.

### Network modes

| Option | The container can reach |
| --- | --- |
| (default) | Domains in `allowed-domains` and their subdomains |
| `--web` | All public IPv4 addresses on port 443 |
| `--open-network` | Everything, including your LAN and services on your computer. No gateway |

### If code escapes the container

| Setup | It reaches |
| --- | --- |
| Podman | A VM that shares only your chosen folder, as an unprivileged user |
| Colima | A VM that shares only your chosen folder, as root |
| Docker Desktop | A VM that shares your home directory by default |
| Rootless Docker on Linux | Your user account |
| Regular Docker on Linux | The whole computer, as root |

On Linux, prefer [rootless Docker](https://docs.docker.com/engine/security/rootless/). On Linux systems with SELinux, SELinux separation is turned off for the Claude container so that it can read your repositories.

### Not protected

- **Disks that ignore case (the default on a Mac):** a read-only mount covers `.git/config`, but the container may be able to change the same file as `.git/CONFIG`. `--allow-commits` tests this at the start and refuses if it works. In every mode, claude-box compares the contents of protected Git files after the session, but by then git on your computer may have used them. A case-sensitive APFS volume avoids the problem.
- **Project files:** Claude can change build scripts, `package.json`, editor settings, and `.claude/`, `CLAUDE.md` and `.mcp.json`, which also affect Claude Code outside the container. Review changes before you run them or open the project in an editor or Claude Code.
- **Later sessions:** something planted in one session, such as a hook in Claude's settings, can run in the next one on the same repository, also with `--web` or `--open-network`. After a suspicious session, check `.claude/` in the repository and [delete its volume](#delete-a-repositorys-volume).
- **Secrets in the repository:** Claude can read files such as `.env`.
- **Data sent to allowed domains:** this can include your code and the Claude login. `github.com` is allowed by default.
- **Computers with a public IP address:** `--web` can reach their port 443 even behind a firewall.

### Delete a repository's volume

This deletes the repository's Claude login, settings and history. The volume name contains the name of the repository folder:

```sh
podman volume ls --filter name=claude-box-
podman volume rm VOLUME
```

With Docker, use `docker` instead of `podman`; with Colima, `docker --context colima-claude-box`.

## Development

`claude-box`, `claude-box-docker` and `claude-box-colima` are generated. Edit `src/`, then build and commit both:

```sh
./build.sh          # write the scripts
./build.sh --check  # check that they match src/
```

Run the tests, which GitHub Actions also runs on every push:

```sh
tests/host.sh       # what claude-box does on your computer; needs no container engine
tests/docker.sh     # attacks from inside the container; needs Linux with Docker
```

`src/main.sh` holds the shared code; the other files hold what is specific to an engine. The markers are explained in `build.sh`.

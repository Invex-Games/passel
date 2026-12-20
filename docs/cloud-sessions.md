# Claude Code cloud sessions

A Claude Code cloud session on this repository is ready to build and test when it starts, with no manual steps. Two pieces do it, both in [`eng/cloud-setup.sh`](https://github.com/Invex-Games/passel/blob/main/eng/cloud-setup.sh):

| Piece | When it runs | What it does |
|-|-|-|
| The environment's setup script | Before the session, as root. Its result is kept as a snapshot when it finishes in about 5 minutes | Runs the bootstrap, links the tools into `~/.local/bin`, restores the NuGet packages, starts Docker, pulls the test images and stops Docker again |
| The `SessionStart` hook in [`.claude/settings.json`](https://github.com/Invex-Games/passel/blob/main/.claude/settings.json) | At the start of every session, and when one is resumed | Starts Docker, runs the bootstrap again so that this branch's pins win over an older snapshot, and pulls any test image that is missing, in the background |

Both do nothing outside the cloud. The hook runs in bash (Git Bash on Windows) and checks `CLAUDE_CODE_REMOTE` before anything else, so on Windows, macOS, a dev container or a runner it exits at once.

## The environment

The environment, "Passel", belongs to the Invex-Games organisation. Anyone who uses it can read its setup script and its variables, so neither holds a secret.

| Setting | Value |
|-|-|
| Network access | Limited, with the package managers plus `builds.dotnet.microsoft.com` and `ci.dot.net`, where `dotnet-install` downloads the SDK |
| Variables | `PASSEL_TOOLS_DIR=/opt/passel-tools`, `PASSEL_SETUP_MOBILE=0`, `BASH_DEFAULT_TIMEOUT_MS=600000` and `DOTNET_CLI_TELEMETRY_OPTOUT=1` |
| Setup script | The one-line stub below |

The setup script is a stub that calls the reviewed script in the repository:

```bash
bash /home/user/passel/eng/cloud-setup.sh  # revision 1
```

- **It needs `eng/cloud-setup.sh` in the clone that the setup script sees,** which needn't be the session's branch: keep the script on `main`.
- **Bump the revision after changing `eng/cloud-setup.sh` on `main`.** The snapshot is rebuilt only when the setup script's text or the network settings change, or after about 2 days, so a change to the script in the repository alone doesn't refresh it. The hook copes with an older snapshot in the meantime, more slowly.
- **The variables aren't set while the setup script runs,** only in the session. `cloud-setup.sh` sets `PASSEL_TOOLS_DIR` and `PASSEL_SETUP_MOBILE` to the same values itself. The telemetry variable only keeps the session's `dotnet` from trying to reach Microsoft, which the proxy blocks anyway.

## What a session gets

| | |
|-|-|
| .NET | The SDK that `global.json` names, in `/root/.dotnet`, linked as `~/.local/bin/dotnet`. `/etc/dotnet/install_location` points apphosts at it, since nothing can set `DOTNET_ROOT` for the session |
| Node and npm | The pinned versions, in `/opt/passel-tools/node`, linked as `~/.local/bin/node`, `npm` and `npx` |
| Flutter | Not installed (`PASSEL_SETUP_MOBILE=0`). To run `TestMobile` in a session, run `PASSEL_SETUP_MOBILE=1 bash eng/bootstrap.sh` first: it installs Flutter into `/opt/passel-tools` and links `flutter` and `dart` too |
| Docker | `dockerd`, started by the hook, with `postgres:18` and the Ryuk image of the Testcontainers version in `Directory.Packages.props` already pulled. `dotnet atom TestApi --headless` runs the integration tests on it |

The hook prints one line, which the session sees: the versions it found, and whether Docker is running. The detail goes to `/var/log/passel/`: `session-start.log` (the bootstrap), `dockerd.log` and `pull-images.log`.

## Why it works this way

These were measured in a session of the environment on 19 December 2026. The documentation said otherwise on some of them.

- **The setup script runs as root in `/home/user`, with the repository already cloned at `/home/user/passel`,** and without the environment's variables. The session runs as root in `/home/user/passel`.
- **The `PATH`.** The session's `PATH` starts with `/nix/var/nix/profiles/default/bin`, `/root/.local/bin`, `/root/.cargo/bin`, `/usr/local/go/bin` and `/opt/node22/bin`, and `/usr/local/bin` comes much later. So links in `/usr/local/bin` lose to the image's Node 22 and npm 10. There is no `CLAUDE_ENV_FILE` in cloud sessions, and the Bash tool doesn't read `.bashrc`, so nothing can add to the `PATH` either. `~/.local/bin` is the first directory the setup can write to that comes before `/opt/node22/bin`, so the bootstrap puts its links there whenever `CLAUDE_CODE_REMOTE=true`, which `cloud-setup.sh` also sets for the setup script.
- **Docker.** The daemon isn't running when a session starts. `service docker start` fails, since the `ulimit` call in its init script isn't permitted, but `dockerd` on its own answers in about 2 seconds. Running processes aren't kept in the snapshot, so the setup script stops `dockerd` cleanly after the pulls, and fails if it hasn't stopped within 30 seconds rather than leave a half-written `/var/lib/docker` in the snapshot. The hook starts `dockerd` in every session. Docker Hub sometimes answers 429, so each pull is retried with a backoff, and the setup script gives all its pulls 2 minutes in all. A pull that still fails isn't fatal: Testcontainers pulls what is missing when the tests run.
- **The bootstrap** takes about 40 seconds from cold, and `dotnet atom TestApi --headless` passed all 136 tests in about a minute on Testcontainers with PostgreSQL 18. With `--headless` the bootstrap prints only progress, which is why the hook reports the versions itself.
- **The machine** has 4 vCPUs, 15 GiB of memory and 60 GB of free disk, and `/opt` is writable.
- **The image has Node 22 and 24 of its own,** not the 20 to 22 that the documentation listed, and the snapshot is rebuilt after about 2 days, not 7.

## Known issues

- **Atom's console output shows only ellipsis characters** in a cloud session, both in a `dotnet atom` run such as `dotnet atom TestApi --headless` and in the hook's `SetupDevEnvironment` step, so the test counts can't be read from it. Its exit code is reliable: on 20 December 2026 a fresh session ran `dotnet atom TestApi --headless` twice, and both runs exited 0 in about 27 seconds. To see the counts, run `dotnet test` directly.

## Changing it

- **Test a change in a bare `ubuntu:24.04` container,** run as root and privileged, with `docker.io` installed and a branch cloned to `/home/user/passel`: run `bash eng/cloud-setup.sh`, then the hook's command with `CLAUDE_CODE_REMOTE=true`. A decoy `node` in `/opt/node22/bin`, ahead of `/usr/local/bin` on the `PATH`, checks that the links win. `PASSEL_CLOUD_SETUP_FORCE=1` runs the script outside `/home/user/passel`.
- **`TestDeploy` lints `eng/cloud-setup.sh` and `eng/bootstrap.sh` with shellcheck.**
- **After the change is on `main`,** bump the revision in the environment's setup script, start a session, and check that the hook's line shows the pinned versions and that `dotnet atom TestApi --headless` passes.

# Cinc Holodeck

Disposable Chef sandbox: real server, Cinc Workstation, three bare nodes
(Debian, Ubuntu, AlmaLinux) to bootstrap.

## Quick start

```sh
docker compose up -d --build
docker compose exec -it workstation bash
```

## Services

| | |
| --- | --- |
| `server` | Chef server (microwave), API on `127.0.0.1:18080` |
| `seed` | one-shot: org, user, keys, knife config, cookbooks |
| `workstation` | Cinc Workstation + ssh-agent, `vim` `emacs-nox` `nano` `tmux` |
| `node` | Debian trixie + sshd, no Chef client |
| `node2` | Ubuntu + sshd, optional (`extra-nodes` profile) |
| `node3` | AlmaLinux + sshd, optional (`extra-nodes` profile) |

One key pair signs Chef requests and logs into every node as root.

## Try it

```sh
bootstrap-node          # Debian
bootstrap-node node2    # Ubuntu
bootstrap-node node3    # AlmaLinux

knife node list
```

`bootstrap-node <target> [knife args]`; target defaults to `node`.
Bootstrap installs the Cinc client on that node.

Tab completion is on: `ssh no<TAB>` completes `node`, `node2`, `node3` from the
staged `known_hosts`.

## Optional nodes

`node2` (Ubuntu) and `node3` (AlmaLinux) are only started with the
`extra-nodes` profile:

```sh
docker compose --profile extra-nodes up -d --build
bootstrap-node node2
bootstrap-node node3
```

Without the profile only `node` runs; the seed skips host keys of nodes that
are not up.

**Gotcha:** in ssh-agent mode `knife bootstrap` can fail because the agent
cannot sign for the new node client. Use `cinc-signing key` first, or patch
Chef.

## Signing modes

```sh
cinc-signing            # status
cinc-signing ssh-agent  # sign with the agent key
cinc-signing key        # sign with the key file
cinc-signing toggle
```

Initial mode: `CHEF_SSH_AGENT_SIGNING=true|false`. `key` mode is the safe
default for bootstrapping.

## Cookbooks

The `users` cookbook from [sous-chefs](https://github.com/sous-chefs) lands in
`/root/work/cookbooks`.

```sh
knife cookbook list
```

Add more: `SOUS_CHEFS_COOKBOOKS="users nginx"`.

## Patch a gem

```sh
apply-chef-patch <PR>           # chef
apply-knife-patch <PR>          # knife
apply-ohai-patch <PR>           # ohai
apply-mixlib-patch <PR>         # mixlib-authentication
apply-mixlib-patch <PR> <gem>   # another mixlib-*
```

The PR number is required. Each command finds the installed gem and applies the
patch with `spec/` hunks skipped. Container-local; recreate the workstation to
undo.

Source defaults to GitHub. Fetch a Cinc GitLab merge request instead:

```sh
PATCH_SOURCE=gitlab apply-knife-patch 10
```

The number is the merge request IID there; only repos mirrored in that group
exist. Bases: `https://github.com/chef` and
`https://gitlab.com/cinc-project/distribution`; override with
`PATCH_GITHUB_BASE` / `PATCH_GITLAB_BASE`.

## Seed

Runs on first start and when the server data is new (`down -v`). A plain
`docker compose up` skips it, so nodes survive.

```sh
SEED_FORCE=1 docker compose up -d seed          # full re-run, deletes nodes
docker compose restart workstation              # re-stage cookbooks/config
```

## Reset

```sh
docker compose down -v
```

## Host home (optional)

Expose a host directory at `/host`, read-write:

```sh
export COMPOSE_FILE=docker-compose.yml:docker-compose.host.yml
docker compose up -d
```

Defaults to `$HOME`; narrow it with `HOST_HOME=/path/to/dir`. Everything in
that directory, including dotfiles and keys, is visible to the container.

## Config

| Variable | Default |
| --- | --- |
| `CHEF_SERVER_IMAGE` | `ghcr.io/rmoriz/microwave-server:0.9` |
| `CHEF_SERVER_PORT` | `18080` |
| `CHEF_ORG` | `holodeck` |
| `CHEF_USER` | `workstation` |
| `CHEF_USER_PASSWORD` | `workstation-password` |
| `CHEF_SSH_AGENT_SIGNING` | `true` |
| `NODE_NAMES` | `node node2 node3` |
| `DEBIAN_IMAGE` | `debian:trixie` |
| `UBUNTU_IMAGE` | `ubuntu:26.04` |
| `ALMA_IMAGE` | `almalinux:10` |
| `SOUS_CHEFS_URL` | `https://github.com/sous-chefs` |
| `SOUS_CHEFS_COOKBOOKS` | `users` |
| `SEED_FORCE` | `0` |

## License

Apache-2.0. Exception: `server/` (microwave config) is AGPL-3.0.

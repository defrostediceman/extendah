# extendah

> **We have moved to [mkosi](https://github.com/systemd/mkosi), to align directly with upstream.** extendah is no longer
> maintained, but it might still be of use to you, depending on your use case.

[![CI](https://github.com/defrostediceman/extendah/actions/workflows/ci.yaml/badge.svg?branch=main)](https://github.com/defrostediceman/extendah/actions/workflows/ci.yaml)
[![License](https://img.shields.io/github/license/defrostediceman/extendah)](LICENSE)

Build systemd system extensions from a folder, with `podman`, `just` and a little shell.

An extension is one file that adds things to a Linux system without changing the system itself:

- a **sysext** adds programs and libraries to `/usr` and `/opt`
- a **confext** adds configuration to `/etc`

systemd merges it in, and takes it out again just as cleanly. That suits image-based systems such as Fedora bootc, where
`/usr` is read-only.

## Five minutes, start to finish

You need `podman` and `just` (1.44 or newer):

- **Fedora**: `sudo dnf install podman just`
- **Debian 13**: `sudo apt install podman just`, then log out and in again. Its `just` is 1.40, which works too after
  `export JUST_UNSTABLE=1`

`just` can come from elsewhere, such as `brew`, but take your system's own `podman`: `just test` runs it as root.

**1. Get it.** Clone this repository, or use it as a template for your own.

**2. Make an extension.** This makes a small one that already works:

```sh
just new greeter
```

It adds `greeter` to `extendah.toml`, and makes the folder `extensions/greeter` with a program in `usr/bin` and a test.

**3. Build it.** The first build takes a few minutes, as it makes the image with the tools. After that it takes seconds.

```sh
just build greeter
```

The result is `output/greeter-x86-64/greeter_x86-64.sysext.raw`.

**4. Test it.** This merges it in a container, checks it, and runs your test. Your own `/usr` and `/etc` aren't touched. It
asks for your password, because the kernel only checks images for root, so only test extensions you trust. It uses `sudo`, or
`run0` where there is no `sudo`, which asks each time. The first time, it downloads the OS image, which is about 2 GB.

```sh
just test greeter
```

You should see `ok   greeter: merges, is labelled, finds its libraries & passes its test`.

**5. Try it on a real machine**, one you can afford to experiment on:

```sh
sudo mkdir -p /var/lib/extensions
sudo cp output/greeter-x86-64/greeter_x86-64.sysext.raw /var/lib/extensions/greeter.raw
sudo systemd-sysext refresh
greeter
```

To take it out, delete that file and run `sudo systemd-sysext refresh` again.

Fedora merges it at each start too. Debian does after `sudo systemctl enable systemd-sysext`. While one is merged, `/usr` is
read-only, so `dnf` and `apt` can't install anything: run `sudo systemd-sysext unmerge` first, and `refresh` afterwards.

If the machine only takes signed extensions, see [Signing](#signing).

## Which type do you need?

First, what it adds: programs and libraries go in a **sysext**, configuration goes in a **confext**.

Then, for a sysext, what it needs from the machine. This decides where it can run:

| | Uses the OS's libraries | Self-sufficient |
|---|---|---|
| In `extendah.toml` | `os = "fedora 45"` | `os = "any"` |
| Runs on | that release of that OS only | any Linux with systemd extensions |
| Made from | `packages`, or a program built the usual way | a static program, or one that brings its libraries. Scripts too, nearly |
| Size | small | larger |
| Security fixes in libraries | come with the OS | are yours: build it again |
| When the OS moves to a new release | build it again for that one | nothing to do |
| Good for | tools for your own machines | programs you give to others |

**How to choose:** if Fedora has it as a package and it is for your Fedora machines, use the OS's libraries. If it must run on
other systems, or must survive an OS upgrade untouched, make it self-sufficient.

extendah checks what it can. If you say `any`, `just build` looks at every program, and stops if one needs a library that isn't
in the extension or wouldn't be found there. systemd won't merge one made for another OS or release.

[Making a self-sufficient program](docs/types.md) shows how, in C, Go and Rust, and what `any` can't promise.

## Declaring them: extendah.toml

This file says what there is to build, and all that extendah needs to know about it. If it isn't in here, it doesn't exist.

```toml
base = "quay.io/fedora/fedora-bootc:45"
registry = "ghcr.io/you"

# Fedora's packages, which use Fedora's libraries
[sysext.tools]
os = "fedora 45"
packages = ["htop", "tree"]

# A program with everything it needs inside it
[sysext.greeter]
os = "any"

# Configuration
[confext.motd]
os = "any"
restart = ["foo.service"]
```

For each extension, under `[sysext.NAME]` or `[confext.NAME]`. Every setting is optional:

| | Meaning | Without it |
|---|---|---|
| `base` | the OS image it is built for and tested on, if not the one for all | the one at the top |
| `os` | what it can be merged on: `"any"`, or one release, such as `"fedora 45"` | the OS its packages came from, otherwise `"any"` |
| `kernel` | `true` for one that fits the kernel of `base` alone, such as a driver. systemd compares the kernel's version in the `os-release`, so that image and the machine must both have it there, as `SYSEXT_LEVEL`, or `CONFEXT_LEVEL` for a confext. The version is added to the extension's name, so that a machine can hold those of two kernels, and is its whole tag in the registry. If that version doesn't name the architecture (Fedora's does), publish for one architecture only | `false` |
| `packages` | Fedora packages for a sysext. What they add to `/usr` and `/opt` goes in, along with anything they need that the OS lacks | none |
| `setuid` | for a sysext: the programs in it that stay setuid, by their full paths, such as `["/usr/bin/sudo-rs"]`. Such a program runs as root, whoever starts it, so name only what you trust with that. Every other one stops being setuid, with a note. Each must be setuid and root's in its package, or in its RPM in `rpms/`: podman takes that off what a `Containerfile` brings | none |
| `restart` | units systemd restarts when it is merged | none |
| `version` | a version, for releases | none |
| `file` | the image's file name before `.raw`, where `@n` is the name, `@v` the version and `@a` the architecture | `@n_@a.sysext`, or `@n_@v_@a.sysext` with a version, and `.confext` for a confext |

At the top, for all of them:

| | Meaning | Without it |
|---|---|---|
| `base` | the OS image they are built for and tested on | `quay.io/fedora/fedora-bootc:45` |
| `registry` | where `publish` puts them | none |
| `tag` | the tag machines follow. The architecture is added: `latest-x86-64` | `latest` |

A setting that doesn't exist, or a misspelt one, stops the build. In CI, `EXTENDAH_BASE`, `EXTENDAH_TAG` and `EXTENDAH_VERSION` in the
environment win over the file.

If it brings systemd units, systemd is told to read them when it is merged. You don't need to ask.

## Its files

They go in `extensions/NAME`. An extension that is only a list of packages needs no folder.

| | |
|---|---|
| `usr/`, `opt/` | files for a sysext, laid out as they will be on the machine |
| `etc/` | files for a confext |
| `rpms/` | RPM files whose contents go in as they are, without what they depend on |
| `patches/` | changes to text files that the packages, `rpms/` or the `Containerfile` bring: `.patch` files as `git diff` makes them, with paths such as `a/usr/share/x`. One that doesn't fit any more stops the build |
| `Containerfile` | your own build, for anything else: its last stage is `FROM scratch` and holds `/usr`, `/opt` or `/etc`. It is built from the top of the repository, with `NAME`, `VERSION`, `ARCH` and `BASE` as build arguments |
| `test` | a bash script, run where the extension is in place. If any command fails, the test fails |

They can be combined. Your own files go in last, so they win. They all become root's and readable by everyone, whatever they
were on your machine: don't put a secret in an extension. Nothing in one is setuid either,
except the programs that `setuid` in `extendah.toml` names.

**Sharing.** A `Containerfile` or a `test` may be a link to one that several extensions share.

**Architectures.** You can build for `arm64` on an x86-64 machine, and the other way round, except with `packages` or `kernel`. `any` makes
one file for all of them, which suits scripts and configuration: a program is always for one. It is much smaller too, but it
can't be signed itself, only in the registry, so a machine that only accepts signed extensions refuses it.

## The commands

`just` on its own lists them.

| | |
|---|---|
| `just new NAME [confext]` | start a new one, in `extendah.toml` and a folder |
| `just build NAME [ARCH]` | build it, unsigned. ARCH is `x86-64`, `arm64` or `any`; without it, your machine's |
| `just test NAME [any]` | merge it in a container, check it, and run its test |
| `just show NAME [ARCH]` | list what an image holds, with modes, say which programs in it are setuid, and check that it isn't damaged. One for `any` has nothing to check it against |
| `just keygen` | make your signing keys, once |
| `just sign NAME [ARCH]` | sign an image |
| `just publish NAME [ARCH]` | sign it and push it to your registry, once it has passed `just test` |
| `just each build test` | do these for all of them. One that fails gets no further, and the others go on. What fails its build or test is deleted |

## Signing

Signing is optional. Choose by who will use the image:

- **For your own machines: sign.** You can then set them to refuse anything you didn't sign.
- **For anyone else: don't sign.** On some systems, Debian 13 among them, a signed image is refused unless your
  certificate is installed, while an unsigned one is accepted. Publish checksums instead.

To sign:

```sh
just keygen           # once
just sign greeter
```

`just keygen` makes four files in `keys/`. Two are secret (`*.key`): keep a copy somewhere safe and never commit them. Git
is told to ignore them. The other two are for sharing. [If you lose one](docs/troubleshooting.md#with-the-keys), you need new
ones.

On each machine, put `keys/extension.crt` in `/etc/verity.d/` (make the folder if there is none). To accept only signed sysexts, put this in
`/etc/systemd/sysext.conf`:

```ini
[SysExt]
ImagePolicy=root=signed+absent:usr=signed+absent
```

## Publishing to a registry

Set `registry = "ghcr.io/you"` at the top of `extendah.toml`. Then:

```sh
podman login ghcr.io
just keygen           # once
just build greeter
just test greeter
just publish greeter
```

It is signed twice: the image, for systemd, and its place in the registry, for whatever downloads it. If the registry has
the same image already, nothing is pushed. [stowah](https://github.com/defrostediceman/stowah) can keep machines up to date
from there:

```toml
[sysext.greeter]
image = "ghcr.io/you/greeter:latest-x86-64"
key = "/etc/stowah/registry.pub"      # your keys/registry.pub
```

To release files instead, on GitHub for example, build with `EXTENDAH_VERSION=1.2.3` and upload the `.raw` files in `output/`.

## In a project you have already

All of extendah is one file. Copy `extendah.just` to the top of your project, and run it with:

```sh
just -f extendah.just build greeter
```

To shorten that, add this to your justfile, then use `just ext build greeter`:

```just
ext *args:
    @just -f extendah.just {{args}}
```

On GitHub, a workflow can run any of the commands with this repository as an action. The runner needs `podman` and `just`: see
[how this one gets them](.github/workflows/ci.yaml). Give it the full commit you want:

```yaml
- uses: defrostediceman/extendah@COMMIT
  with:
    run: each build test
```

To sign or publish, do that in a job of its own, with the keys in `keys/` and the whole of `output/` from the job that tested it. `test` runs what is in the image as
root, so it could get at any key that its own job has, before or after it.

## Read next

- [Making a self-sufficient program](docs/types.md)
- [How it works](docs/how-it-works.md): what each command does, step by step
- [When something goes wrong](docs/troubleshooting.md)
- [Requirements](docs/requirements.md): who depends on what, for anyone changing extendah

## Working on extendah

You need `git`, `podman` and `just`, and for the tests `jq` and `skopeo` too. Everything else runs in containers.

| Command | What it does |
|---|---|
| `just hooks` | once, after cloning: runs `just lint` before every commit (`git commit --no-verify` skips it) |
| `just lint` | finds mistakes in the scripts, the recipes, the workflow and the links between pages |
| `just fmt` | puts the scripts and the two justfiles in the one format |
| `just each build test` | builds and tests the examples in `extensions/`. Needs root |
| `just test-extendah` | tests extendah itself, with a registry of its own, so one run at a time. Needs root |
| `just check` | `lint` and those two: what a pull request must pass. It takes 10 to 20 minutes |

- **A test failed?** It prints `FAIL`, the name of the check and its line in [tests/run.sh](tests/run.sh). Below that are the
  command, what should have happened, and what was said. If a step between two checks fails, the tests stop there, with that
  step's line and what it said. [Requirements](docs/requirements.md) says what people depend on, and which checks are for it.
- **CI failed, and nothing changed here?** It runs every Monday too, as Fedora changes underneath. If a download failed, run it
  again. If not, a package that the check uses has probably changed. CI gets `podman` and `just` from
  [these actions](https://github.com/defrostediceman/actions).
- **To change something,** add a check for it first, in `tests/run.sh`: `yes NAME COMMAND` if the command must succeed, or
  `no NAME WORDS COMMAND` if it must fail and say those words. There is no way to run one check alone. A
  new recipe also goes in the list in `_lint-recipes`, in the [justfile](justfile): `just lint` looks only at those.
- **How a change gets out:** there are no releases. People copy `extendah.just` from `main`, or name a commit of this repository
  in a workflow. So what is on `main` must work, and `extendah.just` must never need another file from here.
- **Keys and secrets:** this repository has none, and its CI publishes nothing. `just keygen` is for those who use extendah.
- **Versions** of the linters are pinned in [lint/Containerfile](lint/Containerfile). Renovate opens a pull request when there
  is a newer one. Fedora isn't pinned: the newest build of its release 45 is used. To move to the next release, change what
  `git grep -nE '(fc|[ :=])45\b'` finds.

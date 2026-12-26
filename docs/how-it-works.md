# How it works

Everything is in one file, [extendah.just](../extendah.just). Each command there is a recipe, and most of it is plain shell. The
work runs in containers, so nothing is installed on your machine: what stands between `<< 'EOF'` and `EOF` in a recipe is what
runs inside. A recipe that starts with `_` is a step of another. `_config` turns `extendah.toml` into shell variables, which the others load
with `eval`.

```
extendah.toml ───┐
extensions/NAME ─┴─build──▶ NAME.raw ──sign──▶ NAME.raw, signed ──publish──▶ your registry
                               │
                               └──test: merged in a container of the OS
```

## build

**1. Collect the files** (the recipe `_packages`), only if `extendah.toml` lists `packages`. In a container of the OS
image, it installs the packages, then keeps only the files that the *new* packages own in `/usr` and `/opt`. It takes nothing
from a Fedora mirror that is behind, so that a new build never brings back older packages. It stops if:

- a package the OS has would be replaced: an extension can add, but not change
- a package adds SELinux rules: those must be loaded into the OS
- a file needs special privileges (capabilities), which an extension can't give

What the packages have outside `/usr` and `/opt` is listed and left out, because a sysext can't hold it. So are links made while
installing, such as `nc` for `ncat`. Many programs work without them. If yours needs one, put it in the extension's folder, or in a
confext if it is in `/etc`.

**2. Pack them** (`_pack`). With no network, it puts everything in one tree: the packages, `rpms/` and what the `Containerfile`
made, then the changes in `patches/`, then your own files. It checks the tree. It stops if there is
anything outside `/usr`, `/opt` or `/etc`, or something that would change what the machine trusts or how it merges
extensions. A setuid program loses that, unless `setuid` in `extendah.toml` names it. If one named there is missing, or
wasn't setuid and root's to begin with, the build stops too. Files in `/usr/sbin` move to `/usr/bin`, because Fedora only has a link there now. If it is
for `any` OS, no program in it may need a library that it doesn't hold: see [types](types.md). Then it writes a small text file, the `extension-release`, that tells systemd which machines it is for.

If you use a `Containerfile`, its `COPY` can take anything in your repository but `keys/`, `output/` and `.git`. A `RUN --mount=type=bind` of the
whole folder does show those, so name what it needs, with `source=`. Best of all, keep the secret keys off a machine that builds other people's code.

**3. Make the image.** systemd's own `systemd-repart` does this in one command. The image is a disk with two partitions:

| Partition | Holds |
|---|---|
| `root` | the files, in a compressed read-only file system (erofs), each with its SELinux label |
| `root-verity` | hashes of every block of the first |

One **root hash** covers all of them. In a signed image, the kernel checks each block against it as it is read, and refuses
one that has changed. `just show` and `just test` check them all at once, which finds a damaged file. It can't tell you who made the image: only
a signature can.

An image for `any` architecture is only the file system. systemd finds a partition by its architecture, so one with
partitions fits one architecture alone. Without the second partition there is no root hash, and nothing to sign.

The same content always makes the same image, byte for byte. So every file gets the same date, 1 January 1970, as on other
image-based systems, and IDs come from the name. That is how `publish` knows that nothing changed. (A newer tools image can change
it, because the compressor may differ.) For another date, set `SOURCE_DATE_EPOCH`.

## test

It runs in a container of the OS image, as root, and merges the image as a machine would. It checks that:

- if it is signed: a machine that accepts no others takes it, once it trusts the certificate
- it has no folder where the OS has a link, or the reverse, which would hide everything that is there
- each file and folder has the SELinux label that the OS's own policy gives it
- each program finds its libraries
- your `test` passes

If all is well, it leaves a file called `tested` beside the image. The next build deletes it, and so does a test that fails.

It merges into the container's `/usr`, never your own, but the container has your kernel and devices. One thing it can't show is whether SELinux would block your program:
that needs a real machine.

## sign

It signs the root hash with `keys/extension.key` and adds the signature as a third partition. As the
root hash covers every file, that signs all of them. It doesn't touch the other two partitions. It needs nothing
but `output/NAME-ARCH` and `keys/`, so it can run somewhere that no other code does.

## publish

It stops if the image hasn't passed `just test`, which the file `tested` beside it shows. Signing it in between is fine. One for
another architecture can't be tested on your machine, so it is published with a note that says so. If yours can't be tested at
all, such as one for an OS without SELinux, make that file yourself: `touch output/NAME-ARCH/tested`.

Then it signs the image, and pushes it as an OCI artifact, which is a container-registry entry holding one file. It goes
to the tag `staged` first, signed as it is pushed, and then to its real tag, only if that signature checks out. So the tag that
machines follow never points at something unsigned.

## On the machine

systemd reads images in `/var/lib/extensions` (sysext) and `/var/lib/confexts` (confext). `systemd-sysext refresh` and
`systemd-confext refresh` check each one against the machine's policy and certificates, then lay them over `/usr`, `/opt` or
`/etc`. The originals underneath are untouched, which is why taking one out is clean.

The file on the machine can have any name. systemd is told not to insist that it matches.

## Standards

Images follow the UAPI Group's specifications, which systemd and others share:

- [UAPI.3, Discoverable Disk Images](https://uapi-group.org/specifications/specs/discoverable_disk_image/): the disk and its partitions
- [UAPI.4, Extension Images](https://uapi-group.org/specifications/specs/extension_image/): what is in them, and their names
- [UAPI.10, Version Format](https://uapi-group.org/specifications/specs/version_format_specification/): what a version may look like

Three choices of yours go outside them, though systemd accepts all three:

- an **unsigned** image: UAPI.3 says that an image shall be signed
- an image for **`any`** architecture: it is a bare file system, not a disk image
- your own **`file`** name: UAPI.4 has an underscore before the version, and ends in `.sysext.raw` or `.confext.raw`

In a registry, an image is an artifact as the [OCI image specification](https://github.com/opencontainers/image-spec/blob/main/manifest.md#guidelines-for-artifact-usage)
describes: one file, with the media type registered for disk images, `application/vnd.efi.img`. Other tools can fetch it too:

```sh
podman artifact pull ghcr.io/you/greeter:latest-x86-64
podman artifact extract ghcr.io/you/greeter:latest-x86-64 .
```

The signature beside it is a sigstore one, stored the way podman and skopeo look for it. OCI has no format of its own for
signatures.

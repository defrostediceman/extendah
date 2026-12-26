# Requirements

What people depend on. If you change extendah, keep these true. The last column says how each is checked: a name is a check in
[tests/run.sh](../tests/run.sh).

| Requirement | Checked by |
|---|---|
| Building needs no root, no KVM and no key | every build in the tests |
| Building, signing and publishing are separate steps, and signing needs nothing but the image and the key | `sign`, `publish` |
| An image isn't published until it has passed its test. One for another architecture can't be tested here, so it is published with a note | `publish-untested`, `publish-failed`, `publish-any-untested`, `publish-other-says` |
| Testing needs root, by `sudo` or `run0` | `test-run0`, with a stand-in for `run0` |
| The same content makes the same image, byte for byte, wherever it is built and signed | `same`, `same-elsewhere` |
| A build says which files it holds (`files.txt`), with modes in `just show` | `files` |
| No capabilities, no replaced packages, no SELinux modules, nothing that changes what a machine trusts | `refuse-*` |
| Nothing setuid, except the programs that `extendah.toml` names. Those work, and `just show` lists them | `no-setuid*`, `setuid*`, `toml-setuid-confext` |
| Every file and folder, the image's root too, has the label of the OS's SELinux policy | `test`, `library-labels`, `label-by-type` |
| `extendah.toml` alone says what there is, and a setting that doesn't exist stops the build | `toml-*`, `refuse-nothing` |
| What says it is for any OS or any architecture is checked: no program in it needs a library it doesn't hold, and each is for the CPU it says | `any-*`, `wrong-architecture` |
| With `kernel = true`, it doesn't merge where the `os-release` names another kernel, and it has a name and a tag for each kernel | `kernel-*` |
| All of extendah is one justfile | |
| Images follow UAPI.3, UAPI.4 and UAPI.10, unless they are unsigned, for `any`, or named otherwise | `uapi-*`, `version` |
| What is published follows the OCI image specification, and podman can fetch it | `oci-*`. Checked by hand with OCI's own schema and with ORAS |

## Three ways it is used

| | Your own machines | A program released to others | Pages or scripts released to others |
|---|---|---|---|
| Made from | `packages`, a `Containerfile`, `etc/` | `usr/`, or an RPM in `rpms/` | RPMs in `rpms/` |
| For | one release of an OS, or any | any OS | one release of an OS, or any |
| Architectures | one, or each on its own machine | both, on one machine | `any`: one file for all |
| Signed | yes | no | no |
| Delivered by | a registry | files, on a release page | files, on a release page |

People who install a release depend on its file names, as `systemd-sysupdate` looks for them, so `file` can set any name. Checksums, and
the signature of those, are for the release job to make.

## Where unsigned images merge

| System | systemd | unsigned | for `any` | signed, without the certificate |
|---|---|---|---|---|
| Fedora 45, in a container | 262 | yes | yes | yes |
| Debian 13, in a virtual machine | 257 | yes | yes | **no** |

## Not settled

- **Files that only root may read**: every file in an extension can be read by everyone.
- **Kernel modules**: nothing checks that they were built for the extension's kernel, and nothing signs them. Do both in your own `Containerfile` and `test`.
- **The same image months later**: the tools are Fedora's newest at the time, so a rebuild can differ.

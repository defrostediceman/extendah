# extendah: systemd system extensions from folders. A sysext adds files to /usr & /opt, a confext to /etc.
# README.md is the guide; docs/how-it-works.md follows one extension through every step. It needs podman & just.
#
# extendah.toml says what there is to build. This file is all of the code. Each step runs in a container: the shell between << 'EOF' & EOF is what runs in there.

set shell := ["bash", "-euo", "pipefail", "-c"]
set script-interpreter := ["bash", "-euo", "pipefail"]

native := if arch() == "aarch64" { "arm64" } else { "x86-64" }
run := "podman run -i --rm --security-opt label=disable"
tools := "localhost/extendah-tools bash -euo pipefail -s"
# A mirror slower than 100 KB a second is dropped for another: dnf would wait for it for hours
install := "dnf -y install --setopt=install_weak_deps=False --setopt=minrate=100k --setopt=timeout=10"
again := quote(just_executable()) + " -f " + quote(source_file()) + " -d ."

# ---- Everyday commands ----

# Start a new extension that already works, in extendah.toml & a folder: KIND is sysext or confext
[script]
new name kind="sysext": (_check name native)
    [[ {{ quote(kind) }} =~ ^(sysext|confext)$ ]] || { echo "KIND is sysext or confext, not:" {{ quote(kind) }}; exit 1; }
    d=extensions/{{ name }}
    ! grep -qsF '.{{ name }}]' extendah.toml && [[ ! -e $d ]] || { echo "there is a {{ name }} already"; exit 1; }
    [[ -e extendah.toml ]] || cat > extendah.toml << 'EOF'
    # What `just build` & the others work on. README.md explains each setting
    base = "quay.io/fedora/fedora-bootc:45" # the OS image they are built for & tested on
    # registry = "ghcr.io/you"              # where `just publish` puts them
    EOF
    case {{ quote(kind) }} in
        sysext)
            install -D -m 0755 /dev/stdin "$d/usr/bin/{{ name }}" <<< $'#!/bin/sh\necho "hello from {{ name }}"'
            check='[[ $({{ name }}) == "hello from {{ name }}" ]]' ;;
        confext)
            install -D -m 0644 /dev/stdin "$d/etc/{{ name }}.conf" <<< 'hello from {{ name }}'
            check='grep -q "hello from {{ name }}" /etc/{{ name }}.conf' ;;
    esac
    printf '%s\n' '# Runs in bash where the extension is in place. A command that fails, fails the test' "$check" > "$d/test"
    printf '\n[%s]\n%s\n' {{ quote(kind + "." + name) }} 'os = "any" # it needs nothing of the OS. If it uses the libraries of one: "fedora 45"' >> extendah.toml
    echo "made $d & added it to extendah.toml. Change what's in it, then: just build {{ name }} && just test {{ name }}"

# Build it into output/, unsigned: no key is needed. ARCH is x86-64, arm64, or any: one file for all of them
[script]
build name arch=native: (_check name arch) _tools
    fail() { echo "build {{ name }}: $*" >&2; exit 1; }
    export config="" level=""
    config=$({{ again }} _config {{ name }})
    eval "$config"
    src=extensions/{{ name }} out=output/{{ name }}-{{ arch }}
    lost=$(find "$src" -maxdepth 1 -xtype l 2> /dev/null || true)
    [[ -z $lost ]] || fail "a link to nothing: $lost"
    # a list of packages needs no folder
    [[ -d $src || -n $packages ]] || fail "there is nothing to build: no folder $src, & no packages in extendah.toml"
    rm -rf "$out" && mkdir -p "$out"
    [[ {{ arch }} == {{ native }} || ( -z $packages && $kernel != true ) ]] || fail "packages & a kernel are for one architecture: build this on {{ arch }}"
    if [[ $kernel == true ]]; then
        # first, as this also fetches the newest BASE, which the rest is then built on
        level=$({{ run }} --network=none --pull=newer "$base" bash -c ". /usr/lib/os-release && echo \$${kind^^}_LEVEL")
        [[ $level =~ ^[0-9a-z._-]+$ ]] || fail "the os-release of $base must have its kernel's version as ${kind^^}_LEVEL"
    fi
    if [[ -n $packages ]]; then
        {{ again }} _packages "$base" "$packages" "$out"
    fi
    if [[ -e $src/Containerfile ]]; then
        # COPY takes anything in the repository but these. A bind mount of all of it does show them
        podman build -q --platform linux/{{ if arch == "any" { arch() } else { replace(arch, "x86-64", "amd64") } }} --build-arg ARCH={{ arch }} \
            --build-arg NAME={{ name }} --build-arg VERSION="$version" --build-arg BASE="$base" --ignorefile <(printf '%s\n' keys output .git) --output "type=tar,dest=$out/containerfile.tar" -f "$src/Containerfile" . > /dev/null
    fi
    # its kernel is in its name, so that a machine can hold the next one's too
    {{ again }} _pack "{{ name }}${level:+-$level}" {{ arch }} "$src" "$out"

# Merge it in a container of the OS & run its test. It asks for root (sudo, or run0), as the kernel checks images for root alone
[script]
test name arch=native: (_check name arch)
    config=$({{ again }} _config {{ name }})
    eval "$config"
    src=extensions/{{ name }} out=output/{{ name }}-{{ arch }} mounts=()
    image=$({{ again }} _image {{ name }} {{ arch }})
    rm -f "$out/tested"
    [[ -z $(find extendah.toml "$src" -newer "$image" -type f 2> /dev/null) ]] || echo "note: $src or extendah.toml changed after this was built. To test the change: just build {{ name }}"
    [[ ! -e keys/extension.crt ]] || mounts+=(-v "$PWD/keys/extension.crt:/extension.crt:ro")
    [[ ! -d $src ]] || mounts+=(-v "$(realpath "$src"):/src:ro")
    [[ ! -e $src/test ]] || mounts+=(-v "$(realpath "$src/test"):/test:ro") # it may be a link to one that several share
    {{ if `id -u` == "0" { "" } else { `command -v sudo || echo run0` } }} {{ run }} --privileged --network=none --pull=newer --tmpfs /run -v /dev:/dev -v "$image:/image.raw:ro" \
        -v "$PWD/$out/files.txt:/files:ro" "${mounts[@]}" -e kind="$kind" "$base" bash -euo pipefail -s << 'EOF' 2>&1 | cat # run0 can't write to a file in /tmp itself, for SELinux
    fail() { echo "FAIL {{ name }}: $*" >&2; exit 1; }
    command -v sfdisk setfiles "systemd-$kind" > /dev/null || fail "the OS image lacks one of sfdisk, setfiles & systemd-$kind, which this needs"
    start=$(sfdisk -qlo Start /image.raw 2> /dev/null | sed -n 2p)

    # Look inside first
    in=$(mktemp -d)
    mount -t erofs -o "ro,loop,offset=$(( ${start:-0} * 512 ))" /image.raw "$in" || fail "it can't be read: it is damaged"
    # A folder over a link of the OS, or a link or a file over a folder, would hide all that is there
    over=$(cd "$in" && find . -printf '%y /%P\n' | while read -r type f; do
        if [[ $type == d ]]; then [[ ! -L $f ]]; else [[ ! -d $f || -L $f ]]; fi || echo "$f"
    done)
    [[ -z $over ]] || fail "it has a folder where the OS has a link, or the reverse, & would hide what is there: $over"
    # Each path, the root too, must have the SELinux label the OS's policy gives it
    labels=$(setfiles -F -m -n -v -r "$in" /etc/selinux/targeted/contexts/files/file_contexts "$in" 2>&1) || fail "its labels can't be read: $labels"
    [[ -z $labels ]] || fail "wrong SELinux labels: $(head -5 <<< "$labels")"
    umount "$in"

    there=/run/extensions release=$(grep /extension-release.d/ /files)
    [[ $kind == sysext ]] || there=/run/confexts
    mkdir -p $there && ln -s /image.raw $there/{{ name }}.raw
    mount --make-rshared / # systemd mounts it in a namespace of its own, & this one must see that
    merge() {
        "systemd-$kind" refresh --no-reload --mutable=no "$@" > /tmp/log 2>&1 && [[ -e $release ]]
    }
    if sfdisk -qlo Name /image.raw 2> /dev/null | grep -q verity-sig; then
        # on a machine that takes no others, & trusts this certificate alone
        [[ -e /extension.crt ]] || fail "it is signed, but keys/extension.crt is missing"
        for d in /usr/lib/verity.d /etc/verity.d; do [[ ! -d $d ]] || mount -t tmpfs none "$d"; done
        install -D -m 0644 /extension.crt /run/verity.d/extension.crt
        merge --image-policy=root=signed+absent:usr=signed+absent || { cat /tmp/log; fail "it doesn't merge, though its certificate is trusted"; }
    elif ! merge; then
        merge --image-policy='*' || { cat /tmp/log; fail "it doesn't merge"; }
        echo "note: this OS takes signed images only, so sign {{ name }} for it: just sign {{ name }}"
    fi
    # The kernel checks each part as it is read, so read all of it
    while read -r f; do [[ ! -f $f ]] || cat "$f" > /dev/null || fail "$f is damaged"; done < /files

    # What is for any OS has none of the OS's libraries, as `build` checked
    missing=$(! grep -qx ID=_any "$release" || exit 0; while read -r f; do
        [[ -f $f && ! -L $f && $(head -c4 "$f" | tr -d '\0') == $'\177ELF' ]] || continue
        # a program's own libraries are often in its folder under /usr/lib
        libraries=$(LD_LIBRARY_PATH=$(sed -nE 's|^(/usr/lib(64)?/[^/]+)/.+|\1|p' <<< "$f") ldd "$f" 2>&1 || true)
        ! grep 'not found' <<< "$libraries" || echo "... for $f" # one that is missing, or too old
    done < /files)
    [[ -z $missing ]] || fail "libraries that neither it nor the OS has: $missing"

    if [[ -e /test ]]; then
        bash -euo pipefail -x /test > /tmp/log 2>&1 < /dev/null || { cat /tmp/log; fail "its test"; }
    else
        echo "note: {{ name }} has no test of its own"
    fi
    echo "ok   {{ name }}: merges, is labelled, finds its libraries & passes its test"
    EOF
    touch "$out/tested" # `publish` looks for it. A new build starts with an empty folder, so it is never of an older one

# Sign it & push it to your registry, once it has passed `test`, unless it is there already. `podman login` first
[script]
publish name arch=native: (_check name arch) _tools
    config=$({{ again }} _config {{ name }})
    eval "$config"
    [[ -n $registry ]] || { echo 'extendah.toml doesn'"'"'t say where to: add registry = "ghcr.io/you" at the top'; exit 1; }
    [[ -e keys/registry.key ]] || { echo "there is no keys/registry.key: just keygen"; exit 1; }
    login=() image=$({{ again }} _image {{ name }} {{ arch }})
    if [[ ! -e ${image%/*}/tested ]]; then
        # one for another architecture can't be tested on this machine
        [[ {{ arch }} != any && {{ arch }} != {{ native }} ]] || { echo "it hasn't passed its test since it was built: just test {{ name }} {{ arch }}"; exit 1; }
        echo "note: this publishes {{ name }} for {{ arch }} untested"
    fi
    # one for a kernel has it in its name, & a machine asks for its own kernel's
    level=$(sed -n 's|.*/extension-release.d/extension-release.{{ name }}-||p' "${image%/*}/files.txt")
    # one for any architecture can't be signed itself, but it still is in the registry
    [[ {{ arch }} == any ]] || {{ again }} sign {{ name }} {{ arch }}
    for f in "${REGISTRY_AUTH_FILE:-}" "${XDG_RUNTIME_DIR:-/run/user/$UID}/containers/auth.json" "/run/containers/$UID/auth.json"; do
        [[ ! -s $f ]] || { login=(-v "$f:/auth.json:ro" -e REGISTRY_AUTH_FILE=/auth.json); break; }
    done
    # It has the network, so it gets the registry's keys alone
    {{ run }} --network=host "${login[@]}" -v "$PWD/keys/registry.key:/registry.key:ro" -v "$PWD/keys/registry.pub:/registry.pub:ro" -v "$image:/image.raw:ro" \
        -e NAME={{ name }} -e VERSION="$version" -e FILE="${image##*/}" -e REPO="$registry/{{ name }}" -e TAG="${level:-$tag-{{ arch }}}" {{ tools }} << 'EOF'
    tls=true
    [[ $REPO != localhost[:/]* ]] || tls=false
    # skopeo looks for signatures beside the image, & takes only those of this key
    mkdir /tmp/r && printf 'docker:\n  %s:\n    use-sigstore-attachments: true\n' "$REPO" > /tmp/r/r.yaml
    jq -n --arg repo "$REPO" '{default: [{type: "reject"}], transports: {docker: {($repo): [
        {type: "sigstoreSigned", keyPath: "/registry.pub", signedIdentity: {type: "matchRepository"}}]}}}' > /tmp/policy
    to_tag() { skopeo --policy /tmp/policy --registries.d /tmp/r copy -q --src-tls-verify=$tls --dest-tls-verify=$tls "docker://$REPO$1" "docker://$REPO:$TAG"; }

    # There already, & well signed: copying it onto itself checks the signature
    blob=$(sha256sum < /image.raw | cut -d' ' -f1)
    now=$(skopeo inspect --tls-verify=$tls --raw "docker://$REPO:$TAG" 2> /dev/null | jq -r '.layers[0].digest' || true)
    if [[ $now == "sha256:$blob" ]] && to_tag ":$TAG" 2> /dev/null; then
        echo "$REPO:$TAG is this image already"
        exit
    fi

    # The artifact, as the OCI image specification has it: a manifest, an empty config & one file, of the type registered
    # for disk images. skopeo reads it from a folder
    type=application/vnd.efi.img
    [[ $TAG != *-any ]] || type=application/octet-stream # a bare file system isn't one
    a=/tmp/artifact && mkdir $a
    echo 'Directory Transport Version: 1.1' > $a/version
    ln -s /image.raw "$a/$blob"
    empty=44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a # of {}, as the specification has it
    printf '{}' > $a/$empty
    jq -cn --arg type $type --arg blob "sha256:$blob" --arg empty "sha256:$empty" --arg file "$FILE" --argjson size "$(stat -c %s /image.raw)" '{
        schemaVersion: 2, mediaType: "application/vnd.oci.image.manifest.v1+json", artifactType: $type,
        config: {mediaType: "application/vnd.oci.empty.v1+json", digest: $empty, size: 2, data: "e30="},
        layers: [{mediaType: $type, digest: $blob, size: $size, annotations: {"org.opencontainers.image.title": $file}}],
        annotations: ({"org.opencontainers.image.title": env.NAME} + if env.VERSION == "" then {} else {"org.opencontainers.image.version": env.VERSION} end)
    }' > $a/manifest.json

    # First as "staged", signed as it is pushed. Then on to the tag by its digest, as "staged" may be another's by now, &
    # only if the signature is good. So the tag is never unsigned
    skopeo --insecure-policy --registries.d /tmp/r copy -q --dest-tls-verify=$tls --sign-by-sigstore-private-key /registry.key \
        --sign-passphrase-file /dev/null "dir:$a" "docker://$REPO:staged"
    to_tag "@sha256:$(sha256sum < $a/manifest.json | cut -d' ' -f1)"
    echo "published $REPO:$TAG"
    EOF

# ---- Now & then ----

# Show what an image holds & check that it isn't damaged
[script]
show name arch=native: (_check name arch) _tools
    image=$({{ again }} _image {{ name }} {{ arch }})
    {{ run }} --network=none -v "$image:/image.raw:ro" {{ tools }} << 'EOF'
    {{ read_image }}
    fsck.erofs --extract=/tmp/tree --no-preserve-owner /tmp/files > /dev/null 2>&1 || { echo "it is not an extension image"; exit 1; }
    echo "root hash: ${hash:-none, as it is for any architecture}"
    echo "signed:    $([[ -n $signature ]] && jq -r '"for the certificate " + .certificateFingerprint + ", which `just test` checks"' <<< "$signature" || echo no)"
    { cat /tmp/tree/{usr/lib,etc}/extension-release.d/* 2> /dev/null || true; } | sed 's/^/           /'
    cd /tmp/tree
    setuid=$(find . -type f -perm /6000 -printf '/%P\n' | sort | xargs)
    echo "setuid:    ${setuid:-none}"
    find . -mindepth 1 \( -type d -printf '%M %12s /%P/\n' -o -type l -printf '%M %12s /%P -> %l\n' -o -printf '%M %12s /%P\n' \) | sort -k3
    EOF

# Make the keys for `sign` & `publish`, in keys/. Once: whatever trusts them must be told of new ones
[script]
keygen: _tools
    mkdir -p keys
    {{ run }} --network=none -v "$PWD/keys:/keys" -w /keys {{ tools }} << 'EOF'
    # the public ones too: a clone of the repository has those alone
    [[ -z $(ls) ]] || { echo "keys/ has these already: $(echo *). New ones would lock out every machine that trusts them. If the .key files are missing, copy them here"; exit 1; }
    echo '*.key' > .gitignore # first, so that git never sees them
    openssl req -new -x509 -newkey rsa:4096 -nodes -days 3650 -subj "/CN=extension signing" -keyout extension.key -out extension.crt 2> /tmp/log || { cat /tmp/log; exit 1; }
    skopeo generate-sigstore-key --output-prefix registry --passphrase-file /dev/null > /dev/null
    mv registry.private registry.key
    echo 'made keys/. Two are secret & two are to share:'
    echo '  extension.key  SECRET  signs the images               extension.crt  goes on each machine, in /etc/verity.d/'
    echo "  registry.key   SECRET  signs them in the registry     registry.pub   goes in each machine's stowah config"
    echo 'Commit extension.crt, registry.pub & .gitignore. Keep a copy of both .key files somewhere safe, & never in git.'
    EOF

# Sign an image, for machines that only take signed ones. `publish` does it by itself
[script]
sign name arch=native: (_check name arch) _tools
    [[ -e keys/extension.key ]] || { echo "there is no keys/extension.key: just keygen"; exit 1; }
    image=$({{ again }} _image {{ name }} {{ arch }})
    {{ run }} --network=none -v "$PWD/keys/extension.key:/keys/extension.key:ro" -v "$PWD/keys/extension.crt:/keys/extension.crt:ro" -v "$image:/image.raw" {{ tools }} << 'EOF'
    {{ read_image }}
    # whether the signature is this key's, & good
    good() {
        [[ $(jq -r .rootHash <<< "$signature") == "$hash" ]] && openssl smime -verify -binary -inform der -in <(jq -r .signature <<< "$signature" | base64 -d) -content <(printf %s "$hash") \
            -certfile /keys/extension.crt -nointern -noverify > /dev/null 2>&1
    }
    [[ -n $hash ]] || { echo "an image for any architecture can't be signed: build one for each"; exit 1; }
    if [[ -n $signature ]]; then
        good || { echo "it is signed already, but not with this key: build it again"; exit 1; }
        echo "it is signed already"
        exit
    fi
    # The signature, of the hash that covers every file, becomes the image's third partition
    printf %s "$hash" | openssl smime -sign -inkey /keys/extension.key -signer /keys/extension.crt -noattr -binary -outform der -out /tmp/sig
    systemd-repart --definitions=/usr/lib/systemd/repart/definitions/sysext.repart.d --copy-source=/var/empty --architecture={{ arch }} --offline=yes --dry-run=no \
        --seed="$(sfdisk --disk-id /image.raw)" --join-signature="$hash:/tmp/sig" --certificate=/keys/extension.crt /image.raw > /tmp/log 2>&1 || { cat /tmp/log; exit 1; }
    {{ read_image }}
    good || { cat /tmp/log; echo "its signature is not good after signing"; exit 1; }
    echo "signed"
    EOF

# Do one command, or several, for every extension, & say at the end which failed: `just each build test`
[script]
each +commands:
    failed=()
    config=$({{ again }} _config)
    eval "$config"
    for n in $names; do
        for c in {{ commands }}; do
            echo "== $c $n"
            {{ again }} "$c" "$n" < /dev/null || { failed+=("$c $n"); [[ ! $c =~ ^(build|test)$ ]] || rm -rf "output/$n-{{ native }}"; break; } # it gets no further, but the others do
        done
    done
    (( ! ${#failed[@]} )) || { printf 'failed: %s\n' "${failed[@]}"; exit 1; }

# ---- The steps of a build ----

# In a container of BASE, the OS: install PACKAGES & keep what they add to /usr & /opt, in OUT/packages.tar
[script]
_packages base packages out:
    {{ run }} --pull=newer -v "$PWD/{{ out }}:/out" -e packages={{ quote(packages) }} {{ quote(base) }} bash -euo pipefail -s << 'EOF'
    fail() { echo "packages: $*" >&2; exit 1; }
    policy=/etc/selinux/targeted/contexts/files/file_contexts
    [[ -s $policy ]] || fail "the OS has no SELinux policy to label files by"
    rpm -qa | sort > /tmp/before
    find /etc/systemd -type l | sort > /tmp/links
    semodule -l | sort > /tmp/modules
    # Fedora lets its mirrors be some days behind, but a new build must not bring back older packages. With the older dates
    # taken out of its list of mirrors, dnf goes on until it has one that isn't behind
    fresh=()
    if grep -qx ID=fedora /usr/lib/os-release && dnf -q repolist | grep -q '^updates '; then
        list="https://mirrors.fedoraproject.org/metalink?repo=updates-released-f$(. /usr/lib/os-release && echo "$VERSION_ID")&arch=$(uname -m)"
        # after a dropped connection too, & to a file, as into a pipe a second try would repeat what had already come
        curl -fsSL --retry 5 --retry-all-errors -o /tmp/mirrors "$list"
        sed '/<mm0:alternates>/,/<\/mm0:alternates>/d' /tmp/mirrors > /tmp/updates
        fresh=(--setopt=updates.metalink=file:///tmp/updates)
    fi
    {{ install }} "${fresh[@]}" $packages >&2 < /dev/null

    # A sysext only adds files, so what the OS has must stay as it is
    changed=$(rpm -qa | sort | comm -23 /tmp/before -)
    [[ -z $changed ]] || fail "they replace packages the OS has, which a sysext can't: $changed"
    mapfile -t added < <(rpm -qa | sort | comm -13 /tmp/before - | grep -v '^gpg-pubkey-')
    (( ${#added[@]} )) || fail "the OS has them already"
    modules=$(semodule -l | sort | comm -13 /tmp/modules -)
    [[ -z $modules ]] || fail "they add SELinux modules, which a sysext can't load: put these packages in the OS image: $modules"
    caps=$(rpm -q --qf '[%{FILECAPS}|%{FILENAMES}\n]' "${added[@]}" | grep -vE '^(\(none\))?\|' || true)
    [[ -z $caps ]] || fail "these files need capabilities, which a sysext can't give: $caps"

    # Their files, but not the ghosts, which are made as they are installed or run. Some say /lib64 for what is in /usr/lib64
    in_usr='s#^/(bin|sbin|lib|lib64)/#/usr/\1/#'
    rpm -ql --noghost "${added[@]}" | sed -E "$in_usr" | grep -E '^/(usr|opt)/' | grep -v '^/usr/lib/\.build-id' | sort -u > /tmp/ship || fail "they have nothing in /usr or /opt"
    left=$(rpm -ql "${added[@]}" | sed -E "$in_usr" | grep -v '^/usr/lib/\.build-id' | sort -u | comm -23 - /tmp/ship | while read -r f; do [[ ! -e $f && ! -L $f ]] || echo "$f"; done)
    [[ -z $left ]] || printf 'note: left out, as they are not in /usr or /opt, or were made while installing. If one is needed, add it to the folder, or for /etc to a confext:\n%s\n' "$left" >&2
    # The units they turned on, in /etc, are turned on in /usr instead
    find /etc/systemd -type l | sort | comm -13 /tmp/links - | while read -r l; do
        to=/usr/lib/${l#/etc/}
        mkdir -p "${to%/*}" && cp -P "$l" "$to" && echo "$to"
    done >> /tmp/ship
    command -v tar > /dev/null || {{ install }} -q "${fresh[@]}" tar >&2 < /dev/null
    tar --no-recursion -cPf /out/packages.tar -T /tmp/ship

    # It fits this OS alone, labelled as its SELinux policy says
    (. /usr/lib/os-release && echo "$ID $VERSION_ID") > /out/os
    for f in '' .subs .subs_dist .local .homedirs; do [[ ! -e $policy$f ]] || cp "$policy$f" "/out/labels$f"; done
    EOF

# With no network: make the image from the folder SRC & what is in OUT by now. It is a disk with two partitions: the files
# (erofs) & the hashes that protect them (verity). For ARCH=any it is the files alone, as systemd finds a partition by its
# architecture
[script]
_pack name arch src out:
    src=()
    [[ ! -d {{ quote(src) }} ]] || src=(-v "$PWD/"{{ quote(src) }}:/src:ro)
    {{ run }} --network=none "${src[@]}" -v "$PWD/{{ out }}:/out" -e SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-0}" -e config -e level {{ tools }} << 'EOF'
    fail() { echo "pack: $*" >&2; exit 1; }
    umask 022
    eval "$config" # its settings
    # Packages are of one OS, so what they are in is for that one
    from=$(cat /out/os 2> /dev/null || true)
    [[ -z $from || -z $os || $os == any || $os == "$from" ]] || fail "it is for os = \"$os\", but its packages are from $from"
    os=${os:-${from:-any}}

    # Its files, in one tree. The folder's own come last & win; they are root's, & writable by root alone
    mkdir /tree
    cd /tree
    for t in /out/*.tar; do [[ ! -e $t ]] || tar -xf "$t"; done
    for r in /src/rpms/*.rpm; do
        [[ -e $r ]] || continue
        rpm -qp --nosignature --qf '[%{FILECAPS}|%{FILENAMES}\n]' "$r" >> /tmp/caps
        rpm2cpio "$r" | cpio -idm --quiet
    done
    [[ -z $(find /src/patches -xtype l 2> /dev/null || true) ]] || fail "patches/ is or has a link to outside the extension's folder"
    for p in /src/patches/*.patch; do
        [[ ! -e $p ]] || patch -p1 --fuzz=0 --forward --batch --no-backup-if-mismatch -r - < "$p" >&2 || fail "${p##*/} doesn't fit any more: what it changes, or a line beside it, is different now"
    done
    for t in usr opt etc; do
        [[ ! -d /src/$t ]] || tar -C /src --owner=0 --group=0 --mode=u=rwX,go=rX -cf - "$t" | tar -xf -
    done
    caps=$(grep -svE '^(\(none\))?\|' /tmp/caps || true)
    [[ -z $caps ]] || fail "these files need capabilities, which a sysext can't give: $caps"
    # /usr/sbin is a link to /usr/bin now. A folder in its place would hide every program there
    [[ ! -d usr/sbin ]] || { mkdir -p usr/bin && cp -a usr/sbin/. usr/bin/ && rm -r usr/sbin; }

    # What it is, & what it must not hold
    [[ -n $(find . ! -type d -print -quit) ]] || fail "it holds no files"
    where="/usr & /opt" tops='usr|opt' release=usr/lib/extension-release.d
    [[ $kind != confext ]] || where=/etc tops=etc release=etc/extension-release.d
    others=$(find . -mindepth 1 -maxdepth 1 -printf '%f\n' | grep -vxE "$tops" | xargs || true)
    [[ -z $others ]] || fail "a $kind adds to $where only, not to: $others. A sysext & a confext are two extensions"
    # Only the setuid programs that extendah.toml names stay so. They must be root's already, as every file of the image will
    # be: another user's program would become root's
    keep=()
    for f in $setuid; do keep+=(! -path ".$f"); done
    find . -type f -perm /6000 "${keep[@]}" -printf 'note: no longer setuid, as no "setuid" in extendah.toml names it: /%P\n' -exec chmod a-s {} +
    for f in $setuid; do
        [[ -f .$f && ! -L .$f ]] || fail "extendah.toml has setuid = [\"$f\"], but the sysext holds no such file. If it is a link, name the program it leads to"
        [[ -u .$f && -O .$f && -G .$f ]] || fail "extendah.toml has setuid = [\"$f\"], but in what it comes from it isn't setuid & root's: $(stat -c '%A, owner %u:%g' ".$f")"
    done
    bad=$(find . \( ! -type f ! -type d ! -type l -o -name '*[[:cntrl:]]*' \) -printf '/%P ')
    [[ -z $bad ]] || fail "devices, sockets & names with control characters are refused: $bad"
    # what the machine is, which certificates it trusts & how it merges extensions
    bad=$(find . -regextype posix-extended -regex '\./(usr/lib|usr/local/lib|etc)/(os-release|extension-release\.d|verity\.d|systemd/(sysext|confext|system)\.conf(\.d)?|systemd/system/((systemd-\.)?service\.d|systemd-(sysext|confext)[^/]*))' -printf '/%P ')
    [[ -z $bad ]] || fail "these would change what the machine is, or trusts: $bad"

    # The architecture is a promise, so look at what CPU each program is for
    find . -type f | while IFS= read -r f; do [[ $(head -c4 "$f" | tr -d '\0') != $'\177ELF' ]] || echo "$f"; done > /tmp/programs
    other=$(while IFS= read -r f; do
        cpu=$(readelf -hW "$f" 2> /dev/null | sed -n 's/^ *Machine: *//p')
        case $cpu in
            *X86-64) cpu=x86-64 ;;
            AArch64) cpu=arm64 ;;
            *80386) [[ {{ arch }} != x86-64 ]] || continue ;; # it runs those too
            *) [[ -x $f ]] || continue ;; # firmware, for a chip of its own
        esac
        [[ $cpu == {{ arch }} ]] || echo "${f#.} is for $cpu"
    done < /tmp/programs)
    [[ -z $other ]] || fail $'this is for ARCH={{ arch }}, but:\n'"$other"

    # So is any OS: a program must bring its loader & each library, & look for them where they are. If it doesn't, it gets the
    # OS's, & may crash
    if [[ $os == any ]]; then
        # whether a path leads to a file of ours, on a machine where / is /tree
        ours() {
            local p=/tree${1/#\/lib/\/usr\/lib} to
            for _ in {1..9}; do [[ -L $p ]] || break; to=$(readlink "$p"); [[ $to == /* ]] && p=/tree$to || p=${p%/*}/$to; done
            p=$(realpath -qe "$p") && [[ $p == /tree/* && -f $p ]]
        }
        needs=$(while IFS= read -r f; do
            f=${f#.} uses=$(readelf -dW "/tree$f" 2> /dev/null || true)
            loader=$(readelf -lW "/tree$f" 2> /dev/null | sed -n 's/.*interpreter: \(.*\)\]/\1/p')
            looks=$(sed -nE 's/.*\(R(UN)?PATH\).*\[(.*)\]/\2/p' <<< "$uses") looks=${looks//'${ORIGIN}'/'$ORIGIN'} looks=${looks//'$ORIGIN'/${f%/*}}
            [[ $uses != *'(SONAME)'* ]] || loader="" # libc has one, but as a library it is started by its program's
            [[ -z $loader ]] || ours "$loader" || echo "$f needs $loader"
            sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p' <<< "$uses" | while IFS= read -r lib; do
                # a program must find it. A library may use what its program has loaded, so there it is enough that we have it
                places=$(if [[ -n $loader ]]; then printf '%s\n' ${looks//:/ }; else find . -name "$lib" -printf '/%h\n' | sed 's|^/\.||'; fi)
                found=$(for d in $places; do ! ours "$d/$lib" || echo yes; done)
                [[ -n $found ]] || echo "$f needs $lib"
            done
        done < /tmp/programs)
        [[ -z $needs ]] || fail $'it isn\'t for any OS, as it uses libraries of the one it was built on. Say which, such as os = "fedora 45", or see docs/types.md:\n'"$needs"
        [[ -z $level && ! -e usr/lib/modules ]] || fail "what is for one kernel, such as kernel modules, isn't for any OS. Say which, such as os = \"fedora 45\""
        # a script needs what runs it, which most systems have, but not all
        with=$(find . -type f -perm /111 -exec sed -n '1s/^#! *//p' {} \; 2> /dev/null | sed -E 's|^/usr/bin/env (-S )?||; s/ .*//; s|.*/||' | sort -u | grep -vx sh | xargs || true)
        [[ -z $with ]] || echo "note: its scripts need these on the machine: $with"
    fi

    # Who it is for: systemd reads this before it merges it
    file=${file:-@n${version:+_@v}_@a.$kind}
    file=${file//@n/{{ name }}} file=${file//@v/$version} file=${file//@a/{{ arch }}}
    mkdir -p $release && release+=/extension-release.{{ name }}
    {
        echo "ID=$([[ $os == any ]] && echo _any || echo "${os% *}")"
        [[ $os != *' '* ]] || echo "VERSION_ID=${os#* }"
        [[ -z $level ]] || echo "${kind^^}_LEVEL=$level"
        [[ {{ arch }} == any ]] || echo "ARCHITECTURE={{ arch }}"
        echo "${kind^^}_SCOPE=system"
        [[ -z $version ]] || printf '%s\n' "${kind^^}_ID={{ name }}" "${kind^^}_VERSION_ID=$version"
        # it brings units, so systemd must read them as it merges
        [[ -z $(find {usr/lib,etc}/systemd/{system,user} ! -type d -print -quit 2> /dev/null) ]] || echo EXTENSION_RELOAD_MANAGER=1
        [[ -z $restart ]] || echo "EXTENSION_RESTART_UNITS=$restart"
    } > $release
    # so that the image's file name may hold a version
    setfattr -n user.extension-release.strict -v 0 $release
    find . ! -type d -printf '/%P\n' | LC_ALL=C sort > /out/files.txt

    # The image, by systemd's own tool. IDs come from the name, to be the same from one build to the next
    labels=/out/labels
    [[ -e $labels ]] || labels=/etc/selinux/targeted/contexts/files/file_contexts
    options="--file-contexts=$labels --all-root -T$SOURCE_DATE_EPOCH -zlz4hc,12 -C65536"
    id=$(uuidgen --sha1 --namespace @dns --name {{ name }}-{{ arch }})
    if [[ {{ arch }} == any ]]; then
        mkfs.erofs $options -U "$id" "/out/$file.raw" .
    else
        SYSTEMD_REPART_MKFS_OPTIONS_EROFS=$options systemd-repart --make-ddi=$kind --copy-source=/tree --architecture={{ arch }} --seed="$id" \
            --offline=yes --defer-partitions=root-verity-sig "/out/$file.raw"
    fi > /tmp/log 2>&1 || { cat /tmp/log >&2; rm -f "/out/$file.raw"; fail "the image could not be made"; }
    rm -f /out/*.tar /out/os /out/labels*
    echo "built {{ out }}/$file.raw: a $kind for $([[ $os == any ]] && echo any OS || echo "$os"), $(wc -l < /out/files.txt) files, $(( $(stat -c %s "/out/$file.raw") / 1024 )) KB"
    EOF

# ---- What the others share ----

# For `show` & `sign`: reads /image.raw, & stops if its files aren't the ones it was made with. It sets hash, the root hash
# that covers every file, & signature: "" if it has none. The files' own partition is left in /tmp/files
read_image := '''
    # a line for each partition: the files, the hashes &, in a signed image, the signature
    parts=$(sfdisk -qlo Start,Sectors,UUID /image.raw 2> /dev/null | tail -n +2 || true)
    part() { read -r start size _ < <(sed -n "$1p" <<< "$parts"); dd if=/image.raw bs=512 skip="$start" count="$size" status=none; }
    hash="" signature=""
    if [[ -z $parts ]]; then
        ln -sf /image.raw /tmp/files # for any architecture
    else
        part 1 > /tmp/files
        part 2 > /tmp/hashes
        # the two partitions' IDs are the two halves of the hash
        hash=$(head -2 <<< "$parts" | awk '{printf "%s", tolower($3)}' | tr -d -)
        veritysetup verify /tmp/files /tmp/hashes "$hash" || { echo "its files are not the ones it was made with"; exit 1; }
        (( $(wc -l <<< "$parts") < 3 )) || signature=$(part 3 | tr -d '\0')
    fi
'''

# The settings in extendah.toml as shell variables: those for all, & those of NAME. For CI, the environment wins
[script]
_config name="": _tools
    [[ -e extendah.toml ]] || { echo "there is no extendah.toml here. To start one: just new NAME" >&2; exit 1; }
    {{ run }} --network=none -v "$PWD/extendah.toml:/extendah.toml:ro" -e EXTENDAH_BASE -e EXTENDAH_TAG -e EXTENDAH_VERSION {{ tools }} << 'EOF'
    twice=$(grep -oE '^ *\[[^]]+\]' /extendah.toml | tr -d ' ' | sort | uniq -d | xargs || true)
    [[ -z $twice ]] || { echo "extendah.toml: this is in it twice: $twice" >&2; exit 1; }
    yq -p toml -o json /extendah.toml | jq -r --arg name {{ quote(name) }} '
        def stop: "extendah.toml: \(.)\n" | halt_error(1);
        # a misspelt setting must not go unnoticed
        def only($where; $known): if type != "object" then "\($where) must be a section: [\($where)]" | stop
            else (keys - $known)[] | "\($where) has no setting called \(.)" | stop end;
        # a setting that is text, as $re describes it & $what says in words. "" if it is not there
        def text($what; $re): . // "" | if type == "string" and test($re) then . else "\(.) is not \($what)" | stop end;
        def or_env($var): if (env[$var] // "") == "" then . else env[$var] end; # for CI, the environment wins
        def list: . // [] | if type == "array" then join(" ") else "\(.) is not a list, such as [\"\(.)\"]" | stop end;

        . // {} | . as $all | ((.sysext // {} | keys) + (.confext // {} | keys)) as $names
        | only("the top"; ["base", "registry", "tag", "sysext", "confext"]),
          (if ($names | unique) != ($names | sort) then "a sysext & a confext have the same name" | stop else empty end),
          {
              names: ($names | join(" ")), registry: (.registry | text("a registry"; "")),
              tag: (.tag | or_env("EXTENDAH_TAG") // "latest" | text("a tag"; "^[0-9A-Za-z._-]+$"))
          },
          if $name == "" then empty else
              (if .sysext[$name]? then "sysext" elif .confext[$name]? then "confext" else "there is no \($name), only: \($names | join(" "))" | stop end) as $kind
              | .[$kind][$name]
              | only("\($kind).\($name)"; ["base", "os", "kernel", "packages", "restart", "file", "version"] + if $kind == "sysext" then ["setuid"] else [] end),
                {
                    kind: $kind, packages: (.packages | list), restart: (.restart | list), setuid: (.setuid | list),
                    base: (.base // $all.base | or_env("EXTENDAH_BASE") // "quay.io/fedora/fedora-bootc:45" | text("an image"; "")),
                    kernel: (.kernel // false | if type == "boolean" then . else "kernel is true or false, not \(.)" | stop end),
                    file: (.file | text("a file name: it goes in output/"; "^[^/]*$")),
                    os: (.os | text("an OS: it is any, or a name & a release, as /etc/os-release has its ID & VERSION_ID: fedora 45"; "^(any|[a-z0-9._-]+ [0-9A-Za-z._-]+)?$")),
                    version: (.version | or_env("EXTENDAH_VERSION") | text("a version: it is letters, digits & . - ~ ^"; "^[0-9A-Za-z.~^-]*$"))
                }
          end
        | to_entries[] | "\(.key)=\(.value | @sh)"'
    EOF

# Names go into commands & file names, so they are plain
_check name arch:
    @[[ {{ quote(name) }} =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo "a name is lowercase letters, digits & dashes, not:" {{ quote(name) }}; exit 1; }
    @[[ {{ quote(arch) }} =~ ^(x86-64|arm64|any)$ ]] || { echo "ARCH is x86-64, arm64 or any, not:" {{ quote(arch) }}; exit 1; }

# The path of an image
_image name arch:
    @realpath -e output/{{ name }}-{{ arch }}/*.raw 2> /dev/null || { echo "it isn't built yet: just build {{ name }} {{ arch }}" >&2; exit 1; }

# The image with the tools: made once, then kept by podman. selinux-policy-targeted has the labels, for when no OS gives them
[script]
_tools:
    podman image exists localhost/extendah-tools || echo "making the tools image: a few minutes, the first time only" >&2
    log=$(mktemp) && trap 'rm -f "$log"' EXIT
    podman build -q -t localhost/extendah-tools - > "$log" 2>&1 << 'EOF' || { cat "$log" >&2; exit 1; }
    FROM quay.io/fedora/fedora:45
    RUN {{ install }} -q attr binutils cpio erofs-utils jq openssl patch selinux-policy-targeted skopeo systemd-udev util-linux veritysetup yq && dnf clean all
    EOF

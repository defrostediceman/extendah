#!/usr/bin/env bash
# Tests extendah itself, in a copy of the repository: `just test-extendah`. `just each test` tests the extensions
# What is in '' is for the files these write, `!` is before what should fail, & `yes` & `no` run the functions:
# shellcheck disable=SC2016,SC2251,SC2329
set -euo pipefail
work=$(mktemp -d -p /var/tmp) failed=0 e=extensions
trap 'podman rm -fv extendah-registry > /dev/null 2>&1 || true; rm -rf -- "${work:?}"' EXIT
cp extendah.just justfile "$work" && cd "$work"
# If this script itself breaks, the checks after that never run, which must not pass for success
trap 'echo "FAIL the tests stopped at line $LINENO, before the end"; said it out' ERR
arch=$(uname -m | sed 's/x86_64/x86-64/; s/aarch64/arm64/') sudo=$(command -v sudo || command -v run0)

# A check writes to `log`, & the steps between the checks write to `out`, so that a failure can show what was said
# yes NAME COMMAND...: it must succeed. no NAME WORDS COMMAND...: it must fail, & say these words
yes() { if "${@:2}" > log 2>&1; then echo "ok   $1"; else wrong "$1" "should succeed" "${@:2}"; fi; }
no() { if ! "${@:3}" > log 2>&1 && grep -q -- "$2" log; then echo "ok   $1"; else wrong "$1" "should fail & say \"$2\"" "${@:3}"; fi; }
wrong() { # NAME WHAT-SHOULD-HAPPEN COMMAND...
    echo "FAIL $1 (tests/run.sh:${BASH_LINENO[1]})"
    echo "     $2: ${*:3}"
    said it log
    [[ -s log ]] || said 'the step before it' out
    failed=1
}
said() { [[ ! -s $2 ]] || sed "s/^/     $1 said: /" "$2"; } # WHO FILE
file() { mkdir -p "$(dirname "$e/$1")" && printf '%b' "${2:-x}" > "$e/$1"; }
# add KIND.NAME SETTINGS...: an extension in extendah.toml
add() {
    printf '\n[%s]\n' "$1" >> extendah.toml; shift
    ((! $#)) || printf '%s\n' "$@" >> extendah.toml
}
packages() { add "sysext.$1" "packages = [\"$2\"]"; }
# with SETTINGS TOP COMMAND...: with these in extendah.toml, for one command
with() {
    local was
    was=$(cat extendah.toml)
    printf '%b\n%s\n%b\n' "$2" "$was" "$1" > extendah.toml; shift 2
    "$@"
    local rc=$?
    printf '%s\n' "$was" > extendah.toml; return "$rc"
}
sum() { sha256sum < "$1" | cut -d' ' -f1; }

no no-file 'no extendah.toml here' just build x
echo 'tag = "latest"' > extendah.toml
yes toml-no-section just each show
# What a build must refuse
for n in both empty release merge away setuid over; do add sysext.$n; done
for n in trust policy cmerge; do add confext.$n; done
file both/usr/x
file both/etc/x
no refuse-both 'are two extensions' just build both
mkdir -p $e/empty
no refuse-empty 'holds no files' just build empty
add sysext.nothing
no refuse-nothing 'nothing to build' just build nothing
file release/usr/lib/os-release
no refuse-release 'or trusts' just build release
file trust/etc/verity.d/x.crt
no refuse-certificate 'or trusts' just build trust
file policy/etc/systemd/confext.conf
no refuse-policy 'or trusts' just build policy
file cmerge/etc/systemd/system/systemd-confext.service.d/x.conf
no refuse-merge-unit 'or trusts' just build cmerge
add confext.prefix
file prefix/etc/systemd/system/systemd-.service.d/x.conf
no refuse-prefix 'or trusts' just build prefix
file away/Containerfile 'FROM scratch\nCOPY justfile /srv/x\n'
no refuse-elsewhere 'not to: srv' just build away
packages caps mtr
no refuse-capabilities 'need capabilities' just build caps
add sysext.rpmcaps
mkdir -p $e/rpmcaps/rpms
podman run --rm --security-opt label=disable -v "$PWD/$e/rpmcaps/rpms:/o" quay.io/fedora/fedora:45 dnf -yq --setopt=minrate=100k --setopt=timeout=10 download --destdir=/o mtr > out 2>&1 < /dev/null
no refuse-rpm-capabilities 'need capabilities' just build rpmcaps
packages has bash
no refuse-installed 'has them already' just build has
packages modules swtpm-selinux
no refuse-modules 'SELinux modules' just build modules

# Mistakes in extendah.toml
no toml-unknown 'no setting called package' with '[sysext.t]\npackage = ["x"]' '' just build t
no toml-type 'is not a list' with '[sysext.t]\npackages = "x"' '' just build t
no toml-top 'the top has no setting called bse' with '' 'bse = "x"' just _config
no toml-twice 'the same name' with '[confext.both]' '' just _config
no toml-missing 'there is no t, only' just build t
no toml-section 'in it twice' with '[sysext.both]' '' just _config
no toml-os 'is not an OS' with '[sysext.t]\nos = "_any"' '' just build t
no toml-kernel 'kernel is true or false' with '[sysext.t]\nkernel = "7"' '' just build t
no toml-file 'not a file name' with '[sysext.t]\nfile = "../t"' '' just build t
no toml-setuid-confext 'no setting called setuid' with '[confext.t]\nsetuid = ["/etc/t"]' '' just build t
no toml-each 'no setting called bse' with '' 'bse = "x"' just each show
no toml-inject 'packages' with '[sysext.t]\npackages = ["bash\\nEOF\\ntouch INJECTED\\n"]' '' just build t
yes toml-injected test ! -e INJECTED

# "any" is a promise. dyn uses the OS's libraries, bundled brings them, & static has none
gcc='FROM quay.io/fedora/fedora:45 AS b\nRUN dnf -yq --setopt=minrate=100k --setopt=timeout=10 install gcc glibc-static patchelf\nRUN echo "int puts(const char*); int main(){puts(\\"it runs\\");}" > /a.c && mkdir -p /t/usr/bin /t/usr/lib/bundled && ld=$(ls /lib*/ld-linux-*.so.? | tail -1)'
file dyn/Containerfile "$gcc && gcc /a.c -o /t/usr/bin/dyn\nFROM scratch\nCOPY --from=b /t /\n"
file dyn/test 'test "$(dyn)" = "it runs"\n'
file static/Containerfile "$gcc && gcc -static /a.c -o /t/usr/bin/static\nFROM scratch\nCOPY --from=b /t /\n"
file static/test 'test "$(static)" = "it runs"\n'
file bundled/Containerfile "$gcc && gcc /a.c -o /t/usr/bin/bundled && cp -L /lib64/libc.so.6 \$ld /t/usr/lib/bundled/ && patchelf --set-interpreter /usr/lib/bundled/\${ld##*/} --set-rpath /usr/lib/bundled /t/usr/bin/bundled\nFROM scratch\nCOPY --from=b /t /\n"
file bundled/test 'test "$(bundled)" = "it runs"\n'
add sysext.dyn
no any-needs-libraries 'dyn needs libc.so.6' just build dyn
sed -i 's/^\[sysext.dyn\]$/&\nos = "fedora 45"/' extendah.toml
yes os-given just build dyn
yes os-test just test dyn
just show dyn > out 2>&1
yes os-release grep VERSION_ID=45 out
for n in static bundled; do
    add sysext.$n 'os = "any"'
    yes any-$n just build $n
    yes any-$n-test just test $n
done
file norpath/Containerfile "$(sed 's/ --set-rpath .usr.lib.bundled//; s/bundled/norpath/g' $e/bundled/Containerfile)"
add sysext.norpath 'os = "any"'
no any-finds-its-own 'norpath needs libc.so.6' just build norpath
# a library may be a link, absolute too, & need not have a name of its own
file links/Containerfile "$gcc && cd /t/usr/lib/bundled && echo 'int two(){return 2;}' > /b.c && gcc -shared -Wl,-soname,libb.so.1 /b.c -o libb.so.1.0 && ln -s /usr/lib/bundled/libb.so.1.0 libb.so.1 && gcc -shared -Wl,--no-as-needed /b.c ./libb.so.1.0 -o plugin.so && gcc /a.c -o /t/usr/bin/links && cp -L /lib64/libc.so.6 \$ld . && patchelf --set-interpreter /usr/lib/bundled/\${ld##*/} --set-rpath '\${ORIGIN}/../lib/bundled' /t/usr/bin/links\nFROM scratch\nCOPY --from=b /t /\n"
file links/test 'test "$(links)" = "it runs"\n'
add sysext.links 'os = "any"'
yes any-links just build links
yes any-links-test just test links
no any-one-architecture "static is for $arch" just build static any
mkdir -p $e/wrong/usr/bin && cp /usr/bin/true $e/wrong/usr/bin/wrong
add sysext.wrong 'os = "fedora 45"'
no wrong-architecture "wrong is for $arch" just build wrong "$([[ $arch == arm64 ]] && echo x86-64 || echo arm64)"
add sysext.riscv 'os = "fedora 45"'
mkdir -p $e/riscv/usr/bin && head -c 4096 /usr/bin/true > $e/riscv/usr/bin/x && printf '\xf3\0' | dd of=$e/riscv/usr/bin/x bs=1 seek=18 conv=notrunc status=none
chmod +x $e/riscv/usr/bin/x
no wrong-cpu 'is for RISC-V' just build riscv
add sysext.newer 'os = "fedora 45"'
file newer/Containerfile "$gcc && gcc /a.c -o /t/usr/bin/newer && sed -i 's/GLIBC_2.34/GLIBC_9.99/' /t/usr/bin/newer\nFROM scratch\nCOPY --from=b /t /\n"
just build newer > out 2>&1
no library-too-old 'GLIBC_9.99' just test newer
file dropin/usr/lib/systemd/system/sshd.service.d/x.conf '[Service]\n'
mkdir -p $e/dropin/usr/share/zz && cp $e/static/Containerfile $e/dropin/ && sed -i 's|/t/usr/bin/static|/t/usr/lib/zz|' $e/dropin/Containerfile
add sysext.dropin
just build dropin > out 2>&1
yes label-by-type just test dropin
add sysext.korean
file korean/usr/share/po.ko.js
yes any-korean just build korean
add sysext.module
file module/usr/lib/modules/1/x.ko
no any-module 'kernel modules' just build module
packages other hiredis
sed -i 's/^\[sysext.other\]$/&\nos = "fedora 44"/' extendah.toml
no os-differs 'packages are from fedora 45' just build other
add sysext.script
file script/usr/bin/script '#!/usr/bin/env python3\n'
chmod +x $e/script/usr/bin/script
just build script > out 2>&1
yes any-script grep 'on the machine: python3' out

no refuse-name 'a name is' just build 'x$(touch INJECTED)'
yes refuse-name-not-run test ! -e INJECTED
file over/usr/tmp/x
just build over > out 2>&1
no refuse-hiding 'would hide' just test over
add sysext.link
mkdir -p $e/link/usr/share
ln -s /tmp $e/link/usr/share/man
just build link > out 2>&1
no refuse-hiding-link 'would hide' just test link

# One of each kind, through every step
no new-kind 'KIND is' just new thing conf
yes new just new thing
yes new-confext just new conf confext
yes build just build thing
yes build-confext just build conf
printf '/usr/bin/thing\n/usr/lib/extension-release.d/extension-release.thing\n' > want
yes files diff want output/thing-"$arch"/files.txt
yes test just test thing
yes test-confext just test conf
# As on a machine without sudo: all of PATH but that, & a run0 that says so. On one that is, every test shows it
if [[ $UID != 0 && $sudo == */sudo ]]; then
    mkdir nosudo && (
        IFS=:
        for d in $PATH; do ln -s "$d"/* nosudo/ 2> /dev/null || true; done
    )
    rm -f nosudo/{sudo,run0}
    printf '#!/bin/sh\necho "this is run0" >&2\nexec %s "$@"\n' "$sudo" | install -m 0755 /dev/stdin nosudo/run0
    PATH=$PWD/nosudo just test thing > out 2>&1
    yes test-run0 test "$(grep -cE '^(this is run0|ok   thing: .*)$' out)" = 2
fi
echo false >> $e/conf/test
no test-fails 'FAIL conf: its test' just test conf
sed -i '$d' $e/conf/test
no sign-without-keys 'just keygen' just sign thing
no publish-without-keys 'just keygen' with '' 'registry = "localhost:5056/t"' just publish thing
yes keygen just keygen
no keygen-again 'New ones would lock out' just keygen
mkdir clone && (
    cd clone && cp ../extendah.just ../justfile . && mkdir keys && cp ../keys/{extension.crt,registry.pub} keys/
    no keygen-clone 'New ones would lock out' just keygen
    yes keygen-clone-keeps cmp keys/extension.crt ../keys/extension.crt
    exit $failed
) || failed=1
yes keys-secret test "$(stat -c %a keys/extension.key keys/registry.key | sort -u)" = 600
git init -q .
yes keys-ignored test "$(git check-ignore keys/*.key | wc -l)" = 2
yes sign just sign thing
cp keys/extension.crt mine.crt
podman run --rm --network=none --security-opt label=disable -v "$PWD/keys:/k" localhost/extendah-tools openssl req -new -x509 -newkey rsa:2048 -nodes -subj /CN=other -keyout /dev/null -out /k/extension.crt > out 2>&1
no test-wrong-certificate 'its certificate is trusted' just test thing
no publish-wrong-certificate 'not with this key' just sign thing
cp mine.crt keys/extension.crt
yes sign-confext just sign conf
yes test-signed just test thing
yes test-signed-confext just test conf
image=$(echo output/thing-"$arch"/*.raw) && before=$(sum "$image")
just build thing > out 2>&1 && just sign thing >> out 2>&1
yes same test "$(sum "$image")" = "$before"
# & with a tools image made somewhere else, whose machine ID is another
printf 'FROM localhost/extendah-tools\nRUN echo 0123456789abcdef0123456789abcdef > /etc/machine-id\n' | podman build -q -t localhost/extendah-test-tools - > out 2>&1
sed 's|extendah-tools bash|extendah-test-tools bash|' extendah.just > other.just
just build thing > out 2>&1 && just -f other.just -d . sign thing >> out 2>&1
yes same-elsewhere test "$(sum "$image")" = "$before"
podman rmi -f localhost/extendah-test-tools > out 2>&1

# Names as the UAPI specifications have them. That systemd merges a signed one shows that its partitions are right
yes uapi-name test "${image##*/}" = "thing_$arch.sysext.raw"
yes uapi-name-confext test -e "output/conf-$arch/conf_$arch.confext.raw"
# A changed file must show, & not be signed
change() {
    local at
    at=$(grep -abo 'hello from thing' "$1" | head -1 | cut -d: -f1)
    printf j | dd of="$1" bs=1 seek="$at" conv=notrunc status=none
}
change "$image"
no show-changed 'not the ones' just show thing
no test-changed 'is damaged' just test thing
just build thing > out 2>&1
change "$image"
no sign-changed 'not the ones' just sign thing
just build thing > out 2>&1

# Other architectures, a version & a file name
other=arm64
[[ $arch != arm64 ]] || other=x86-64
sed -i 's/^\[sysext.thing\]$/&\nfile = "@n_@v_@a"/' extendah.toml
yes empty-variable env EXTENDAH_VERSION= EXTENDAH_BASE= EXTENDAH_TAG= just build thing
yes other env EXTENDAH_VERSION=1.2.3 just build thing $other
yes other-version grep SYSEXT_VERSION_ID=1.2.3 <(just show thing $other)
yes other-name test -e output/thing-$other/thing_1.2.3_$other.raw
sed -i '/^file = /d' extendah.toml
yes any just build thing any
yes any-test just test thing any
no any-sign "can't be signed" just sign thing any

no version 'is not a version' env EXTENDAH_VERSION=1_2 just build thing

# What a Containerfile sees, & what it may bring
add confext.cf
file cf/Containerfile 'FROM quay.io/fedora/fedora:45 AS b\nCOPY . /all\nRUN mkdir -p /t/etc && ls -A /all > /t/etc/seen\nFROM scratch\nCOPY --from=b /t /\n'
file cf/test 'grep -qx justfile /etc/seen\n! grep -qx keys /etc/seen\n'
yes containerfile-confext just build cf
yes containerfile-no-keys just test cf
add sysext.sbin
file sbin/usr/sbin/sbin-thing '#!/bin/sh\n'
file sbin/test 'test -e /usr/bin/sbin-thing\ntest -L /usr/sbin\n'
just build sbin > out 2>&1
yes sbin just test sbin
add sysext.badrpm
mkdir -p $e/badrpm/rpms
head -c 20000 /dev/urandom > $e/badrpm/rpms/x.rpm
no refuse-damaged-rpm rror just build badrpm
packages other-lib pam_radius
just build other-lib > out 2>&1
yes packages-old-paths grep -q '^/usr/lib64/security/' output/other-lib-"$arch"/files.txt
yes packages-left grep '^/etc/pam_radius' out
packages suid cronie
just build suid > out 2>&1
yes no-setuid grep 'no longer setuid.*crontab' out
just show suid > out 2>&1
yes no-setuid-inside test -z "$(grep '^-..[sS]' out)"
yes no-setuid-shown grep '^setuid: *none$' out
# A setuid program that extendah.toml names, & one beside it that it doesn't
packages named-suid sudo-rs
echo 'setuid = ["/usr/bin/sudo-rs"]' >> extendah.toml
file named-suid/test 'echo "nobody ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers\ntest "$(runuser -u nobody -- sudo-rs -n id -u)" = 0\n'
just build named-suid > out 2>&1
yes setuid-others grep 'no longer setuid.*/usr/bin/su-rs$' out
just show named-suid > out 2>&1
yes setuid-shown grep '^setuid: */usr/bin/sudo-rs$' out
yes setuid-kept test "$(grep -c '^-..[sS]' out)" = 1
yes setuid-works just test named-suid
file t/usr/bin/t
no setuid-missing 'holds no such file' with '[sysext.t]\nsetuid = ["/usr/bin/x"]' '' just build t
no setuid-not "isn't setuid" with '[sysext.t]\nsetuid = ["/usr/bin/t"]' '' just build t
ln -s t $e/t/usr/bin/link
no setuid-link 'holds no such file' with '[sysext.t]\nsetuid = ["/usr/bin/link"]' '' just build t
# its program is setuid for the user uucp: in an image, where every file is root's, it would become root's
no setuid-not-roots '-r-sr-sr-x, owner [1-9]' with '[sysext.t]\npackages = ["cu"]\nsetuid = ["/usr/bin/cu"]' '' just build t
add sysext.based 'base = "localhost/its-own"'
yes base-of-its-own grep -q "base='localhost/its-own'" <(just _config based)
yes base-from-ci grep -q "base='x'" <(EXTENDAH_BASE=x just _config based)
# one Containerfile, folder & test for several, by links
add confext.linked
file common/Containerfile 'FROM scratch\nCOPY extensions/common/etc /etc\n'
file common/etc/shared.conf 'shared\n'
file common/etc/both.conf 'shared\n'
file common/test 'grep -qx shared /etc/shared.conf\ngrep -qx own /etc/both.conf\n'
file linked/etc/both.conf 'own\n'
ln -s ../common/Containerfile ../common/test $e/linked/
just build linked > out 2>&1
yes linked just test linked
mv $e/common $e/moved
no linked-to-nothing 'a link to nothing' just build linked
mv $e/moved $e/common
# a patch to what the Containerfile brings
file patched/there 'one\ntwo\n'
file patched/Containerfile 'FROM scratch\nCOPY extensions/patched/there /usr/share/there\n'
file patched/patches/two.patch 'Why it is there\n--- a/usr/share/there\n+++ b/usr/share/there\n@@ -1,2 +1,2 @@\n one\n-two\n+2\n'
file patched/test 'test "$(xargs < /usr/share/there)" = "one 2"\n'
add sysext.patched
just build patched > out 2>&1
yes patch just test patched
file patched/there 'one\n2\n'
no patch-is-in-it-now "two.patch doesn't fit" just build patched
file patched/there 'another\ntwo\n'
no patch-does-not-fit "two.patch doesn't fit" just build patched
mv $e/patched/patches $e/moved
ln -s ../moved $e/patched/patches
no patch-linked 'a link to outside' just build patched
rm $e/patched/patches
mv $e/moved $e/patched/patches
file named/Containerfile 'FROM quay.io/fedora/fedora:45 AS b\nARG NAME VERSION\nRUN mkdir -p /t/etc && echo "$NAME $VERSION" > /t/etc/named\nFROM scratch\nCOPY --from=b /t /\n'
file named/test 'grep -qx "named 1.2" /etc/named\n'
add confext.named 'version = "1.2"'
just build named > out 2>&1
yes name-and-version just test named
packages lib hiredis
just build lib > out 2>&1
yes library-labels just test lib
! just each show > out 2>&1
yes each grep '== show thing' out
yes each-failed grep '^failed: show empty' out
! just each show test > out 2>&1
yes each-several grep '== test thing' out
yes each-stops test -z "$(grep '== test empty' out)"
mkdir two && (
    cd two && cp ../extendah.just ../justfile . && add confext.good && add confext.last && file good/etc/good && file last/etc/last && file last/test false
    ! just each build test > out 2>&1
    yes each-failed-is-gone test ! -e "output/last-$arch"
    yes each-others-stay test -e "output/good-$arch"
    ! just each publish > out 2>&1
    yes each-publish-keeps test -e "output/good-$arch"; exit $failed
) || failed=1

# To a registry of our own: both architectures at once, & twice
podman run -d --name extendah-registry -p 127.0.0.1:5056:5000 docker.io/library/registry:2 > out 2>&1
sleep 3
sed -i '1i registry = "localhost:5056/t"' extendah.toml
just build thing > out 2>&1
just build thing $other >> out 2>&1
no publish-untested "hasn't passed its test" just publish thing
just test thing > out 2>&1
echo false >> $e/thing/test
! just test thing > out 2>&1
no publish-failed "hasn't passed its test" just publish thing
sed -i '$d' $e/thing/test
just test thing > out 2>&1
just sign thing >> out 2>&1 # signing changes the image, but it is still the one that passed
(
    just publish thing > p1 2>&1 &
    just publish thing $other > p2 2>&1 || true # the checks below tell
    wait
)
cat p1 p2 > out
there() { skopeo inspect --tls-verify=false --raw "docker://localhost:5056/t/thing:latest-$1" | jq -r '.layers[0].digest' | cut -d: -f2; }
yes publish test "$(there "$arch")" = "$(sum "$image")"
yes publish-other test "$(there $other)" = "$(sum output/thing-$other/*.raw)"
yes publish-other-says grep "for $other untested" p2
# As the OCI specification has it, & as another tool reads it
manifest=$(skopeo inspect --tls-verify=false --raw "docker://localhost:5056/t/thing:latest-$arch")
yes oci-manifest jq -e '.schemaVersion == 2 and .artifactType == "application/vnd.efi.img" and .config == {mediaType: "application/vnd.oci.empty.v1+json", digest: "sha256:44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a", size: 2, data: "e30="} and (.layers | length) == 1' <<< "$manifest"
yes oci-pull podman artifact pull -q --tls-verify=false "localhost:5056/t/thing:latest-$arch"
mkdir got && podman artifact extract "localhost:5056/t/thing:latest-$arch" got > out 2>&1
yes oci-extract cmp "got/${image##*/}" "$image"
podman artifact rm "localhost:5056/t/thing:latest-$arch" > out 2>&1 || true
just build thing any > out 2>&1
no publish-any-untested 'just test thing any' just publish thing any
just test thing any > out 2>&1
yes publish-any just publish thing any
yes publish-any-is-there test "$(there any)" = "$(sum output/thing-any/*.raw)"
just publish thing > out 2>&1
yes publish-again grep 'this image already' out
# the same image, with its signature taken away
digest=sha256-$(skopeo inspect --tls-verify=false --raw "docker://localhost:5056/t/thing:latest-$arch" | sha256sum | cut -d' ' -f1)
skopeo copy -q --src-tls-verify=false --dest-tls-verify=false "docker://localhost:5056/t/thing:latest-$other" "docker://localhost:5056/t/thing:$digest.sig" > out 2>&1
just publish thing > out 2>&1
yes publish-unsigned grep '^published' out

# For the one kernel of its base. root has images of its own, for `just test`. (`cat`, as run0 can't write to `out` itself)
level=9.1-7.fc45.x86_64 base=localhost/extendah-test-base
for k in $level next; do
    for p in podman "$sudo podman"; do
        printf 'FROM quay.io/fedora/fedora-bootc:45\nRUN echo SYSEXT_LEVEL=%s >> /usr/lib/os-release\n' "$k" | $p build -q -t "$base:$k" - 2>&1 | cat > out
    done
done
add sysext.driver 'os = "fedora 45"' 'kernel = true'
file driver/usr/lib/modules/$level/extra/x.ko
file driver/test "test -e /usr/lib/modules/$level/extra/x.ko\n"
no kernel-unknown 'as SYSEXT_LEVEL' just build driver
no kernel-other-architecture "build this on $other" just build driver $other
export EXTENDAH_BASE=$base:$level
yes kernel just build driver
yes kernel-test just test driver
just show driver > out 2>&1
yes kernel-name grep "/extension-release.driver-$level\$" out
yes kernel-level grep "SYSEXT_LEVEL=$level\$" out
just publish driver > out 2>&1
yes kernel-tag skopeo inspect --tls-verify=false --raw docker://localhost:5056/t/driver:$level
no kernel-other "it doesn't merge" env EXTENDAH_BASE=$base:next just test driver
add sysext.anydriver 'kernel = true'
file anydriver/usr/x
no kernel-any-os 'what is for one kernel' just build anydriver
for p in podman "$sudo podman"; do $p rmi -f $base:$level $base:next 2>&1 | cat > out; done
exit $failed

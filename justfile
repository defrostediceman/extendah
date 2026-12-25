import 'extendah.just'

# What there is to run
_default:
    @just --list --unsorted

# Test extendah itself. It asks for root, as `test` does
[group('extendah itself')]
check:
    @bash tests/run.sh

# Lint extendah: its tests, each recipe, & the shell that each runs in a container (with set -e, so cd may fail)
[group('extendah itself')]
[script]
lint:
    t=$(mktemp -d -p /var/tmp) && trap 'rm -rf -- "${t:?}"' EXIT
    cp tests/run.sh "$t/tests"
    for r in "new x" "build x" "test x" "publish x" "show x" keygen "sign x" "each x" "_packages b p o" "_pack x any s o" "_config x"; do
        just --dry-run $r > "$t/${r%% *}" 2>&1
        awk "/<< 'EOF'/{f=1; next} /^EOF\$/{f=0} f" "$t/${r%% *}" > "$t/${r%% *}-inside"
    done
    rm "$t/new-inside" # that is TOML
    find "$t" -empty -delete
    podman run --rm --security-opt label=disable -v "$t:/t:ro" -w /t docker.io/koalaman/shellcheck:v0.11.0 -s bash -S warning -e SC2154,SC2164,SC2046,SC2086,SC1090,SC2050,SC2194,SC2157,SC2043 $(ls "$t")
    echo "nothing to complain about"

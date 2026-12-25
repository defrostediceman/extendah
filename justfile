import 'extendah.just'

# Run a command in the image of lint/Containerfile, with this folder mounted & no network
linter := 'podman run --rm --network=none --security-opt label=disable -v "$PWD:/src" -w /src localhost/extendah-lint'

# What there is to run
_default:
    @just --list --unsorted

# Everything a pull request must pass: 10 to 20 minutes, & it needs root, as `test` does
[group('extendah itself')]
check: lint (each "build" "test") test-extendah

# Find mistakes in every script, the recipes, the workflow & the links between pages: takes seconds
[group('extendah itself')]
lint: _linter
    @{{ linter }} bash -c 'shellcheck $(shfmt -f .) && shellcheck -s bash extensions/*/test'
    @{{ linter }} just _lint-recipes
    @{{ linter }} bash -c 'shfmt -d . && just --fmt --check > /dev/null && just -f extendah.just --fmt --check > /dev/null' || { echo "To fix the format: just fmt" >&2; exit 1; }
    @{{ linter }} actionlint .github/workflows/*
    @{{ linter }} lychee -q --offline --include-fragments README.md docs
    @echo "lint: ok"

# Put every script, this file & extendah.just in the one format
[group('extendah itself')]
fmt: _linter
    @{{ linter }} bash -c 'shfmt -w . && just --fmt && just -f extendah.just --fmt'

# Run `just lint` before every commit, from now on
[group('extendah itself')]
hooks:
    git config core.hooksPath .githooks

# Test extendah, with a registry of its own: every check in tests/run.sh. One run at a time on a computer
[group('extendah itself')]
test-extendah:
    @bash tests/run.sh

# From what is here, in a second, as a registry is asked about each image otherwise, & may refuse. Else with what is missing
_linter:
    @podman build -q --pull=never -t localhost/extendah-lint lint > /dev/null 2>&1 || podman build -q -t localhost/extendah-lint lint > /dev/null

# In the linter: the shell of each recipe, as just fills it in, & the part of it that runs in a container. Add new recipes here
[script]
_lint-recipes:
    mkdir /tmp/recipes
    for r in "new x" "build x" "test x" "publish x" "show x" keygen "sign x" "each x" "_packages b p o" "_pack x any s o" "_config x"; do
        f=/tmp/recipes/${r%% *}
        just --dry-run $r > "$f" 2>&1 || { cat "$f"; exit 1; }
        [[ $r != new* ]] || continue # what is inside that one is TOML
        awk "/<< 'EOF'/{f=1; next} /^EOF\$/{f=0} f" "$f" > "$f-inside"
    done
    cd /tmp/recipes
    # These are no mistakes here: settings come from `eval` (2154), a failed cd stops the shell (2164), & just has filled in
    # values, so some comparisons & loops look constant (2050, 2194, 2043)
    shellcheck -s bash -S warning -e SC2154,SC2164,SC2050,SC2194,SC2043 $(find . -type f ! -empty)

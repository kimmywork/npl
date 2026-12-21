#!/bin/sh
set -eu

npl_home=${NPL_HOME:-${HOME:-}/.npl}
repository=${NPLUP_REPOSITORY:-https://github.com/kimmywork/npl.git}
nplup_url=${NPLUP_URL:-https://raw.githubusercontent.com/kimmywork/npl/master/tools/nplup}

if [ -z "${HOME:-}" ] && [ -z "${NPL_HOME:-}" ]; then
    printf '%s\n' 'install.sh: set NPL_HOME when HOME is unavailable' >&2
    exit 2
fi

for command in curl cmake git; do
    if ! command -v "$command" >/dev/null 2>&1; then
        printf 'install.sh: required command not found: %s\n' "$command" >&2
        exit 2
    fi
done

mkdir -p "$npl_home/bin"
temporary=$(mktemp "${TMPDIR:-/tmp}/nplup.XXXXXX")
cleanup() {
    rm -f "$temporary"
}
trap cleanup EXIT HUP INT TERM

curl --fail --location --silent --show-error "$nplup_url" -o "$temporary"
chmod 755 "$temporary"
install_path="$npl_home/bin/nplup"
mv "$temporary" "$install_path"
trap - EXIT HUP INT TERM

NPL_HOME="$npl_home" NPLUP_REPOSITORY="$repository" \
    cmake -P "$install_path" init

printf '%s\n' "nplup installed at $install_path"

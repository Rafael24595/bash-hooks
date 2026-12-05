#!/bin/bash

_VERSION="2.0.0"
_PACKAGE="utils-node"
_DETAILS="Contains some utils to manage Node contexts."

# Import color codes from colors.sh
# shellcheck disable=SC1091
source ./scripts/colors.sh

ensure_node_installed() {
    if ! command -v node &> /dev/null; then
        echo -e "${RED}\nNode is not installed or not found in your system's PATH. Please install Node to proceed.${RESET}"
        exit 1
    fi
}

ensure_node_project() {
    local PACKAGES
    local PACKAGE

    PACKAGES="$1"
    if [[ "$PACKAGES" == "" ]]; then
        PACKAGES="."
    fi

    while IFS= read -r PACKAGE; do
        if [[ ! -f "${PACKAGE}/package.json" ]]; then
            echo -e "${YELLOW}\nNot a Node project: package.json not found in ${PACKAGE}.${RESET}"
            exit 1
        fi
    done <<< "$PACKAGES"
}

ensure_ecmascript_staged() {
    local PACKAGES
    local FILTERED

    PACKAGES="$1"
    if [[ "$PACKAGES" == "" ]]; then
        PACKAGES="."
    fi

    shift

    FILTERED=$(staged_node_packages "$PACKAGES" "$@") || exit $?

    if [[ -z "$FILTERED" ]]; then
        echo -e "${YELLOW}\nNo ECMAScript types files are staged in any of the specified modules.${RESET}"
        exit 1
    fi
}

discover_node_packages() {
    local FILE
    local DIR

    while IFS= read -r -d '' FILE; do
        DIR=$(dirname "$FILE")
        if [[ "/$DIR/" == */node_modules/* ]]; then
            continue
        fi
        printf '%s\n' "$DIR"
    done < <(git ls-files -z -- ':(glob)**/package.json') | awk '!seen[$0]++'
}

discover_staged_node_packages() {
    staged_node_packages "$(discover_node_packages)" "$@"
}

ecmascript_pathspecs() {
    local FLAG
    local PATHSPECS=()

    for FLAG in "$@"; do
        case "$FLAG" in
            --js)
                PATHSPECS+=("*.js" "*.mjs" "*.cjs" "*.jsx")
                ;;
            --ts)
                PATHSPECS+=("*.ts" "*.mts" "*.cts" "*.tsx")
                ;;
            *)
                echo -e "${RED}\nError: unknown option: $FLAG${RESET}" >&2
                return 2
                ;;
        esac
    done

    if (( ${#PATHSPECS[@]} == 0 )); then
        echo -e "${RED}\nError: no file type specified (use --js, --ts, or both).${RESET}" >&2
        return 2
    fi

    printf '%s\n' "${PATHSPECS[@]}"
}

staged_files_by_package() {
    local PACKAGES
    local FILTER=$2

    local FILE
    local PACKAGE

    PACKAGES=$(printf '%s\n' "$1" | sed -e 's|^\./||' -e 's|/*$||' -e 's|^$|.|')

    PACKAGES=$(printf '%s\n' "$PACKAGES" |
        awk '{ print ($0 == "." ? 0 : length($0)) "\t" $0 }' |
        sort -rn |
        cut -f2- |
        uniq)

    shift 2

    while IFS= read -r -d '' FILE; do
        while IFS= read -r PACKAGE; do
            if [[ "$PACKAGE" == "." ]] || [[ "$FILE" == "$PACKAGE/"* ]]; then
                printf '%s\t%s\n' "$PACKAGE" "$FILE"
                break
            fi
        done <<< "$PACKAGES"
    done < <(git diff --cached --name-only -z --diff-filter="$FILTER" -- "$@")
}

staged_node_packages() {
    local PACKAGES=$1
    local PATHSPECS
    local TYPES=()

    local MANIFESTS=(
        ':(glob)**/package.json'
        ':(glob)**/package-lock.json'
        ':(glob)**/npm-shrinkwrap.json'
        ':(glob)**/yarn.lock'
        ':(glob)**/pnpm-lock.yaml'
        ':(glob)**/bun.lock'
        ':(glob)**/bun.lockb'
    )

    shift

    PATHSPECS=$(ecmascript_pathspecs "$@") || return $?
    mapfile -t TYPES <<< "$PATHSPECS"

    staged_files_by_package "$PACKAGES" ACMRD "${TYPES[@]}" "${MANIFESTS[@]}" | cut -f1 | sort -u
}

staged_node_files() {
    local PACKAGES=$1
    local PATHSPECS
    local TYPES=()

    shift

    PATHSPECS=$(ecmascript_pathspecs "$@") || return $?
    mapfile -t TYPES <<< "$PATHSPECS"

    staged_files_by_package "$PACKAGES" ACMR "${TYPES[@]}"
}

resolve_node_packages() {
    local DISCOVER=$1
    local DECLARED=("${@:2}")

    local PACKAGES
    local PACKAGE

    if [[ "$DISCOVER" == true ]]; then
        if (( ${#DECLARED[@]} > 0 )); then
            echo -e "${RED}\nError: --discover cannot be used with --module${RESET}" >&2
            return 2
        fi

        PACKAGES=$(discover_node_packages)
        if [[ -z "$PACKAGES" ]]; then
            echo -e "${YELLOW}\nNo Node packages found.${RESET}" >&2
            return 1
        fi

        printf '%s\n' "$PACKAGES"
        return 0
    fi

    if (( ${#DECLARED[@]} == 0 )); then
        printf '.\n'
        return 0
    fi

    for PACKAGE in "${DECLARED[@]}"; do
        case "$PACKAGE" in
            "" | /* | [A-Za-z]:* | *\\* | .. | ../* | */.. | */../*)
                printf "${RED}\nError: invalid module path '%s': use a path inside the repository, with '/'${RESET}\n" "$PACKAGE" >&2
                return 2
                ;;
        esac
    done

    printf '%s\n' "${DECLARED[@]}" | sed -e 's|^\./||' -e 's|/*$||' -e 's|^$|.|' | awk '!seen[$0]++'
}

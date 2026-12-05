#!/bin/bash

_VERSION="1.1.0"
_PACKAGE="check-node-context"
_DETAILS="Executes functions to validate whether the current project is a valid Node project."

# Import color codes from colors.sh
# shellcheck disable=SC1091
source ./scripts/colors.sh
# Import Node utils.
# shellcheck disable=SC1091
source ./node/sh/utils-node.sh

INSTALL=false
PROJECT=false
STAGED=()

DISCOVER=false
DECLARED=()

for FLAG in "$@"; do
    case "$FLAG" in
        --install | --i)
            INSTALL=true
            ;;
        --project | --p)
            PROJECT=true
            ;;
        --js-staged | --js)
            STAGED+=("--js")
            ;;
        --ts-staged | --ts)
            STAGED+=("--ts")
            ;;
        --discover | --d)
            DISCOVER=true
            ;;
        --module=* | --m=*)
            IFS=',' read -r -a PARTS <<< "${FLAG#*=}"
            DECLARED+=("${PARTS[@]}")
            ;;
        *)
            echo -e "${RED}\nError: unknown option: $FLAG${RESET}"
            exit 2
            ;;
    esac
done

if [[ "$INSTALL" != true ]] && [[ "$PROJECT" != true ]] && (( ${#STAGED[@]} == 0 )); then
    INSTALL=true
    PROJECT=true
    STAGED=("--js" "--ts")
fi

echo -e "\nChecking Node context..."

if [[ "$DISCOVER" == true ]]; then
    echo -e "\nDiscovering Node packages..."
fi

PACKAGES=$(resolve_node_packages "$DISCOVER" "${DECLARED[@]}") || exit $?

if [[ "$INSTALL" == true ]]; then
    echo -e "\nVerifying if Node is installed..."
    ensure_node_installed && echo -e "${GREEN}\nNode is installed.${RESET}"
fi

if [[ "$PROJECT" == true ]]; then
    echo -e "\nVerifying if this is a Node project..."
    ensure_node_project "$PACKAGES" && echo -e "${GREEN}\nNode project verified.${RESET}"
fi

if [[ ${#STAGED[@]} -gt 0 ]]; then
    echo -e "\nChecking for staged ECMAScript ${STAGED[*]} files..."
    ensure_ecmascript_staged "$PACKAGES" "${STAGED[@]}" && echo -e "${GREEN}\nStaged ECMAScript ${STAGED[*]} files found.${RESET}"
fi

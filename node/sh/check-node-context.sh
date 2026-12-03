#!/bin/bash

_VERSION="1.0.2"
_PACKAGE="check-node-context"
_DETAILS="Executes functions to validate whether the current project is a valid Node project."

# Import color codes from colors.sh
# shellcheck disable=SC1091
source ./scripts/colors.sh
# Import Node utils.
# shellcheck disable=SC1091
source ./node/sh/utils-node.sh

PROJECT=false
STAGED=()
INSTALL=false

if [ "$#" -eq 0 ]; then
    PROJECT=true
    STAGED=("--js" "--ts")
    INSTALL=true
fi

for FLAG in "$@"; do
    case "$FLAG" in
        --project | --p)
            PROJECT=true
            ;;
        --js-staged | --js)
            STAGED+=("--js")
            ;;
        --ts-staged | --ts)
            STAGED+=("--ts")
            ;;
        --install | --i)
            INSTALL=true
            ;;
        *)
            echo -e "${RED}\nError: unknown option: $FLAG${RESET}"
            exit 2
            ;;
    esac
done

echo -e "\nChecking Node context..."

if [[ "$PROJECT" == true ]]; then
    echo -e "\nVerifying if this is a Node project..."
    ensure_node_project "." && echo -e "${GREEN}\nNode project verified.${RESET}"
fi

if [[ ${#STAGED[@]} -gt 0 ]]; then
    echo -e "\nChecking for staged ECMAScript ${STAGED[*]} files..."
    ensure_ecmascript_staged "." "${STAGED[@]}" && echo -e "${GREEN}\nStaged ECMAScript ${STAGED[*]} files found.${RESET}"
fi

if [[ "$INSTALL" == true ]]; then
    echo -e "\nVerifying if Node is installed..."
    ensure_node_installed && echo -e "${GREEN}\nNode is installed.${RESET}"
fi
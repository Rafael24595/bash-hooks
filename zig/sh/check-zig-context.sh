#!/bin/bash

_VERSION="1.0.2"
_PACKAGE="check-zig-context"
_DETAILS="Executes functions to validate whether the current project is a valid Zig project."

# Import color codes from colors.sh
# shellcheck disable=SC1091
source ./scripts/colors.sh
# Import Go utils.
# shellcheck disable=SC1091
source ./zig/sh/utils-zig.sh

PROJECT=false
STAGED=false
INSTALL=false

if [[ "$#" -eq 0 ]]; then
    PROJECT=true
    STAGED=true
    INSTALL=true
fi

for FLAG in "$@"; do
    case "$FLAG" in
        --project | --p)
            PROJECT=true
            ;;
        --staged | --s)
            STAGED=true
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

echo -e "\nChecking Zig context..."

if [[ "$PROJECT" == true ]]; then
    echo -e "\nVerifying if this is a Zig project..."
    ensure_zig_project && echo -e "${GREEN}\nZig project verified.${RESET}"
fi

if [[ "$STAGED" == true ]]; then
    echo -e "\nChecking for staged Zig files..."
    ensure_zig_staged && echo -e "${GREEN}\nStaged Zig files found.${RESET}"
fi

if [[ "$INSTALL" == true ]]; then
    echo -e "\nVerifying if Zig is installed..."
    ensure_zig_installed && echo -e "${GREEN}\nZig is installed.${RESET}"
fi

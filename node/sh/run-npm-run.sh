#!/bin/bash

_VERSION="1.2.0"
_PACKAGE="run-npm-run"
_DETAILS="Runs an npm script in one or more Node packages."

# Import color codes from colors.sh
# shellcheck disable=SC1091
source ./scripts/colors.sh
# Import utility functions from utils.sh
# shellcheck disable=SC1091
source ./scripts/utils.sh
# Import utility functions from string.sh
# shellcheck disable=SC1091
source ./tools/sh/string.sh
# Import utility functions from utils-node.sh
# shellcheck disable=SC1091
source ./node/sh/utils-node.sh

# a prefix to format the packages output
INDENT=" "

VERBOSE=false
DECLARED=()

SCRIPT=""
SCRIPT_ARGS=()

while (( $# > 0 )); do
    case "$1" in
        --verbose | --v)
            VERBOSE=true
            ;;
        --module=* | --m=*)
            IFS=',' read -r -a PARTS <<< "${1#*=}"
            DECLARED+=("${PARTS[@]}")
            ;;
        -*)
            echo -e "${RED}\nError: unknown option: $1${RESET}"
            exit 2
            ;;
        *)
            SCRIPT=$1
            shift

            SCRIPT_ARGS=("$@")
            break
            ;;
    esac
    shift
done

if [[ -z "$SCRIPT" ]]; then
    echo -e "${RED}\nError: no npm script given (for example: run-npm-run.sh test)${RESET}"
    exit 2
fi

if ! command -v npm &> /dev/null; then
    echo -e "${RED}\nnpm could not be found. Please install npm to proceed.${RESET}"
    exit 1
fi

echo -e "${BOLD}\nRunning npm script '${SCRIPT}'...\n${RESET}"

PACKAGES=$(resolve_node_packages false "${DECLARED[@]}") || exit $?

PACKAGE_LIST=()
while IFS= read -r PACKAGE; do
    PACKAGE_LIST+=("$PACKAGE")
done <<< "$PACKAGES"

PACKAGE_LABELS=()
for PACKAGE in "${PACKAGE_LIST[@]}"; do
    PACKAGE_LABELS+=("$(module_label "$PACKAGE")")
done

JOINED_PACKAGES=$(join_by ", " "${PACKAGE_LABELS[@]}")
echo -e "  ${GREEN}✓ Packages (${#PACKAGE_LIST[@]}): ${YELLOW}${JOINED_PACKAGES}${RESET}"

if (( ${#SCRIPT_ARGS[@]} > 0 )); then
    echo -e "  ${GREEN}✓ Script arguments: ${YELLOW}${SCRIPT_ARGS[*]}${RESET}"
fi

RESULT_PACKAGE=()
RESULT_STATUS=()
RESULT_DETAIL=()

record_result() {
    RESULT_PACKAGE+=("$1")
    RESULT_STATUS+=("$2")
    RESULT_DETAIL+=("$3")
}

has_script() {
    local PACKAGE=$1

    local VALUE
    if ! VALUE=$(cd "$PACKAGE" && npm pkg get "scripts[$SCRIPT]" 2> /dev/null); then
        return 1
    fi

    if [[ "$VALUE" == "{}" ]]; then
        return 1
    fi
}

run_package() {
    local PACKAGE=$1
    local POSITION=$2

    local OUTPUT
    local EXIT_CODE

    echo -e "\n${BOLD}Package ${POSITION} - Running${RESET}\n"
    echo -e "${INDENT}- Package: ${YELLOW}$(module_label "$PACKAGE")${RESET}"

    if [[ ! -f "$PACKAGE/package.json" ]]; then
        echo -e "\n${INDENT}${RED}package.json not found.${RESET}"
        record_result "$PACKAGE" missing-package "package.json not found in $(module_label "$PACKAGE")."
        return
    fi

    if ! has_script "$PACKAGE"; then
        echo -e "\n${INDENT}${RED}No '${SCRIPT}' script.${RESET}"
        record_result "$PACKAGE" missing-script "The package does not define a '${SCRIPT}' script."
        return
    fi

    echo ""

    OUTPUT=$(cd "$PACKAGE" && npm run "$SCRIPT" -- "${SCRIPT_ARGS[@]}" 2>&1)
    EXIT_CODE=$?

    if [[ "$VERBOSE" == true ]] || [[ "$EXIT_CODE" -ne 0 ]]; then
        indent "$INDENT" "$OUTPUT"
    fi

    if [[ "$EXIT_CODE" -ne 0 ]]; then
        record_result "$PACKAGE" failed "$(tail -n 15 <<< "$OUTPUT")"
        return
    fi

    record_result "$PACKAGE" passed ""
}

print_summary() {
    local FAILED=0

    local I
    local TEXT
    local COLOR

    local PACKAGE_WIDTH

    local -a LABELS=()

    for I in "${!RESULT_PACKAGE[@]}"; do
        LABELS+=("$(module_label "${RESULT_PACKAGE[I]}")")
    done

    PACKAGE_WIDTH=$(longest_length 7 "${LABELS[@]}")

    echo -e "\n${BOLD}Summary:${RESET}\n"

    printf "  %-${PACKAGE_WIDTH}s  %s\n" Package Result

    for I in "${!LABELS[@]}"; do
        case "${RESULT_STATUS[I]}" in
            passed)
                COLOR=$GREEN
                TEXT="✓ passed"
                ;;
            failed)
                COLOR=$RED
                TEXT="✗ '${SCRIPT}' failed"
                ;;
            missing-script)
                COLOR=$RED
                TEXT="✗ no '${SCRIPT}' script"
                ;;
            missing-package)
                COLOR=$RED
                TEXT="✗ no package.json"
                ;;
        esac

        case "${RESULT_STATUS[I]}" in
            passed)
                RAN=$((RAN + 1))
                ;;
            failed)
                RAN=$((RAN + 1))
                FAILED=$((FAILED + 1))
                ;;
            missing-script | missing-package)
                FAILED=$((FAILED + 1))
                ;;
        esac

        printf "  %-${PACKAGE_WIDTH}s  ${COLOR}%s${RESET}\n" "${LABELS[I]}" "$TEXT"
    done

    if (( FAILED == 0 )); then
        echo -e "\n${GREEN}'${SCRIPT}' passed in ${#LABELS[@]} package(s). Ready to commit.${RESET}"
        return 0
    fi

    echo -e "\n${RED}${BOLD}Failures:${RESET}"

    for I in "${!LABELS[@]}"; do
        case "${RESULT_STATUS[I]}" in
            passed)
                continue
                ;;
        esac

        echo -e "\n  ${BOLD}${LABELS[I]}${RESET}:\n"
        indent "    " "${RESULT_DETAIL[I]}"
    done

    echo -e "\n${RED}${FAILED} of ${#LABELS[@]} package(s) failed. Please fix them before committing.${RESET}"

    return 1
}

TOTAL_PACKAGES=${#PACKAGE_LIST[@]}
PACKAGE_INDEX=0

for PACKAGE in "${PACKAGE_LIST[@]}"; do
    PACKAGE_INDEX=$((PACKAGE_INDEX + 1))
    run_package "$PACKAGE" "${PACKAGE_INDEX}/${TOTAL_PACKAGES}"
done

print_summary

exit $?

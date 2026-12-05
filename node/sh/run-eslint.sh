#!/bin/bash

_VERSION="1.3.0"
_PACKAGE="run-eslint"
_DETAILS="Runs ESLint on the staged JavaScript and TypeScript files of one or more Node packages."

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

ROOT_DIR=$(pwd)

VERBOSE=false
DISCOVER=false
DECLARED=()

STRICT=false
MAX_WARNINGS=false

for FLAG in "$@"; do
    case "$FLAG" in
        --verbose | --v)
            VERBOSE=true
            ;;
        --discover | --d)
            DISCOVER=true
            ;;
        --module=* | --m=*)
            IFS=',' read -r -a PARTS <<< "${FLAG#*=}"
            DECLARED+=("${PARTS[@]}")
            ;;
        --strict | --s | --force-all | --fa)
            STRICT=true
            ;;
        --max-warnings)
            MAX_WARNINGS=true
            ;;
        *)
            echo -e "${RED}\nError: unknown option: $FLAG${RESET}"
            exit 2
            ;;
    esac
done

if ! command -v npx &> /dev/null; then
    echo -e "${RED}\nnpx could not be found. Please install npm to proceed.${RESET}"
    exit 1
fi

ESLINT_ARGS=()
if [[ "$MAX_WARNINGS" == true ]]; then
    ESLINT_ARGS+=("--max-warnings=0")
fi

echo -e "${BOLD}\nRunning the ESLint analysis tool...\n${RESET}"

PACKAGES=$(resolve_node_packages "$DISCOVER" "${DECLARED[@]}") || exit $?

PACKAGE_LIST=()
while IFS= read -r PACKAGE; do
    PACKAGE_LIST+=("$PACKAGE")
done <<< "$PACKAGES"

PACKAGE_LABELS=()
for PACKAGE in "${PACKAGE_LIST[@]}"; do
    PACKAGE_LABELS+=("$(module_label "$PACKAGE")")
done

JOINED_PACKAGES=$(join_by ", " "${PACKAGE_LABELS[@]}")
if [[ "$DISCOVER" == true ]]; then
    echo -e "  ${GREEN}✓ Discovered packages (${#PACKAGE_LIST[@]}): ${YELLOW}${JOINED_PACKAGES}${RESET}"
else
    echo -e "  ${GREEN}✓ Packages (${#PACKAGE_LIST[@]}): ${YELLOW}${JOINED_PACKAGES}${RESET}"
fi

if [[ "$STRICT" == true ]]; then
    echo -e "  ${GREEN}✓ All files will be checked.${RESET}"
else
    echo -e "  ${GREEN}✓ Staged files will be checked.${RESET}"
fi

if [[ "$MAX_WARNINGS" == true ]]; then
    echo -e "  ${GREEN}✓ Warnings fail the check.${RESET}"
fi

STAGED_FILES=""
if [[ "$STRICT" != true ]]; then
    STAGED_FILES=$(staged_node_files "$PACKAGES" --js --ts) || exit $?
fi

RESULT_PACKAGE=()
RESULT_STATUS=()
RESULT_DETAIL=()

record_result() {
    RESULT_PACKAGE+=("$1")
    RESULT_STATUS+=("$2")
    RESULT_DETAIL+=("$3")
}

package_files() {
    local PACKAGE=$1

    local OWNER
    local FILE

    while IFS=$'\t' read -r OWNER FILE; do
        if [[ "$OWNER" == "$PACKAGE" ]]; then
            printf '%s\n' "${FILE#"$PACKAGE/"}"
        fi
    done <<< "$STAGED_FILES"
}

has_eslint() {
    local PACKAGE=$1

    (cd "$PACKAGE" && npx --no -- eslint --version) &> /dev/null
}

lint_package() {
    local PACKAGE=$1
    local POSITION=$2

    local FILES=()
    local OUTPUT
    local EXIT_CODE

    echo -e "\n${BOLD}Package ${POSITION} - Linting${RESET}\n"
    echo -e "${INDENT}- Package: ${YELLOW}$(module_label "$PACKAGE")${RESET}"

    if [[ ! -f "$PACKAGE/package.json" ]]; then
        echo -e "\n${INDENT}${RED}package.json not found.${RESET}"
        record_result "$PACKAGE" missing-package "package.json not found in $(module_label "$PACKAGE")."
        return
    fi

    FILES=(".")
    if [[ "$STRICT" != true ]]; then
        mapfile -t FILES < <(package_files "$PACKAGE")

        if (( ${#FILES[@]} == 0 )); then
            echo -e "\n${INDENT}${YELLOW}No staged JavaScript or TypeScript files; skipping.${RESET}"
            record_result "$PACKAGE" skipped ""
            return
        fi

        echo -e "${INDENT}- Files: ${YELLOW}${#FILES[@]}${RESET}"
    fi

    if ! has_eslint "$PACKAGE"; then
        echo -e "\n${INDENT}${RED}ESLint is not installed.${RESET}"
        record_result "$PACKAGE" missing-eslint "ESLint is not installed in $(module_label "$PACKAGE") or its parent folders."
        return
    fi

    echo ""

    OUTPUT=$(cd "$PACKAGE" && npx --no -- eslint "${ESLINT_ARGS[@]}" "${FILES[@]}" 2>&1)
    EXIT_CODE=$?

    OUTPUT=${OUTPUT//"$ROOT_DIR/"/}

    if [[ "$VERBOSE" == true ]] || [[ -n "$OUTPUT" ]]; then
        indent "$INDENT" "$OUTPUT"
    fi

    case "$EXIT_CODE" in
        0)
            record_result "$PACKAGE" passed ""
            ;;
        1)
            record_result "$PACKAGE" failed "$(tail -n 15 <<< "$OUTPUT")"
            ;;
        *)
            record_result "$PACKAGE" error "$(tail -n 15 <<< "$OUTPUT")"
            ;;
    esac
}

print_summary() {
    local FAILED=0
    local LINTED=0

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
                LINTED=$((LINTED + 1))
                ;;
            skipped)
                COLOR=$YELLOW
                TEXT="- no staged files"
                ;;
            failed)
                COLOR=$RED
                TEXT="✗ lint errors"
                LINTED=$((LINTED + 1))
                FAILED=$((FAILED + 1))
                ;;
            error)
                COLOR=$RED
                TEXT="✗ ESLint error"
                FAILED=$((FAILED + 1))
                ;;
            missing-eslint)
                COLOR=$RED
                TEXT="✗ no ESLint"
                FAILED=$((FAILED + 1))
                ;;
            missing-package)
                COLOR=$RED
                TEXT="✗ no package.json"
                FAILED=$((FAILED + 1))
                ;;
        esac

        printf "  %-${PACKAGE_WIDTH}s  ${COLOR}%s${RESET}\n" "${LABELS[I]}" "$TEXT"
    done

    if (( FAILED == 0 )); then
        if (( LINTED == 0 )); then
            echo -e "\n${GREEN}No staged JavaScript or TypeScript files to lint.${RESET}"
        else
            echo -e "\n${GREEN}ESLint passed in ${LINTED} package(s). Ready to commit.${RESET}"
        fi
        return 0
    fi

    echo -e "\n${RED}${BOLD}Failures:${RESET}"

    for I in "${!LABELS[@]}"; do
        case "${RESULT_STATUS[I]}" in
            passed | skipped)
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
    lint_package "$PACKAGE" "${PACKAGE_INDEX}/${TOTAL_PACKAGES}"
done

print_summary

exit $?

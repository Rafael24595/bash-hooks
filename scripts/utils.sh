#!/bin/bash

# module_label prints how a module is shown to people: "(root)" for the repository root,
# its path otherwise.
module_label() {
    if [[ "$1" == "." ]]; then
        printf '(root)\n'
    else
        printf '%s\n' "$1"
    fi
}
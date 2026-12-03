#!/bin/bash
#
# Behaviour tests for the bash-hooks installer.
#
# Usage: test/bash-hooks.test.sh [path/to/bash-hooks]
#
# Every test runs in its own temporary directory with a private copy of the
# installer, so nothing in the repository (or the real installer) is touched.
# Requires the same tools as the installer itself (bash, yq v4).

set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Import assertions from assert.sh
# shellcheck disable=SC1091
source "$HERE/sources/assert.sh"
# Import runner from runner.sh
# shellcheck disable=SC1091
source "$HERE/sources/runner.sh"

resolve_sut() {
    local candidate=${1:-"$HERE/../bash-hooks"}

    if [[ ! -f "$candidate" ]]; then
        echo "Error: installer not found at '$candidate' (expected a file)." >&2
        echo "Usage: $(basename "$0") [path/to/bash-hooks]" >&2
        exit 2
    fi

    realpath "$candidate"
}

if ! SUT_SOURCE="$(resolve_sut "$@")"; then
    exit 2
fi

CURRENT_SCHEMA="$(sed -n 's/^SUPPORTED_SCHEMA=//p' "$SUT_SOURCE")"
if [[ ! "$CURRENT_SCHEMA" =~ ^[0-9]+$ ]]; then
    echo "Error: could not read SUPPORTED_SCHEMA from '$SUT_SOURCE'." >&2
    exit 2
fi

# Set by setup for every test.
SUT=""
STUBS=""

# Sandbox: a private copy of the installer, a stubs dir that shadows PATH,
# and an empty workspace as the working directory.
setup() {
    if ! mkdir -p bin stubs ws; then
        return 1
    fi

    if ! cp "$SUT_SOURCE" bin/bash-hooks; then
        return 1
    fi

    SUT="$TEST_TMP/bin/bash-hooks"
    STUBS="$TEST_TMP/stubs"

    if ! cd ws; then
        return 1
    fi
}

# -------- #
# FIXTURES #
# -------- #

run_sut() {
    run env PATH="$STUBS:$PATH" bash "$SUT" "$@"
}

# write_stub_script <path> <exit code>
write_stub_script() {
    local path=$1
    local code=$2

    mkdir -p "$(dirname "$path")"
    printf '#!/bin/bash\nexit %s\n' "$code" > "$path"
    chmod +x "$path"
}

# write_config <file> <id:path[:disabled]>...
write_config() {
    local file=$1
    shift

    {
        echo "hooks:"
        echo "  local:"
        echo "    scripts:"

        local entry
        local id
        local path
        local disabled

        for entry in "$@"; do
            IFS=':' read -r id path disabled <<< "$entry"

            echo "      - id: $id"
            echo "        path: $path"

            if [[ "$disabled" == "disabled" ]]; then
                echo "        disabled: true"
            fi
        done
    } > "$file"
}

# Workspace with one passing and one failing local script.
given_workspace_with_scripts() {
    write_stub_script scripts/ok.sh 0
    write_stub_script scripts/ko.sh 1
    write_config pre-commit-build.yml "ok-check:./scripts/ok.sh" "ko-check:./scripts/ko.sh"
}

given_existing_hook() {
    mkdir -p .git/hooks
    printf '#!/bin/bash\necho previous hook\n' > .git/hooks/pre-commit
    chmod +x .git/hooks/pre-commit
}

# Replaces curl with a stub that always fails (no network in tests).
given_offline() {
    printf '#!/bin/bash\nexit 22\n' > "$STUBS/curl"
    chmod +x "$STUBS/curl"
}

# Replaces curl with a stub that serves the given script for any URL.
given_remote_script() {
    local body=$1

    printf '#!/bin/bash\nprintf "%%s\\n" %q\n' "$body" > "$STUBS/curl"
    chmod +x "$STUBS/curl"
}

# Config with a single remote script (tools/sh/remote.sh).
# write_remote_config [args...]
write_remote_config() {
    {
        echo "hooks:"
        echo "  remote:"
        echo "    repos:"
        echo "      - id: remote-check"
        echo "        origin: https://github.com/Rafael24595/bash-hooks"
        echo "        tag: 0.0.0"
        echo "        target: tools/sh"
        echo "        name: remote.sh"

        if (( $# > 0 )); then
            echo "        args:"
            local arg
            for arg in "$@"; do
                echo "          - $arg"
            done
        fi
    } > pre-commit-build.yml
}

run_hook() {
    ./.git/hooks/pre-commit > /dev/null 2>&1
}

PREVIOUS_HOOK=$'#!/bin/bash\necho previous hook'

# ----- #
# BUILD #
# ----- #

test_build_generates_executable_hook() {
    write_stub_script scripts/ok.sh 0
    write_config pre-commit-build.yml "ok-check:./scripts/ok.sh"

    run_sut

    assert_status 0
    assert_file_exists .git/hooks/pre-commit
    assert_executable .git/hooks/pre-commit
    assert_file_contains .git/hooks/pre-commit "HOOK_OK_CHECK=true"
    assert_file_contains .git/hooks/pre-commit "./scripts/ok.sh"
}

test_build_accepts_yaml_extension() {
    write_stub_script scripts/ok.sh 0
    write_config pre-commit-build.yaml "ok-check:./scripts/ok.sh"

    run_sut

    assert_status 0
    assert_file_contains .git/hooks/pre-commit "HOOK_OK_CHECK=true"
}

test_build_uses_input_flag() {
    write_stub_script scripts/ok.sh 0
    write_config custom.yml "ok-check:./scripts/ok.sh"

    run_sut --input=custom.yml

    assert_status 0
    assert_file_contains .git/hooks/pre-commit "HOOK_OK_CHECK=true"
}

test_build_resolves_input_and_output_inside_workspace() {
    mkdir sub

    write_stub_script sub/scripts/ok.sh 0
    write_config sub/pre-commit-build.yml "ok-check:./scripts/ok.sh"

    run_sut --workspace=sub

    assert_status 0
    assert_file_contains sub/.git/hooks/pre-commit "HOOK_OK_CHECK=true"
    assert_file_missing .git/hooks/pre-commit
}

test_build_skips_disabled_scripts() {
    write_stub_script scripts/ok.sh 0
    write_stub_script scripts/ko.sh 1
    write_config pre-commit-build.yml "ok-check:./scripts/ok.sh" "ko-check:./scripts/ko.sh:disabled"

    run_sut

    assert_status 0
    assert_file_contains .git/hooks/pre-commit "HOOK_OK_CHECK=true"
    assert_file_not_contains .git/hooks/pre-commit "HOOK_KO_CHECK"
}

test_build_test_mode_does_not_touch_git_hook() {
    given_existing_hook
    write_stub_script scripts/ok.sh 0
    write_config pre-commit-build.yml "ok-check:./scripts/ok.sh"

    run_sut --test

    assert_status 0
    assert_file_equals .git/hooks/pre-commit "$PREVIOUS_HOOK"
    assert_file_contains .remote-scripts/.temp/.pre-commit "HOOK_OK_CHECK=true"
}

test_build_fails_without_input_file() {
    run_sut

    assert_status 1
    assert_contains "$STDERR" "No input file found" "stderr"
    assert_no_bash_error
}

test_build_fails_with_multiple_input_files() {
    write_config pre-commit-build.yml
    write_config pre-commit-build.yaml

    run_sut

    assert_status 1
    assert_contains "$STDERR" "Multiple input files found" "stderr"
    assert_no_bash_error
}

test_build_fails_with_invalid_yaml() {
    printf 'hooks: [\n' > pre-commit-build.yml

    run_sut

    assert_status 1
    assert_contains "$STDERR" "Invalid YAML format" "stderr"
}

test_build_fails_when_local_script_is_missing() {
    write_config pre-commit-build.yml "ghost:./scripts/ghost.sh"

    run_sut

    assert_status 1
    assert_contains "$STDERR" "does not exist" "stderr"
}

# Regression: a failed build must not wipe a working hook.
test_build_without_input_keeps_existing_hook() {
    given_existing_hook

    run_sut

    assert_status 1
    assert_file_equals .git/hooks/pre-commit "$PREVIOUS_HOOK"
}

test_build_with_invalid_yaml_keeps_existing_hook() {
    given_existing_hook
    printf 'hooks: [\n' > pre-commit-build.yml

    run_sut

    assert_status 1
    assert_file_equals .git/hooks/pre-commit "$PREVIOUS_HOOK"
}

test_build_failing_midway_keeps_existing_hook() {
    given_existing_hook
    write_stub_script scripts/ok.sh 0
    write_config pre-commit-build.yml "ok-check:./scripts/ok.sh" "ghost:./scripts/ghost.sh"

    run_sut

    assert_status 1
    assert_file_equals .git/hooks/pre-commit "$PREVIOUS_HOOK"
    assert_file_missing .git/hooks/pre-commit.tmp
}

test_successful_build_leaves_no_temporary_file() {
    write_stub_script scripts/ok.sh 0
    write_config pre-commit-build.yml "ok-check:./scripts/ok.sh"

    run_sut

    assert_status 0
    assert_file_missing .git/hooks/pre-commit.tmp
}

test_state_change_leaves_no_temporary_file() {
    given_workspace_with_scripts
    run_sut

    run_sut --disable

    assert_status 0
    assert_file_missing .git/hooks/pre-commit.tmp
}

# -------------- #
# GENERATED HOOK #
# -------------- #

test_generated_hook_passes_when_scripts_succeed() {
    write_stub_script scripts/ok.sh 0
    write_config pre-commit-build.yml "ok-check:./scripts/ok.sh"

    run_sut
    assert_status 0

    run_hook || fail "hook failed although every script succeeded"
}

test_generated_hook_fails_when_a_script_fails() {
    given_workspace_with_scripts

    run_sut
    assert_status 0

    if run_hook; then
        fail "hook succeeded although a script failed"
    fi
}

# -------------- #
# INLINE SCRIPTS #
# -------------- #

test_inline_script_runs() {
    cat > pre-commit-build.yml <<'EOF'
schema: 2

hooks:
  local:
    scripts:
      - id: inline-check
        inline: |
          touch inline-ran
EOF

    run_sut

    assert_status 0
    assert_file_contains .git/hooks/pre-commit "HOOK_INLINE_CHECK=true"

    run_hook || fail "hook failed although the inline script succeeded"

    assert_file_exists inline-ran
}

test_inline_script_runs_every_line() {
    cat > pre-commit-build.yml <<'EOF'
schema: 2

hooks:
  local:
    scripts:
      - id: inline-check
        inline: |
          touch first
          touch second
EOF

    run_sut
    assert_status 0

    run_hook || fail "hook failed although the inline script succeeded"

    assert_file_exists first
    assert_file_exists second
}

test_failing_inline_script_fails_hook() {
    cat > pre-commit-build.yml <<'EOF'
schema: 2

hooks:
  local:
    scripts:
      - id: inline-check
        inline: |
          false
EOF

    run_sut
    assert_status 0

    if run_hook; then
        fail "hook succeeded although the inline script failed"
    fi
}

test_inline_script_exit_only_ends_that_script() {
    mkdir -p scripts
    printf '#!/bin/bash\ntouch after-ran\n' > scripts/after.sh
    chmod +x scripts/after.sh

    cat > pre-commit-build.yml <<'EOF'
schema: 2

hooks:
  local:
    scripts:
      - id: inline-check
        inline: |
          exit 0
      - id: after-check
        path: ./scripts/after.sh
EOF

    run_sut
    assert_status 0

    run_hook || fail "hook failed"
    assert_file_exists after-ran
}

test_inline_script_is_written_verbatim() {
    cat > pre-commit-build.yml <<'EOF'
schema: 2

hooks:
  local:
    scripts:
      - id: inline-check
        inline: |
          printf '%s' 'a\tb' > out.txt
EOF

    run_sut
    assert_status 0

    run_hook || fail "hook failed although the inline script succeeded"
    assert_file_equals out.txt 'a\tb'
}

test_inline_script_receives_args_and_flags() {
    cat > pre-commit-build.yml <<'EOF'
schema: 2

hooks:
  local:
    scripts:
      - id: inline-check
        inline: |
          printf '%s\n' "$@" > args.txt
        args:
          - first
        flags:
          - staged
EOF

    run_sut
    assert_status 0

    run_hook || fail "hook failed although the inline script succeeded"
    assert_file_equals args.txt $'--staged\nfirst'
}

test_inline_script_in_block_mode() {
    cat > pre-commit-build.yml <<'EOF'
schema: 2

hooks:
  local:
    scripts:
      - id: inline-check
        inline: |
          touch inline-ran
EOF

    run_sut --block
    assert_status 0

    run_hook || fail "hook failed although the inline script succeeded"
    assert_file_exists inline-ran
}

test_inline_state_can_be_toggled() {
    cat > pre-commit-build.yml <<'EOF'
schema: 2

hooks:
  local:
    scripts:
      - id: inline-check
        inline: |
          false
EOF
    run_sut

    run_sut --disable=inline-check

    assert_status 0
    run_hook || fail "disabled inline script still runs"
}

test_script_without_path_or_inline_fails() {
    cat > pre-commit-build.yml <<'EOF'
schema: 2

hooks:
  local:
    scripts:
      - id: empty-check
EOF

    run_sut

    assert_status 1
    assert_contains "$STDERR" "must define 'path' or 'inline'" "stderr"
    assert_file_missing .git/hooks/pre-commit
}

test_script_with_path_and_inline_fails() {
    write_stub_script scripts/ok.sh 0
    cat > pre-commit-build.yml <<'EOF'
schema: 2

hooks:
  local:
    scripts:
      - id: both-check
        path: ./scripts/ok.sh
        inline: |
          true
EOF

    run_sut

    assert_status 1
    assert_contains "$STDERR" "defines both 'path' and 'inline'" "stderr"
    assert_file_missing .git/hooks/pre-commit
}

# Regression guard: a generated hook with a syntax error must never replace
# a working one.
test_build_with_invalid_inline_syntax_keeps_existing_hook() {
    given_existing_hook

    cat > pre-commit-build.yml <<'EOF'
schema: 2

hooks:
  local:
    scripts:
      - id: broken-check
        inline: |
          if true; then
EOF

    run_sut

    assert_status 1
    assert_file_equals .git/hooks/pre-commit "$PREVIOUS_HOOK"
    assert_file_missing .git/hooks/pre-commit.tmp
}

# ------ #
# SCHEMA #
# ------ #

test_config_without_schema_is_accepted() {
    write_stub_script scripts/ok.sh 0
    write_config pre-commit-build.yml "ok-check:./scripts/ok.sh"

    run_sut

    assert_status 0
    assert_file_contains .git/hooks/pre-commit "HOOK_OK_CHECK=true"
}

test_supported_schema_is_accepted() {
    cat > pre-commit-build.yml <<'EOF'
schema: 2

hooks:
  local:
    scripts:
      - id: inline-check
        inline: |
          true
EOF

    run_sut

    assert_status 0
    assert_file_contains .git/hooks/pre-commit "HOOK_INLINE_CHECK=true"
}

test_newer_schema_is_rejected_and_keeps_existing_hook() {
    given_existing_hook
    write_stub_script scripts/ok.sh 0

    cat > pre-commit-build.yml <<'EOF'
schema: 99

hooks:
  local:
    scripts:
      - id: ok-check
        path: ./scripts/ok.sh
EOF

    run_sut

    assert_status 1
    assert_contains "$STDERR" "uses schema 99" "stderr"
    assert_contains "$STDERR" "--update" "stderr"
    assert_file_equals .git/hooks/pre-commit "$PREVIOUS_HOOK"
    assert_file_missing .git/hooks/pre-commit.tmp
}

test_non_integer_schema_is_rejected() {
    write_stub_script scripts/ok.sh 0
    
    cat > pre-commit-build.yml <<'EOF'
schema: abc

hooks:
  local:
    scripts:
      - id: ok-check
        path: ./scripts/ok.sh
EOF

    run_sut

    assert_status 1
    assert_contains "$STDERR" "positive integer" "stderr"
    assert_file_missing .git/hooks/pre-commit
}

test_zero_schema_is_rejected() {
    write_stub_script scripts/ok.sh 0
    cat > pre-commit-build.yml <<'EOF'
schema: 0

hooks:
  local:
    scripts:
      - id: ok-check
        path: ./scripts/ok.sh
EOF

    run_sut

    assert_status 1
    assert_contains "$STDERR" "positive integer" "stderr"
    assert_file_missing .git/hooks/pre-commit
}

test_inline_script_requires_schema_2() {
    cat > pre-commit-build.yml <<'EOF'
hooks:
  local:
    scripts:
      - id: inline-check
        inline: |
          true
EOF

    run_sut

    assert_status 1
    assert_contains "$STDERR" "requires 'schema: 2'" "stderr"
    assert_file_missing .git/hooks/pre-commit
}

test_version_shows_supported_schema() {
    run_sut --version

    assert_status 0
    assert_contains "$STDOUT" "schema " "stdout"
}

# ---------------- #
# SCHEMA MIGRATION #
# ---------------- #

test_schema_migration_adds_schema_before_hooks() {
    printf '# installer: x\n\nhooks:\n  local: {}\n' > pre-commit-build.yml

    run_sut --schema

    assert_status 0
    assert_file_equals pre-commit-build.yml $'# installer: x\n\nschema: '"$CURRENT_SCHEMA"$'\n\nhooks:\n  local: {}'
}

test_schema_migration_updates_older_schema() {
    printf 'schema: 1\n\nhooks:\n  local: {}\n' > pre-commit-build.yml

    run_sut --schema

    assert_status 0
    assert_file_equals pre-commit-build.yml $'schema: '"$CURRENT_SCHEMA"$'\n\nhooks:\n  local: {}'
    assert_contains "$STDOUT" "from 1 to $CURRENT_SCHEMA" "stdout"
}

test_schema_migration_fills_empty_schema() {
    printf 'schema:\n\nhooks:\n  local: {}\n' > pre-commit-build.yml

    run_sut --schema

    assert_status 0
    assert_file_equals pre-commit-build.yml $'schema: '"$CURRENT_SCHEMA"$'\n\nhooks:\n  local: {}'
}

test_schema_migration_keeps_comment() {
    printf 'schema: 1 # format version\n\nhooks:\n  local: {}\n' > pre-commit-build.yml

    run_sut --schema

    assert_status 0
    assert_file_contains pre-commit-build.yml "schema: $CURRENT_SCHEMA # format version"
}

test_schema_migration_with_space_before_colon_keeps_a_single_key() {
    printf 'schema : 1\n\nhooks:\n  local: {}\n' > pre-commit-build.yml

    run_sut --schema

    assert_status 0

    local count
    count=$(grep -c '^schema' pre-commit-build.yml)
    (( count == 1 )) || fail "expected a single schema line, found $count"

    assert_file_contains pre-commit-build.yml "schema: $CURRENT_SCHEMA"
}

test_schema_migration_does_not_touch_nested_schema_keys() {
    printf 'hooks:\n  local:\n    scripts:\n      - id: a\n        schema: 1\n' > pre-commit-build.yml

    run_sut --schema

    assert_status 0
    assert_file_contains pre-commit-build.yml "        schema: 1"
    assert_file_contains pre-commit-build.yml $'schema: '"$CURRENT_SCHEMA"$'\n\nhooks:'
}

test_schema_migration_is_a_noop_when_up_to_date() {
    printf 'schema: %s\n\nhooks:\n  local: {}\n' "$CURRENT_SCHEMA" > pre-commit-build.yml

    local before
    before="$(<pre-commit-build.yml)"

    run_sut --schema

    assert_status 0
    assert_contains "$STDOUT" "already uses schema $CURRENT_SCHEMA" "stdout"
    assert_file_equals pre-commit-build.yml "$before"
}

test_schema_migration_rejects_newer_schema() {
    printf 'schema: 99\n\nhooks:\n  local: {}\n' > pre-commit-build.yml

    local before
    before="$(<pre-commit-build.yml)"

    run_sut --schema

    assert_status 1
    assert_contains "$STDERR" "uses schema 99" "stderr"
    assert_file_equals pre-commit-build.yml "$before"
}

test_schema_migration_enables_inline_scripts() {
    cat > pre-commit-build.yml <<'EOF'
hooks:
  local:
    scripts:
      - id: inline-check
        inline: |
          touch inline-ran
EOF
    run_sut
    assert_status 1

    run_sut --schema
    assert_status 0

    run_sut
    assert_status 0
    run_hook || fail "hook failed although the inline script succeeded"
    assert_file_exists inline-ran
}

test_schema_migration_describes_each_step() {
    printf 'hooks:\n  local: {}\n' > pre-commit-build.yml

    run_sut --schema

    assert_status 0
    assert_contains "$STDOUT" "Schema 2: adds inline scripts" "stdout"
    assert_contains "$STDOUT" "Schema 3: adds store and depends options" "stdout"
}

# Raising SUPPORTED_SCHEMA without describing the new version must fail
# instead of rewriting the number without migrating the file.
test_schema_migration_fails_for_undescribed_version() {
    sed -i 's/^SUPPORTED_SCHEMA=.*/SUPPORTED_SCHEMA=99/' "$SUT"
    printf 'schema: 1\n\nhooks:\n  local: {}\n' > pre-commit-build.yml
    
    local before
    before="$(<pre-commit-build.yml)"

    run_sut --schema

    assert_status 1
    assert_contains "$STDERR" "is not described" "stderr"
    assert_file_equals pre-commit-build.yml "$before"
}

# ----------------- #
# STORE AND DEPENDS #
# ----------------- #

# write_marker_script <path> <marker>
# A passing script that leaves <marker> behind, to prove it ran.
write_marker_script() {
    local path=$1
    local marker=$2

    mkdir -p "$(dirname "$path")"
    printf '#!/bin/bash\ntouch %q\n' "$marker" > "$path"
    chmod +x "$path"
}

# A stored script exiting with <code>, followed by a script that depends on
# it with <expected status> and leaves 'dependent-ran' behind.
# given_dependency <code> <expected status>
given_dependency() {
    local code=$1
    local expected=$2

    write_stub_script scripts/check.sh "$code"
    write_marker_script scripts/dependent.sh dependent-ran

    cat > pre-commit-build.yml <<EOF
schema: 3

hooks:
  local:
    scripts:
      - id: check
        path: ./scripts/check.sh
        store: true
      - id: dependent
        path: ./scripts/dependent.sh
        depends:
          - check=${expected}
EOF
}

# Regression: the result was captured with $( ), which swallowed the output
# and compared it as if it were the exit code.
test_script_output_is_shown() {
    mkdir -p scripts
    printf '#!/bin/bash\necho "visible output"\n' > scripts/talk.sh
    chmod +x scripts/talk.sh

    write_config pre-commit-build.yml "talk-check:./scripts/talk.sh"

    run_sut
    assert_status 0

    run ./.git/hooks/pre-commit

    assert_status 0
    assert_contains "$STDOUT" "visible output" "hook stdout"
}

# Regression: a failing script that prints something must still fail.
test_failing_script_with_output_fails_hook() {
    mkdir -p scripts
    printf '#!/bin/bash\necho "lint error"\nexit 1\n' > scripts/lint.sh
    chmod +x scripts/lint.sh
    
    write_config pre-commit-build.yml "lint-check:./scripts/lint.sh"

    run_sut
    assert_status 0

    if run_hook; then
        fail "hook succeeded although a script failed"
    fi
}

test_stored_failure_does_not_stop_hook() {
    given_dependency 1 0

    run_sut
    assert_status 0

    run ./.git/hooks/pre-commit

    assert_status 0
    assert_contains "$STDOUT" "Result of 'check': 1" "hook stdout"
}

test_stored_script_with_status_2_still_fails_hook() {
    given_dependency 2 2

    run_sut
    assert_status 0

    if run_hook; then
        fail "hook succeeded although the stored script returned 2"
    fi

    assert_file_missing dependent-ran
}

test_dependent_script_runs_when_status_matches() {
    given_dependency 1 1

    run_sut
    assert_status 0

    run_hook || fail "hook failed although every dependency was met"

    assert_file_exists dependent-ran
}

test_dependent_script_is_skipped_when_status_differs() {
    given_dependency 0 1

    run_sut
    assert_status 0

    run ./.git/hooks/pre-commit

    assert_status 0
    assert_contains "$STDOUT" "Skipping 'dependent'" "hook stdout"
    assert_file_missing dependent-ran
}

test_dependent_script_requires_every_dependency() {
    write_stub_script scripts/first.sh 0
    write_stub_script scripts/second.sh 1
    write_marker_script scripts/dependent.sh dependent-ran

    cat > pre-commit-build.yml <<'EOF'
schema: 3

hooks:
  local:
    scripts:
      - id: first
        path: ./scripts/first.sh
        store: true
      - id: second
        path: ./scripts/second.sh
        store: true
      - id: dependent
        path: ./scripts/dependent.sh
        depends:
          - first=0
          - second=0
EOF

    run_sut
    assert_status 0

    run_hook || fail "hook failed although only stored scripts failed"

    assert_file_missing dependent-ran
}

test_dependent_script_is_skipped_when_dependency_is_disabled() {
    given_dependency 0 0

    run_sut
    assert_status 0

    run_sut --disable=check
    assert_status 0

    run ./.git/hooks/pre-commit

    assert_status 0
    assert_contains "$STDOUT" "Skipping 'dependent'" "hook stdout"
    assert_file_missing dependent-ran
}

test_local_script_can_depend_on_remote_script() {
    given_remote_script $'#!/bin/bash\nexit 1'
    write_marker_script scripts/dependent.sh dependent-ran

    cat > pre-commit-build.yml <<'EOF'
schema: 3

hooks:
  remote:
    repos:
      - id: remote-check
        origin: https://github.com/Rafael24595/bash-hooks
        tag: 0.0.0
        target: tools/sh
        name: remote.sh
        store: true
  local:
    scripts:
      - id: dependent
        path: ./scripts/dependent.sh
        depends:
          - remote-check=1
EOF

    run_sut
    assert_status 0

    run_hook || fail "hook failed although only a stored script failed"

    assert_file_exists dependent-ran
}

test_depends_on_unstored_script_fails_and_keeps_existing_hook() {
    given_existing_hook
    write_stub_script scripts/check.sh 0
    write_stub_script scripts/dependent.sh 0

    cat > pre-commit-build.yml <<'EOF'
schema: 3

hooks:
  local:
    scripts:
      - id: check
        path: ./scripts/check.sh
      - id: dependent
        path: ./scripts/dependent.sh
        depends:
          - check=0
EOF

    run_sut

    assert_status 1
    assert_contains "$STDERR" "depends on 'check'" "stderr"
    assert_file_equals .git/hooks/pre-commit "$PREVIOUS_HOOK"
    assert_file_missing .git/hooks/pre-commit.tmp
}

test_depends_on_later_script_fails() {
    write_stub_script scripts/check.sh 0
    write_stub_script scripts/dependent.sh 0

    cat > pre-commit-build.yml <<'EOF'
schema: 3

hooks:
  local:
    scripts:
      - id: dependent
        path: ./scripts/dependent.sh
        depends:
          - check=0
      - id: check
        path: ./scripts/check.sh
        store: true
EOF

    run_sut

    assert_status 1
    assert_contains "$STDERR" "depends on 'check'" "stderr"
    assert_file_missing .git/hooks/pre-commit
}

test_depends_on_unknown_script_fails() {
    write_stub_script scripts/dependent.sh 0

    cat > pre-commit-build.yml <<'EOF'
schema: 3

hooks:
  local:
    scripts:
      - id: dependent
        path: ./scripts/dependent.sh
        depends:
          - missing=0
EOF

    run_sut

    assert_status 1
    assert_contains "$STDERR" "depends on 'missing'" "stderr"
    assert_file_missing .git/hooks/pre-commit
}

test_invalid_dependency_fails() {
    local entry

    write_stub_script scripts/check.sh 0
    write_stub_script scripts/dependent.sh 0

    # Missing status, non-numeric status and an attempt to inject code.
    for entry in 'check' 'check=ok' 'check=0;touch injected'; do
        cat > pre-commit-build.yml <<EOF
schema: 3

hooks:
  local:
    scripts:
      - id: check
        path: ./scripts/check.sh
        store: true
      - id: dependent
        path: ./scripts/dependent.sh
        depends:
          - "${entry}"
EOF

        run_sut

        assert_status 1
        assert_contains "$STDERR" "invalid dependency" "stderr for '$entry'"
        assert_file_missing .git/hooks/pre-commit
    done
}

test_store_cannot_be_combined_with_expect_or_return() {
    local field

    write_stub_script scripts/check.sh 0

    for field in expect return; do
        cat > pre-commit-build.yml <<EOF
schema: 3

hooks:
  local:
    scripts:
      - id: check
        path: ./scripts/check.sh
        store: true
        ${field}: true
EOF

        run_sut

        assert_status 1
        assert_contains "$STDERR" "cannot combine 'store'" "stderr for '$field'"
        assert_file_missing .git/hooks/pre-commit
    done
}

test_invalid_store_value_fails() {
    write_stub_script scripts/check.sh 0

    cat > pre-commit-build.yml <<'EOF'
schema: 3

hooks:
  local:
    scripts:
      - id: check
        path: ./scripts/check.sh
        store: yes-please
EOF

    run_sut

    assert_status 1
    assert_contains "$STDERR" "invalid 'store' value" "stderr"
    assert_file_missing .git/hooks/pre-commit
}

test_store_and_depends_require_schema_3() {
    write_stub_script scripts/check.sh 0
    write_stub_script scripts/dependent.sh 0

    cat > pre-commit-build.yml <<'EOF'
schema: 2

hooks:
  local:
    scripts:
      - id: check
        path: ./scripts/check.sh
        store: true
EOF

    run_sut

    assert_status 1
    assert_contains "$STDERR" "require 'schema: 3'" "stderr"
    assert_file_missing .git/hooks/pre-commit

    cat > pre-commit-build.yml <<'EOF'
schema: 2

hooks:
  local:
    scripts:
      - id: dependent
        path: ./scripts/dependent.sh
        depends:
          - check=0
EOF

    run_sut

    assert_status 1
    assert_contains "$STDERR" "require 'schema: 3'" "stderr"
    assert_file_missing .git/hooks/pre-commit
}

# -------------- #
# REMOTE SCRIPTS #
# -------------- #

test_remote_script_is_downloaded_and_runs() {
    given_remote_script $'#!/bin/bash\n\ntouch remote-ran'
    write_remote_config

    run_sut

    assert_status 0
    assert_file_exists .remote-scripts/tools/sh/remote.sh
    assert_executable .remote-scripts/tools/sh/remote.sh
    run_hook || fail "hook failed although the remote script succeeded"
    assert_file_exists remote-ran
}

test_remote_script_receives_args() {
    given_remote_script $'#!/bin/bash\n\nprintf \'%s\\n\' "$@" > args.txt'
    write_remote_config first second

    run_sut
    assert_status 0

    run_hook || fail "hook failed although the remote script succeeded"
    assert_file_equals args.txt $'first\nsecond'
}

test_remote_script_in_block_mode() {
    given_remote_script $'#!/bin/bash\n\ntouch remote-ran'
    write_remote_config

    run_sut --block

    assert_status 0
    assert_file_missing .remote-scripts/tools/sh/remote.sh
    run_hook || fail "hook failed although the remote script succeeded"
    assert_file_exists remote-ran
}

test_failing_remote_download_keeps_existing_hook() {
    given_existing_hook
    given_offline
    write_remote_config

    run_sut

    assert_status 1
    assert_contains "$STDERR" "Failed to retrieve" "stderr"
    assert_file_equals .git/hooks/pre-commit "$PREVIOUS_HOOK"
}

# ----------- #
# HOOKS STATE #
# ----------- #

test_disable_whole_hook() {
    given_workspace_with_scripts

    run_sut
    assert_status 0

    run_sut --disable

    assert_status 0
    assert_executable .git/hooks/pre-commit
    assert_file_contains .git/hooks/pre-commit "DISABLED_HOOK=true"

    run_hook || fail "disabled hook still runs its scripts"
}

test_enable_whole_hook() {
    given_workspace_with_scripts

    run_sut
    run_sut --disable

    run_sut --enable

    assert_status 0
    assert_executable .git/hooks/pre-commit
    assert_file_contains .git/hooks/pre-commit "DISABLED_HOOK=false"
    if run_hook; then
        fail "enabled hook did not run its scripts"
    fi
}

test_disable_single_script() {
    given_workspace_with_scripts

    run_sut
    assert_status 0

    run_sut --disable=ko-check

    assert_status 0
    assert_executable .git/hooks/pre-commit
    assert_file_contains .git/hooks/pre-commit "HOOK_KO_CHECK=false"
    assert_file_contains .git/hooks/pre-commit "HOOK_OK_CHECK=true"
    run_hook || fail "disabled script still runs"
}

test_state_change_does_not_require_input_file() {
    given_workspace_with_scripts

    run_sut
    rm pre-commit-build.yml

    run_sut --disable

    assert_status 0
    assert_file_contains .git/hooks/pre-commit "DISABLED_HOOK=true"
}

test_state_change_without_hook_fails_and_creates_nothing() {
    run_sut --disable

    assert_status_not 0
    assert_file_missing .git/hooks/pre-commit
}

test_build_generates_enabled_hook() {
    given_workspace_with_scripts

    run_sut

    assert_status 0
    assert_file_contains .git/hooks/pre-commit "DISABLED_HOOK=false"
}

test_disable_several_scripts_at_once() {
    given_workspace_with_scripts
    run_sut

    run_sut --disable=ok-check,ko-check

    assert_status 0
    assert_file_contains .git/hooks/pre-commit "HOOK_OK_CHECK=false"
    assert_file_contains .git/hooks/pre-commit "HOOK_KO_CHECK=false"
}

test_enable_and_disable_different_scripts() {
    given_workspace_with_scripts
    run_sut
    run_sut --disable=ok-check

    run_sut --enable=ok-check --disable=ko-check

    assert_status 0
    assert_file_contains .git/hooks/pre-commit "HOOK_OK_CHECK=true"
    assert_file_contains .git/hooks/pre-commit "HOOK_KO_CHECK=false"
}

test_unknown_script_id_fails_without_changes() {
    given_workspace_with_scripts
    run_sut

    local before
    before="$(<.git/hooks/pre-commit)"

    run_sut --disable=typo

    assert_status_not 0
    assert_file_equals .git/hooks/pre-commit "$before"
    assert_file_missing .git/hooks/pre-commit.tmp
}

test_global_and_single_state_flags_are_rejected() {
    given_workspace_with_scripts
    run_sut

    run_sut --enable --disable=ko-check

    assert_status 2
    assert_file_contains .git/hooks/pre-commit "HOOK_KO_CHECK=true"
}

test_enable_and_disable_whole_hook_are_rejected() {
    given_workspace_with_scripts
    run_sut

    run_sut --enable --disable

    assert_status 2
    assert_file_contains .git/hooks/pre-commit "DISABLED_HOOK=false"
}

test_single_then_global_state_flags_are_rejected() {
    given_workspace_with_scripts
    run_sut

    run_sut --disable=ko-check --enable

    assert_status 2
    assert_file_contains .git/hooks/pre-commit "HOOK_KO_CHECK=true"
}

# ---- #
# SYNC #
# ---- #

BASH_HOOKS_URL="https://github.com/Rafael24595/bash-hooks"
OLD_BASH_HOOKS_URL="https://github.com/Rafael24595/hooks"

# write_sync_config <origin:tag>...
write_sync_config() {
    {
        echo "hooks:"
        echo "  remote:"
        echo "    repos:"
        
        local entry
        local origin
        local tag

        local i=0

        for entry in "$@"; do
            origin=${entry% *}
            tag=${entry##* }

            echo "      - id: repo-$i"
            echo "        origin: $origin"
            echo "        tag: $tag"
            echo "        target: tools/sh"
            echo "        name: repo-$i.sh"

            i=$((i + 1))
        done
    } > pre-commit-build.yml
}

test_sync_updates_bash_hooks_tags() {
    write_sync_config "$BASH_HOOKS_URL 1.0.0" "$BASH_HOOKS_URL 2.0.0"

    run_sut --sync=9.9.9

    assert_status 0
    assert_contains "$STDOUT" "2 tags updated to version 9.9.9" "stdout"

    if grep -q 'tag: [12]\.0\.0' pre-commit-build.yml; then
        fail "some tags were not updated"
    fi
}

test_sync_renames_old_repository() {
    write_sync_config "$OLD_BASH_HOOKS_URL 1.0.0"

    run_sut --sync=9.9.9

    assert_status 0
    assert_contains "$STDOUT" "1 repositories renamed" "stdout"

    assert_file_contains pre-commit-build.yml "origin: $BASH_HOOKS_URL"
    assert_file_contains pre-commit-build.yml "tag: 9.9.9"
}

test_sync_ignores_repositories_with_similar_names() {
    write_sync_config \
        "https://github.com/Rafael24595/hooks-extra 1.0.0" \
        "https://github.com/Rafael24595/bash-hooks-extra 1.0.0" \
        "https://github.com/someone/hooks 1.0.0"

    local before
    before="$(<pre-commit-build.yml)"

    run_sut --sync=9.9.9

    assert_status 0
    assert_file_equals pre-commit-build.yml "$before"
}

test_sync_reports_nothing_to_update() {
    write_sync_config "$BASH_HOOKS_URL 9.9.9"

    local before
    before="$(<pre-commit-build.yml)"

    run_sut --sync=9.9.9

    assert_status 0
    assert_contains "$STDOUT" "Nothing to update" "stdout"
    assert_not_contains "$STDOUT" "tags updated" "stdout"
    assert_file_equals pre-commit-build.yml "$before"
}

test_sync_only_counts_changed_tags() {
    write_sync_config "$BASH_HOOKS_URL 9.9.9" "$BASH_HOOKS_URL 1.0.0"

    run_sut --sync=9.9.9

    assert_status 0
    assert_contains "$STDOUT" "1 tags updated" "stdout"
}

test_sync_warns_about_misplaced_tags() {
    cat > pre-commit-build.yml <<EOF
hooks:
  remote:
    repos:
      - id: misplaced
        origin: $BASH_HOOKS_URL
        target: tools/sh
        tag: 1.0.0
        name: misplaced.sh
EOF

    run_sut --sync=9.9.9

    assert_status 0
    assert_contains "$STDOUT" "1 bash-hooks scripts were not updated" "stdout"
    assert_not_contains "$STDOUT" "Nothing to update" "stdout"
    assert_file_contains pre-commit-build.yml "tag: 1.0.0"
}

test_sync_rejects_invalid_version() {
    write_sync_config "$BASH_HOOKS_URL 1.0.0"

    local before
    before="$(<pre-commit-build.yml)"

    run_sut --sync=abc

    assert_status 1
    assert_contains "$STDERR" "Invalid project version 'abc'" "stderr"
    assert_file_equals pre-commit-build.yml "$before"
}

test_sync_uses_remote_project_version() {
    given_remote_script $'[project]\nname = "bash-hooks"\nversion = "7.7.7"'
    write_sync_config "$BASH_HOOKS_URL 1.0.0"

    run_sut --sync

    assert_status 0
    assert_contains "$STDOUT" "Detected version: 7.7.7" "stdout"
    assert_file_contains pre-commit-build.yml "tag: 7.7.7"
}

test_sync_fails_when_remote_version_is_missing() {
    given_remote_script $'[project]\nname = "bash-hooks"'
    write_sync_config "$BASH_HOOKS_URL 1.0.0"

    local before
    before="$(<pre-commit-build.yml)"

    run_sut --sync

    assert_status 1
    assert_contains "$STDERR" "Invalid project version" "stderr"
    assert_file_equals pre-commit-build.yml "$before"
}

test_sync_fails_when_remote_is_unreachable() {
    given_offline
    write_sync_config "$BASH_HOOKS_URL 1.0.0"

    local before
    before="$(<pre-commit-build.yml)"

    run_sut --sync

    assert_status 1
    assert_contains "$STDERR" "Failed to retrieve" "stderr"
    assert_file_equals pre-commit-build.yml "$before"
}

# ------ #
# UPDATE #
# ------ #

test_update_does_not_require_input_file() {
    given_offline

    run_sut --update

    assert_not_contains "$STDERR" "No input file found" "stderr"
    assert_contains "$STDERR" "Failed to retrieve" "stderr"
}

test_update_does_not_create_git_hook() {
    given_offline

    run_sut --update

    assert_file_missing .git/hooks/pre-commit
    assert_no_bash_error
}

# Regression: the original report (an unrelated error wiping the hook).
test_failed_update_keeps_existing_hook() {
    given_existing_hook
    given_offline

    run_sut --update

    assert_file_equals .git/hooks/pre-commit "$PREVIOUS_HOOK"
}

# ---- #
# MISC #
# ---- #

test_unknown_option_exits_with_status_2() {
    run_sut --nope

    assert_status 2
}

test_version_does_not_touch_workspace() {
    run_sut --version

    assert_status 0

    if [[ -n "$(ls -A)" ]]; then
        fail "workspace is not empty after --version"
    fi
}

echo -e "\nTesting ${SUT_SOURCE}\n"
run_tests

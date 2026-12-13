#!/usr/bin/env bash

clean_source_revision() (
    local revision changes
    [[ -e .git ]] || return 1
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
    export LC_ALL=C GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_OPTIONAL_LOCKS=0
    git ls-files --error-unmatch Package.swift scripts/build-app.sh Sources/RecallStorage/Schema.swift >/dev/null 2>&1 || return 1
    revision="$(git rev-parse --verify 'HEAD^{commit}' 2>/dev/null)" || return 1
    [[ "$revision" =~ ^[0-9a-f]{40}$ ]] || return 1
    changes="$(git status --porcelain=v1 --untracked-files=normal --ignore-submodules=none 2>/dev/null)" || return 1
    [[ -z "$changes" ]] || return 1
    printf '%s\n' "$revision"
)

stamp_build_identity() {
    local revision="$1" cli="$2" plist="$3" schema
    if [[ -z "$revision" || "$revision" != "$(clean_source_revision)" ]]; then
        echo "==> Omitting update identity because the source revision is dirty, changed or unavailable"
        return 0
    fi
    schema="$("$cli" version --schema)" || return 1
    [[ "$schema" =~ ^[1-9][0-9]*$ ]] || { echo "error: invalid compiled schema version" >&2; return 1; }
    /usr/libexec/PlistBuddy \
        -c "Add :RecallRevision string $revision" \
        -c "Add :RecallSchemaVersion integer $schema" \
        "$plist"
}

stamp_verification_identity() {
    local revision="$1" plist="$2"
    /usr/bin/plutil -insert RecallVerificationOnly -bool true "$plist" || return 1
    if [[ -z "$revision" || "$revision" != "$(clean_source_revision)" ]]; then
        echo "error: verification requires a clean, unchanged revision" >&2
        return 1
    fi
    /usr/bin/plutil -insert RecallVerificationRevision -string "$revision" "$plist"
}

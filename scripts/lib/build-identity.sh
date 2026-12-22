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

source_commit_date() (
    local date
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
    export LC_ALL=C GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_OPTIONAL_LOCKS=0
    date="$(git log -1 --no-show-signature --format=%ct "$1" 2>/dev/null)" || return 1
    [[ "$date" =~ ^[1-9][0-9]{8,10}$ ]] || return 1
    printf '%s\n' "$date"
)

stamp_build_identity() {
    local revision="$1" cli="$2" plist="$3" schema date
    if [[ -z "$revision" || "$revision" != "$(clean_source_revision)" ]]; then
        echo "==> Omitting update identity because the source revision is dirty, changed or unavailable"
        return 0
    fi
    schema="$("$cli" version --schema)" || return 1
    [[ "$schema" =~ ^[1-9][0-9]*$ ]] || { echo "error: invalid compiled schema version" >&2; return 1; }
    /usr/libexec/PlistBuddy \
        -c "Add :RecallRevision string $revision" \
        -c "Add :RecallSchemaVersion integer $schema" \
        "$plist" || return 1
    date="$(source_commit_date "$revision")" || return 0
    /usr/libexec/PlistBuddy -c "Add :RecallCommitDate integer $date" "$plist"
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

stamp_update_channel() (
    local revision="$1" plist="$2" signing_identity="$3" verification_only="$4"
    local channel="${RECALL_UPDATE_CHANNEL-}" key="${RECALL_UPDATE_REVIEW_KEY-}" sequence="${RECALL_UPDATE_SEQUENCE-}"
    local maximum_sequence=18446744073709551615
    export LC_ALL=C

    [[ -n "${RECALL_UPDATE_CHANNEL+x}${RECALL_UPDATE_REVIEW_KEY+x}${RECALL_UPDATE_SEQUENCE+x}" ]] || return 0
    if [[ ! "$channel" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$ ]]; then
        echo "error: invalid or missing RECALL_UPDATE_CHANNEL" >&2
        return 1
    fi
    if [[ ! "$key" =~ ^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=$ || "$key" =~ ^A{43}=$ ]]; then
        echo "error: invalid or missing RECALL_UPDATE_REVIEW_KEY" >&2
        return 1
    fi
    if [[ ! "$sequence" =~ ^[1-9][0-9]{0,19}$ ]] ||
        [[ ${#sequence} == ${#maximum_sequence} && "$sequence" > "$maximum_sequence" ]]; then
        echo "error: invalid or missing RECALL_UPDATE_SEQUENCE" >&2
        return 1
    fi

    if [[ "$verification_only" != 0 || -z "$signing_identity" || "$signing_identity" == - ]]; then
        echo "error: update channel requires a normally signed shipping build" >&2
        return 1
    fi

    local stamped_revision schema
    stamped_revision="$(/usr/bin/plutil -extract RecallRevision raw -expect string "$plist" 2>/dev/null)" || stamped_revision=""
    schema="$(/usr/bin/plutil -extract RecallSchemaVersion raw -expect integer "$plist" 2>/dev/null)" || schema=""
    if [[ -z "$revision" || "$revision" != "$(clean_source_revision)" ||
        "$stamped_revision" != "$revision" || ! "$schema" =~ ^[1-9][0-9]*$ ]]; then
        echo "error: update channel requires a clean, stamped source revision" >&2
        return 1
    fi

    /usr/bin/plutil -insert RecallUpdateChannel -string "$channel" "$plist" &&
        /usr/bin/plutil -insert RecallUpdateReviewKey -string "$key" "$plist" &&
        /usr/bin/plutil -insert RecallUpdateSequence -string "$sequence" "$plist"
)

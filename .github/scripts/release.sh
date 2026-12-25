#!/bin/bash
# =============================================================================
# release.sh - Build, draft and publish a Cortado release
# =============================================================================
# Used by .github/workflows/release.yml. The cortado-release skill also runs
# build, notes and verify on the owner's machine. Tests: tests/test_release.sh.
#
#   build COMMIT PREFIX DIR   Write the three release assets for COMMIT to DIR.
#                             PREFIX is Cortado-X.Y.Z (or Cortado-X.Y.Z-dryrun).
#   notes VERSION [COMMIT]    Print the release note, from CHANGELOG.md.
#   verify DIR                Check three assets: digests, then attestations.
#                             Needs SUMS, GITHUB_SHA and GITHUB_REF.
#
#   In the workflow only:
#   ci-build DIR              Check that this commit may be released, then build.
#   draft DIR                 Create or refresh the draft release, then verify it.
#   publish                   Wait for the owner's tag, verify again, publish, and
#                             check what was published.
#   discard-dry-run           Delete the draft that a dry run made.
#
# SUMS is the SHA-256 of SHA256SUMS. It travels between jobs as a job output, so
# a file swapped in the artifact or in the draft is caught. TAG is the release.
#
# This script never creates a tag. The owner does, after checking the draft, and
# publish refuses a tag that is not on the commit it built.
#
# What this cannot prevent: anyone who can write releases here can still change
# the draft between publish's last check and the publication, or the published
# release at any later time. publish checks the release again right after
# publishing, so a change by then fails the run, but installs may already see it.
# A later change goes unnoticed. Immutable releases (a repository setting, off
# today) lock the files and the tag at publication: they would close the later
# window and make that last check final.
#
# Bash 3.2 or newer. Needs git, gh, jq, unzip, and shasum or sha256sum.
# =============================================================================

REPO="gcko/Cortado"
API="repos/$REPO"
SIGNER="$REPO/.github/workflows/release.yml"
ZIP="Cortado-source.zip"
SCRIPT="get-cortado.sh"
LIST="SHA256SUMS"
BOT="github-actions[bot]"
# Six digits at most, so every part fits the shell's integers.
VERSION_RE='^(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})\.(0|[1-9][0-9]{0,5})$'
SHA_RE='^[0-9a-f]{40}$'
DIGEST_RE='^[0-9a-f]{64}$'

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=lib/semver.sh
. "$SCRIPT_DIR/../../lib/semver.sh"

# Many `|| die` after git, jq, sort or mkdir only name the problem: set -e or the
# next check would stop the run too.
say() { printf 'release: %s\n' "$*"; }
die() { printf 'release: %s\n' "$*" >&2; exit 1; }
usage() { die "Usage: release.sh build COMMIT PREFIX DIR | notes VERSION [COMMIT] | verify DIR | ci-build DIR | draft DIR | publish | discard-dry-run"; }

# sha256 <file...>: "<digest>  <name>" lines, the format of SHA256SUMS.
sha256() {
    if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$@"; else sha256sum "$@"; fi
}

file_digest() {
    local line
    line=$(sha256 "$1") || return 1
    printf '%s\n' "${line%% *}"
}

# --- the commit -------------------------------------------------------------------

# Sets VERSION from COMMIT. The whole file must be one X.Y.Z line.
read_version() {
    local bytes
    VERSION=$(git show "$1:VERSION" 2>/dev/null) || die "Could not read VERSION in $1."
    bytes=$(git show "$1:VERSION" | wc -c | tr -d '[:space:]')
    if ! [[ "$VERSION" =~ $VERSION_RE ]] || [ "$bytes" -ne $((${#VERSION} + 1)) ]; then
        die "VERSION must be one X.Y.Z line."
    fi
}

# count_lines <start|part> <text> <commit> <file>: lines that start with or hold the text.
count_lines() {
    git show "$3:$4" 2>/dev/null | MODE="$1" TEXT="$2" awk '
        { at = index($0, ENVIRON["TEXT"]) }
        (ENVIRON["MODE"] == "start" && at == 1) || (ENVIRON["MODE"] == "part" && at > 0) { n++ }
        END { print n + 0 }
    '
}

# The literals a release commit moves together (cortado-release, step 1).
check_literals() {
    local commit="$1" found
    found="$(count_lines part "Version-$VERSION-green" "$commit" README.md)"
    found="$found $(count_lines start "## What's New in v$VERSION" "$commit" README.md)"
    found="$found $(count_lines part "Cortado v$VERSION - " "$commit" README.md)"
    found="$found $(count_lines part "\"$VERSION\" \"\$ver\"" "$commit" tests/test_config_cli.sh)"
    [ "$found" = "1 1 1 1" ] || die "The README badge, What's New heading and footer, and tests/test_config_cli.sh do not all say $VERSION once (counts: $found)."
}

# --- build and notes -----------------------------------------------------------------

cmd_build() {
    local commit="$1" prefix="$2" dir="$3"
    commit=$(git rev-parse --verify --quiet "$1^{commit}") || die "Not a commit: $1"
    read_version "$commit"
    case "$prefix" in
        "Cortado-$VERSION"|"Cortado-$VERSION-dryrun") ;;
        *) die "The archive prefix must be Cortado-$VERSION, not '$prefix'." ;;
    esac
    mkdir -p "$dir" || die "Could not create $dir."
    [ -z "$(ls -A "$dir")" ] || die "$dir is not empty."

    # The zip holds local times and compressor output, so fix the timezone, store
    # the files uncompressed (-0) and ignore this machine's git config. Then the
    # same commit gives the same bytes everywhere. The -c options also override the
    # repository's own config; ignoring the other config files is a second layer.
    TZ=UTC LC_ALL=C GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_NOSYSTEM=1 \
        git -c core.autocrlf=false -c core.eol=lf -c core.attributesFile=/dev/null \
        archive --format=zip -0 --prefix="$prefix/" -o "$dir/$ZIP" "$commit" || die "git archive failed."
    git show "$commit:$SCRIPT" > "$dir/$SCRIPT" || die "Could not read $SCRIPT in $commit."

    # An export-ignore attribute would silently leave files out.
    git -c core.quotePath=false ls-tree -r --name-only "$commit" | LC_ALL=C sort > "$WORK/tree" || die "Could not list $commit."
    unzip -Z1 "$dir/$ZIP" | awk -v skip="$((${#prefix} + 2))" '!/\/$/ { print substr($0, skip) }' |
        LC_ALL=C sort > "$WORK/zipped" || die "Could not list $ZIP."
    cmp -s "$WORK/tree" "$WORK/zipped" || die "The files in $ZIP differ from the commit."

    (cd "$dir" && sha256 "$ZIP" "$SCRIPT" > "$LIST") || die "Could not write $LIST."
    say "Built $ZIP, $SCRIPT and $LIST from $commit."
}

cmd_notes() {
    local version="$1" commit="${2:-HEAD}" status=0
    [[ "$version" =~ $VERSION_RE ]] || die "Not a version: $version"
    git show "$commit:CHANGELOG.md" > "$WORK/changelog" 2>/dev/null || die "Could not read CHANGELOG.md in $commit."
    HEADING="## $version" LINK="](https://github.com/$REPO/blob/v$version/docs/" awk '
        /^## / { inside = ($0 == ENVIRON["HEADING"]); if (inside) sections++; next }
        !inside { next }
        !NF { blank++; next }
        {
            while (text && blank > 0) { print ""; blank-- }
            text = 1
            blank = 0
            line = ""
            rest = $0
            while ((at = index(rest, "](docs/")) > 0) {
                line = line substr(rest, 1, at - 1) ENVIRON["LINK"]
                rest = substr(rest, at + 7)
            }
            print line rest
        }
        END { if (!sections) exit 3; if (sections > 1) exit 4; if (!text) exit 5 }
    ' "$WORK/changelog" > "$WORK/section" || status=$?
    case "$status" in
        0) ;;
        3) die "CHANGELOG.md has no '## $version' section." ;;
        4) die "CHANGELOG.md has the '## $version' section more than once." ;;
        5) die "The '## $version' section in CHANGELOG.md is empty." ;;
        *) die "Could not read the '## $version' section." ;;
    esac
    cat "$WORK/section" || return 1
    # shellcheck disable=SC2016 # Markdown backticks, not commands.
    printf '%s\n' '' '## Upgrade' '' \
        '- Homebrew: `brew update && brew upgrade cortado`, once the tap has this release.' \
        '- Source install: `cortado update`, or `./install.sh --update` from your clone.' \
        '' '## Check where it came from' '' \
        'GitHub Actions built these files from the tagged commit. To check a download with the GitHub CLI:' \
        '' '```bash' \
        "gh attestation verify $ZIP --repo $REPO --signer-workflow $SIGNER --source-ref refs/heads/main" \
        '```'
}

# --- checks on this run -----------------------------------------------------------------

# Every workflow command starts here. Sets MODE, VERSION and EXPECTED_TAG.
require_run() {
    [ "${GITHUB_REPOSITORY:-}" = "$REPO" ] || die "Not $REPO: nothing is built or released from a fork."
    case "${GITHUB_EVENT_NAME:-}" in
        push) MODE=release ;;
        workflow_dispatch) MODE=dry-run ;;
        *) die "The event '${GITHUB_EVENT_NAME:-}' never makes a release." ;;
    esac
    [[ "${GITHUB_SHA:-}" =~ $SHA_RE ]] || die "GITHUB_SHA is not a full commit id."
    [ "$(git rev-parse --verify HEAD)" = "$GITHUB_SHA" ] || die "HEAD is not the commit this run is for."
    read_version "$GITHUB_SHA"
    if [ "$MODE" = release ]; then
        require_main
        EXPECTED_TAG="v$VERSION"
    else
        [[ "${GITHUB_RUN_ID:-}" =~ ^[0-9]+$ ]] || die "GITHUB_RUN_ID is not a number."
        # Falls under the v* tag rules like a release, but sorts below every version.
        EXPECTED_TAG="v0.0.0-dryrun.$GITHUB_RUN_ID"
    fi
}

require_main() {
    [ "${GITHUB_REF:-}" = refs/heads/main ] || die "Only refs/heads/main can do this, not '${GITHUB_REF:-}'."
}

# For the commands that can write to GitHub.
require_write_run() {
    require_run
    require_main
    [ "${TAG:-}" = "$EXPECTED_TAG" ] || die "TAG '${TAG:-}' does not match this run ($EXPECTED_TAG)."
}

# The commit must be the squash merge of release/vX.Y.Z from this repository.
check_release_commit() {
    local parent try
    parent=$(git show "$GITHUB_SHA^:VERSION" 2>/dev/null) || die "Could not read VERSION before this commit."
    [ "$parent" != "$VERSION" ] || die "This commit does not change VERSION."
    # GitHub can take a few seconds to link a new merge commit to its pull request.
    for try in 1 2 3 4 5; do
        if gh api "$API/commits/$GITHUB_SHA/pulls" > "$WORK/pulls.json" &&
            jq -e 'type != "array" or length > 0' "$WORK/pulls.json" >/dev/null; then
            break
        fi
        [ "$try" -eq 5 ] || sleep 5
    done
    jq -e --arg sha "$GITHUB_SHA" --arg repo "$REPO" --arg branch "release/v$VERSION" '
        type == "array" and length == 1 and (.[0]
            | .merged_at != null and .merge_commit_sha == $sha
            and .base.ref == "main" and .base.repo.full_name == $repo
            and .head.ref == $branch and .head.repo.full_name == $repo)
    ' "$WORK/pulls.json" >/dev/null 2>&1 || die "$GITHUB_SHA is not the merge of release/v$VERSION into main."
}

# Sets LATEST to the full tag, v included.
read_latest() {
    gh api "$API/releases/latest" > "$WORK/latest.json" || die "Could not read the latest release."
    LATEST=$(jq -r '.tag_name | strings' "$WORK/latest.json" 2>/dev/null) || LATEST=""
    if [ "$LATEST" = "${LATEST#v}" ] || ! [[ "${LATEST#v}" =~ $VERSION_RE ]]; then
        die "Unexpected latest release tag."
    fi
}

# check_newer [or-equal]: an old run must never become the latest release.
check_newer() {
    read_latest
    if version_lt "${LATEST#v}" "$VERSION"; then return 0; fi
    if [ "${1:-}" = or-equal ] && [ "$LATEST" = "v$VERSION" ]; then return 0; fi
    die "v$VERSION is not newer than the latest release, $LATEST."
}

# --- the release on GitHub ------------------------------------------------------------------

# Writes the releases for TAG, drafts included, to $WORK/found.json. Sets COUNT.
find_release() {
    gh api --paginate "$API/releases?per_page=100" > "$WORK/pages.json" || die "Could not list the releases."
    # gh can print one array a page.
    jq -s --arg tag "$TAG" 'add // [] | map(select(.tag_name == $tag))' "$WORK/pages.json" > "$WORK/found.json" ||
        die "Could not list the releases."
    COUNT=$(jq length "$WORK/found.json") || die "Could not list the releases."
    if [ "$COUNT" -eq 1 ]; then
        jq '.[0]' "$WORK/found.json" > "$WORK/release.json" || die "Could not read the release."
        read_id
    fi
}

read_id() {
    ID=$(jq -r '.id | numbers' "$WORK/release.json") || ID=""
    [[ "$ID" =~ ^[0-9]+$ ]] || die "GitHub returned no release id."
}

is_published() { jq -e '.draft == false' "$WORK/release.json" >/dev/null; }

# A draft this workflow made for this commit, holding nothing but our assets.
require_our_draft() {
    jq -e --arg tag "$TAG" --arg sha "$GITHUB_SHA" --arg bot "$BOT" --arg a "$ZIP" --arg b "$SCRIPT" --arg c "$LIST" '
        .draft == true and .prerelease == false and .tag_name == $tag
        and .target_commitish == $sha and .author.login == $bot
        and ([.assets[].name] - [$a, $b, $c]) == []
    ' "$WORK/release.json" >/dev/null 2>&1 || die "The release for $TAG is not this workflow's draft. ${1:-Look at it on GitHub before going on.}"
}

reload_release() {
    gh api "$API/releases/$ID" > "$WORK/release.json" || die "Could not read release $ID."
}

# write_body <file> <jq object>: the request body for TAG, with title and note
# taken from the commit, plus the given fields.
write_body() {
    local title="Cortado v$VERSION"
    [ "$MODE" = release ] || title="Dry run of Cortado v$VERSION (never published)"
    cmd_notes "$VERSION" "$GITHUB_SHA" > "$WORK/notes.md" || die "Could not write the release note."
    jq -n --arg tag "$TAG" --arg sha "$GITHUB_SHA" --arg name "$title" --rawfile body "$WORK/notes.md" \
        "{tag_name: \$tag, target_commitish: \$sha, name: \$name, body: \$body} + $2" > "$1" ||
        die "Could not write the release body."
}

# Checks release ID as installs see it: tag, title, note, files and attestations.
check_published() {
    tag_is_ready || die "Could not read tag $TAG."
    reload_release
    write_body "$WORK/wanted.json" '{}'
    # Line endings and trailing blanks may change on the way through GitHub.
    jq -e --slurpfile wanted "$WORK/wanted.json" '
        def text: tostring | gsub("\r"; "") | sub("\\s+$"; "");
        .draft == false and .prerelease == false and .tag_name == $wanted[0].tag_name
        and (.name | text) == ($wanted[0].name | text) and (.body | text) == ($wanted[0].body | text)
    ' "$WORK/release.json" >/dev/null 2>&1 ||
        die "The published release has another tag, title or note than the commit, or is a prerelease."
    download_release "$WORK/published"
    cmd_verify "$WORK/published"
}

# Runs check_published. On failure it stops the run and leaves the release alone:
# what to do about a published release is the owner's decision.
require_published() {
    if (check_published); then return 0; fi
    die "THE PUBLISHED RELEASE $TAG FAILED ITS CHECK (the reason is above). Installs can already see it, and nothing was undone.
If the reason is only that GitHub could not be read, re-run the failed jobs: they check again.
Otherwise the owner should, now:
  1. Hide it from installs: gh release edit $TAG --repo $REPO --draft
  2. Find who changed the title, the note or a file, on the release page and in the account's security log.
  3. Release the next version. Never move the tag or reuse the number."
}

# Downloads the release's assets by id, so they belong to this very release.
download_release() {
    local dir="$1" name asset
    mkdir "$dir" || die "Could not create $dir."
    jq -e --arg a "$ZIP" --arg b "$SCRIPT" --arg c "$LIST" \
        '([.assets[].name] | sort) == ([$a, $b, $c] | sort)' "$WORK/release.json" >/dev/null 2>&1 ||
        die "The release for $TAG does not hold exactly $ZIP, $SCRIPT and $LIST."
    for name in "$ZIP" "$SCRIPT" "$LIST"; do
        asset=$(jq -r --arg n "$name" '.assets[] | select(.name == $n) | .id | numbers' "$WORK/release.json") || asset=""
        [[ "$asset" =~ ^[0-9]+$ ]] || die "GitHub returned no asset id for $name."
        gh api -H 'Accept: application/octet-stream' "$API/releases/assets/$asset" > "$dir/$name" ||
            die "Could not download $name."
    done
}

# check_files <dir>: exactly our three files, holding what the build job made.
check_files() {
    local dir="$1" name count
    [[ "${SUMS:-}" =~ $DIGEST_RE ]] || die "SUMS is not a SHA-256 digest."
    count=$(find "$dir" -mindepth 1 | wc -l | tr -d '[:space:]') || count=0
    for name in "$ZIP" "$SCRIPT" "$LIST"; do
        if [ ! -f "$dir/$name" ] || [ -L "$dir/$name" ]; then count=0; fi
    done
    [ "$count" -eq 3 ] || die "$dir does not hold exactly $ZIP, $SCRIPT and $LIST."
    [ "$(file_digest "$dir/$LIST")" = "$SUMS" ] || die "$LIST is not the one the build job made."
    (cd "$dir" && sha256 "$ZIP" "$SCRIPT") > "$WORK/expected" || die "Could not compute the digests."
    cmp -s "$WORK/expected" "$dir/$LIST" || die "$LIST does not match the files."
}

cmd_verify() {
    local dir="$1" name try
    check_files "$dir"
    [[ "${GITHUB_SHA:-}" =~ $SHA_RE ]] || die "GITHUB_SHA is not a full commit id."
    [ -n "${GITHUB_REF:-}" ] || die "GITHUB_REF is not set."
    for name in "$ZIP" "$SCRIPT" "$LIST"; do
        # A new attestation can take a few seconds to appear.
        for try in 1 2 3 4 5; do
            if gh attestation verify "$dir/$name" --repo "$REPO" --signer-workflow "$SIGNER" \
                --source-digest "$GITHUB_SHA" --source-ref "$GITHUB_REF" --deny-self-hosted-runners; then
                break
            fi
            [ "$try" -lt 5 ] || die "No valid attestation for $name."
            sleep 5
        done
    done
    say "Verified $ZIP, $SCRIPT and $LIST: digests and attestations."
}

# --- the tag -------------------------------------------------------------------------------------

# Succeeds when TAG is a plain tag on this commit, fails (1) when there is none
# yet or GitHub did not answer, and stops the run when it is anything else.
tag_is_ready() {
    if ! gh api "$API/git/ref/tags/$TAG" > "$WORK/tag.json" 2> "$WORK/tag.err"; then
        grep -q 'HTTP 404' "$WORK/tag.err" || say "Could not read tag $TAG: $(head -n 1 "$WORK/tag.err")"
        return 1
    fi
    jq -e --arg ref "refs/tags/$TAG" --arg sha "$GITHUB_SHA" \
        '.ref == $ref and .object.type == "commit" and .object.sha == $sha' "$WORK/tag.json" >/dev/null 2>&1 ||
        die "Tag $TAG does not point at $GITHUB_SHA. A published tag is never moved: release the next version."
}

wait_for_tag() {
    local try=0
    while ! tag_is_ready; do
        if [ "$try" -ge 120 ]; then
            die "No tag $TAG after 30 minutes, so nothing was published. Check the draft, create the tag, then re-run the failed jobs:
gh api $API/git/refs -f ref=refs/tags/$TAG -f sha=$GITHUB_SHA"
        fi
        [ "$try" -gt 0 ] || say "Waiting up to 30 minutes for tag $TAG on $GITHUB_SHA."
        try=$((try + 1))
        sleep 15
    done
}

# --- workflow commands --------------------------------------------------------------------------------

cmd_ci_build() {
    local dir="$1" prefix sums
    require_run
    prefix="Cortado-$VERSION"
    if [ "$MODE" = release ]; then
        check_release_commit
        check_newer or-equal
    else
        prefix="$prefix-dryrun"
    fi
    check_literals "$GITHUB_SHA"
    cmd_notes "$VERSION" "$GITHUB_SHA" > "$WORK/notes.md"
    cmd_build "$GITHUB_SHA" "$prefix" "$dir"
    sums=$(file_digest "$dir/$LIST") || sums=""
    [[ "$sums" =~ $DIGEST_RE ]] || die "Could not read $LIST."
    # Only a checked version, a checked run id and a hex digest reach this file.
    printf 'tag=%s\nsums=%s\n' "$EXPECTED_TAG" "$sums" >> "$GITHUB_OUTPUT" ||
        die "Could not write the job outputs."
}

cmd_draft() {
    local dir="$1" try
    require_write_run
    check_files "$dir"
    write_body "$WORK/body.json" '{draft: true, prerelease: false}'

    find_release
    case "$COUNT" in
        0)
            gh api --method POST "$API/releases" --input "$WORK/body.json" > "$WORK/release.json" ||
                die "Could not create the draft for $TAG."
            read_id
            ;;
        1)
            if is_published; then
                download_release "$WORK/published"
                cmd_verify "$WORK/published"
                say "$TAG is already published with these files. Nothing to do."
                return 0
            fi
            require_our_draft
            gh api --method PATCH "$API/releases/$ID" --input "$WORK/body.json" > "$WORK/release.json" ||
                die "Could not update the draft for $TAG."
            ;;
        *) die "Found $COUNT releases for $TAG. Look at them on GitHub before going on." ;;
    esac
    require_our_draft
    for try in 1 2 3; do
        if gh release upload "$TAG" --repo "$REPO" --clobber "$dir/$ZIP" "$dir/$SCRIPT" "$dir/$LIST"; then break; fi
        [ "$try" -lt 3 ] || die "Could not upload the files to the draft for $TAG."
        sleep 5
    done

    # The next jobs find the draft in this list, so a token that cannot see
    # drafts, or a second release for the tag, must fail here.
    for try in 1 2 3 4 5; do
        find_release
        if [ "$COUNT" -ge 1 ]; then break; fi
        [ "$try" -lt 5 ] || die "GitHub does not list the draft for $TAG. Look for it on the releases page."
        sleep 5
    done
    [ "$COUNT" -eq 1 ] || die "Found $COUNT releases for $TAG. Look at them on GitHub before going on."
    require_our_draft
    download_release "$WORK/drafted"
    cmd_verify "$WORK/drafted"
    say "The draft for $TAG is ready."
}

cmd_publish() {
    local try
    require_write_run
    [ "$MODE" = release ] || die "A dry run is never published."
    find_release
    [ "$COUNT" -eq 1 ] || die "Found $COUNT releases for $TAG, not one draft."
    if is_published; then
        require_published
        read_latest
        if version_lt "${LATEST#v}" "$VERSION"; then
            die "$TAG is published but $LATEST is still the latest. Run: gh release edit $TAG --repo $REPO --latest"
        fi
        say "$TAG is already published with these files. Nothing to do."
        return 0
    fi
    # Checked again after the wait. Here it saves waiting for a draft that cannot pass.
    require_our_draft
    wait_for_tag

    # The wait can be long, so check the draft as it is now.
    reload_release
    require_our_draft
    download_release "$WORK/final"
    cmd_verify "$WORK/final"
    check_newer
    # Everything again from the commit, so an edit to the draft's text is not published.
    write_body "$WORK/publish.json" '{draft: false, prerelease: false, make_latest: "true"}'
    gh api --method PATCH "$API/releases/$ID" --input "$WORK/publish.json" > "$WORK/release.json" ||
        die "GitHub refused to publish $TAG. The draft and the tag are in place: follow 'If the workflow fails' in the cortado-release skill."
    is_published || die "GitHub did not publish $TAG."
    require_published

    for try in 1 2 3 4 5 6 7 8 9 10 11 12; do
        read_latest
        if [ "$LATEST" = "$TAG" ]; then
            say "Published $TAG, now the latest release."
            return 0
        fi
        [ "$try" -eq 12 ] || sleep 5
    done
    die "$TAG is published but $LATEST is still the latest. Run: gh release edit $TAG --repo $REPO --latest"
}

cmd_discard_dry_run() {
    require_write_run
    [ "$MODE" = dry-run ] || die "Only a dry run discards its draft."
    find_release
    if [ "$COUNT" -eq 0 ]; then
        say "No draft for $TAG. Nothing to discard."
        return 0
    fi
    [ "$COUNT" -eq 1 ] || die "Found $COUNT releases for $TAG. Not deleting any."
    require_our_draft "Not deleting it."
    gh api --method DELETE "$API/releases/$ID" || die "Could not delete the dry-run draft for $TAG."
    say "Deleted the dry-run draft for $TAG."
}

main() {
    set -euo pipefail
    local command="${1:-}" dir="" root
    case "$command:$#" in
        build:4) dir="$4" ;;
        ci-build:2|draft:2|verify:2) dir="$2" ;;
        notes:2|notes:3|publish:1|discard-dry-run:1) ;;
        *) usage ;;
    esac
    case "$dir" in ''|/*) ;; *) dir="$PWD/$dir" ;; esac
    WORK=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/cortado-release.XXXXXX") || die "Could not create a temporary directory."
    trap 'rm -rf "$WORK"' EXIT
    # git archive and ls-tree see only the current directory's part of the tree.
    root=$(git rev-parse --show-toplevel) || die "Run this inside the Cortado repository."
    cd "$root" || die "Could not enter $root."
    case "$command" in
        build) cmd_build "$2" "$3" "$dir" ;;
        notes) cmd_notes "$2" "${3:-HEAD}" ;;
        verify) cmd_verify "$dir" ;;
        ci-build) cmd_ci_build "$dir" ;;
        draft) cmd_draft "$dir" ;;
        publish) cmd_publish ;;
        discard-dry-run) cmd_discard_dry_run ;;
    esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi

---
name: cortado-release
description: Use when cutting a Cortado release, choosing the major, minor or patch bump from what changed since the last release tag, landing the version bump, publishing the GitHub Release, confirming installs can see it, and optionally announcing it.
---

# cortado-release

One release: decide the number from the evidence, land it, publish it, confirm it is visible to
every install, and say so in a way that claims nothing the range does not contain.

Invoke `cortado-release` with no argument to analyse and propose a version. Pass a version
(`2.1.0`) to propose that one instead; the analysis still runs, so a disagreement is visible rather
than silent. Pass `--dry-run` to analyse, print the proposal and stop.

The work is split. This skill lands the version bump, checks the draft and creates the tag with the
owner's `gh` login. [`release.yml`](../../../.github/workflows/release.yml) builds and signs the
files, drafts the GitHub Release and, once the tag exists, publishes it. Its logic is in
`.github/scripts/release.sh`. The workflow never creates a tag, so nothing is published until the
owner's tag says so. Follow the "Versioning and Releases" contract in `AGENTS.md`.

## Prerequisites

- A checkout of `gcko/Cortado` with `origin` pointing at it, push access, and `gh` authenticated.
- `shellcheck`, `jq` and `bash` for the Pre-PR Checks.
- `shasum` or `sha256sum`, and `unzip`, to rebuild the release files and compare them.
- An admin login in `gh`: only repository admins may create `v*` tags.
- For the announcement only: a channel the owner names, a way to post to it, and the
  `humanizer:humanizer` skill. All optional. Missing them costs the announcement and nothing else.

If a prerequisite for the release itself is missing, stop before any write and say which.

## 1. Pre-flight

Answer all of these before looking at any diff. Any "no" stops the run.

```bash
git fetch --prune --tags origin
git switch main && git pull --ff-only origin main
git status --porcelain                    # must be empty
LAST=$(gh release view -R gcko/Cortado --json tagName --jq .tagName)
echo "last published release: ${LAST:-none}"
git ls-remote --tags --refs origin 'v*' | sed 's|.*refs/tags/||' | sort -V | tail -1   # must be the same tag
cat VERSION
```

**Start from the last published release.** A tag alone proves nothing: a release that failed after
tagging leaves a tag that no user ever got, and counting changes from it would drop them from the
next release's notes. If the two lines above differ, finish the unpublished one
([If the workflow fails](#if-the-workflow-fails)), or keep `$LAST` as it is and give this release a
number above both.

**Read tags from `origin`, never from `git tag -l`.** This clone can carry `v1.5.0` to
`v1.8.0` from pstuart/Barista. Those tags do not exist on `gcko/Cortado` and are not ancestors of
`main`, so a range built on one compares two unrelated histories. On 2026-11-22 `origin` had no
release tags at all.

**`$LAST` does not survive between shell invocations.** Every block below re-derives it and checks
it first. An empty `$LAST` turns `"$LAST"..HEAD` into `..HEAD`, which git reads as `HEAD..HEAD`:
zero commits, empty diffs, exit 0, exactly like a release with nothing in it.

- **The tree is clean and `main` is current.** The release is cut from `origin/main`.
- **`VERSION` equals `$LAST` without its `v`.** If it does not, a previous release is half
  finished: the bump merged but the Release was never published, or the reverse. Finish that one
  (step 6 on the existing number, or [If the workflow fails](#if-the-workflow-fails)) before
  starting another. With no tag on `origin`, this is the
  first release; see [The first release](#the-first-release).
- **The version literals agree.** `VERSION`, the README badge, the README "What's New" heading, the
  README footer, the newest `CHANGELOG.md` entry and the assertion in `tests/test_config_cli.sh` name
  one version:

  ```bash
  V=$(tr -d '[:space:]' < VERSION)
  grep -c "Version-$V-green" README.md                      # 1
  grep -c "^## What's New in v$V" README.md                 # 1
  grep -c "Cortado v$V - " README.md                         # 1
  grep -c "^## $V$" CHANGELOG.md                            # 1
  grep -cF "\"$V\" \"\$ver\"" tests/test_config_cli.sh      # 1
  ```

  Any 0 is drift; fix it in the release pull request and say so in the proposal.
- **`main` passes the Pre-PR Checks.** Run the local checks from `AGENTS.md` on `origin/main` in a
  clean worktree and keep their output for the proposal.

## 2. Gather the evidence

Commit census first, because it is cheap and frames everything else:

```bash
LAST=$(gh release view -R gcko/Cortado --json tagName --jq .tagName); [ -n "$LAST" ] || echo "STOP: no published release; see The first release"
git log --oneline "$LAST"..origin/main | grep -v 'chore(release)'
git log --format='%s' "$LAST"..origin/main | grep -v '^chore(release)' \
  | sed -E -e 's/^([a-z]+)(\([^)]*\))?!?:.*/\1/' -e t -e 's/.*/(unprefixed)/' \
  | sort | uniq -c | sort -rn
git diff --stat "$LAST"..origin/main | tail -1
```

Then the scan that decides the bump. Each section answers "can a person running Cortado see, set
or rely on something they could not before, or has something they relied on gone?":

```bash
R="$LAST..origin/main"
echo "# renamed files (the greps below see a renamed file as wholly new)"; git diff -M --name-status "$R" | grep -E '^R' || true
echo "# modules added or removed";    git diff -M --name-status "$R" -- modules/ | grep -E '^[AD]' || true
echo "# module registry";             git diff "$R" -- cortado.sh | grep -E '^[+-] +[a-z-]+\) +echo "module_' || true
echo "# config keys: defaults, documented options, reads"
git diff "$R" -- cortado.sh cortado.conf modules/ lib/ \
  | grep -E '^[+-]([A-Z][A-Z0-9_]+=|# +[A-Z][A-Z0-9_]+ +- |.*\$\{[A-Z][A-Z0-9_]+:-)' || true
echo "# project-config allowlist";    git diff "$R" -- cortado.sh lib/config-tui.sh | grep -E '^[+-].*[A-Z_]+\*?=\*\|' || true
echo "# installer flags";             git diff "$R" -- install.sh | grep -E '^[+-] +--[a-z-]+(\|[^)]*)?\)' || true
echo "# cortado config options";      git diff "$R" -- lib/config-tui.sh | grep -E '^[+-] +--[a-z-]+(\|[^)]*)?\)' || true
echo "# files and paths it owns";     git diff "$R" -- cortado.sh install.sh modules/ lib/ | grep -E '^[+-][^#]*(CLAUDE_CONFIG_DIR|CLAUDE_DIR|CACHE_DIR)[^ ]*/[A-Za-z._-]+' || true
echo "# payload fields read (jq paths)"
git diff "$R" -- cortado.sh modules/ | grep -vE '^[+-] *#' | grep -E "^[+-].*(^|[ ('|])\.[a-z][a-z_]+(\.[a-z_]+)*" || true
echo "# dependency floor";            git diff "$R" -- cortado.sh install.sh modules/ lib/ | grep -E '^[+-].*(command -v|BASH_VERSINFO|declare -A|mapfile|readarray)' || true
```

Read what comes back. A census line is evidence; a diff hunk is the fact.

Three things these greps were tuned against, on Cortado's own history:

- **Config keys hide in three shapes.** A key can arrive as a default (`KEY=` in `cortado.conf`), as
  a documented option in a module header (`#   MODEL_SHOW_THINKING - ...`), or only as a read
  (`${MODEL_SHOW_THINKING:-false}`). The thinking-and-effort segment (`d317e55`) added two keys in
  the second and third shapes and none in the first; a `KEY=`-only grep scanned it clean.
- **Payload paths sit inside multi-line `jq` programs**, so the field grep matches `.name` paths
  anywhere on a line, not only inside a quoted one-liner.
- **A renamed file reads as wholly new.** The pathspec names only the new path, so the rename
  commit (`7503194`) showed the entire module registry as added. When the first section lists a
  rename, diff the pair directly: `git diff -M "$R" -- barista.sh cortado.sh`.

## 3. Classify the bump

Cortado is past `1.0.0`, so semver applies in full. **The rule is the surface, not the commit
type.** A `feat:` prefix is how the author felt about the change.

**Major** when something a person relied on stops working without them doing anything: a module, a
config key or a `cortado config` option removed or renamed; a key whose meaning or default changed
in a way that alters an existing line; a file Cortado reads or writes moving (`$CLAUDE_CONFIG_DIR`
paths, the install directory); an installer flag removed; a raised dependency floor (Bash, `jq`,
`bc`). A migration that carries users across (as `7503194` did for `barista.conf`) softens a major;
it does not make it a minor.

**Minor** when a person can see, set or run something new and nothing they relied on changed: a new
module or segment, a new config key, a new theme, a new installer or `cortado config` option, a
newly rendered payload field.

**Patch** when every change corrects behaviour that already shipped, or is invisible to someone
running the statusline: fixes, tests, docs, refactors. Twenty fixes are still a patch.

**Run the breaking-change scan regardless of the number.** Every grep in step 2 prints removals
alongside additions, and the `-` lines are the breaking half. `BREAKING CHANGE` and the `!` suffix
are welcome but not reliable: a break does not announce itself in commit metadata, so the scan is
the detector.

## 4. Propose, and stop

A published release is visible to every install's update check within a day, and a tag that
installs have fetched cannot be taken back. So print the proposal and wait for an explicit yes.
Never release on an inferred approval.

The proposal carries:

1. The range (`$LAST..origin/main`) and the commit count with `chore(release)` excluded.
2. The census.
3. The classification, with the specific evidence that decided it. "Minor, because `modules/model.sh`
   reads `.effort` and adds `MODEL_SHOW_THINKING`" is a reason. "Minor, 4 feats" is a count.
4. Anything the breaking-change scan found, or an explicit "nothing".
5. The Pre-PR Checks output for `origin/main`.
6. The proposed version, proven free:

   ```bash
   VERSION=<the proposed number>
   git ls-remote --tags origin "refs/tags/v$VERSION"   # must print nothing
   gh release view "v$VERSION" -R gcko/Cortado         # must fail: release not found
   ```
7. The draft release note (step 6.5's shape), so the owner approves text they have read. It becomes
   the `CHANGELOG.md` section, and the workflow publishes that section as the note.
8. The question: cut it, and separately, should it be announced afterwards, and where? Say that a yes
   covers the merge, and the tag once the draft passes the checks in step 6.

## 5. Land the version bump

```bash
VERSION=<the number the owner just approved>
PREV=$(tr -d '[:space:]' < VERSION)
git switch -c "release/v$VERSION" origin/main
printf '%s\n' "$VERSION" > VERSION
sed -i '' "s/Version-$PREV-green/Version-$VERSION-green/" README.md
sed -i '' "s/^\*Cortado v$PREV - /*Cortado v$VERSION - /" README.md
sed -i '' "s/\"$PREV\" \"\$ver\"/\"$VERSION\" \"\$ver\"/" tests/test_config_cli.sh
```

`sed -i ''` is the macOS form; on Linux drop the `''`. Then write the release history. Add a
`## $VERSION` section to `CHANGELOG.md`, above the newest entry, holding the approved release note:
the workflow publishes exactly this section. In the README, replace the
`## What's New in v$PREV 🆕` section with `## What's New in v$VERSION 🆕` holding the same claims,
and keep its link to the changelog: the README shows only the latest release. Re-run the step 1
literal check against `$VERSION` (every count 1), run the Pre-PR Checks, and open the pull request:

```bash
git commit -am "chore(release): v$VERSION"
.github/scripts/release.sh notes "$VERSION"     # the note as it will be published
git push -u origin "release/v$VERSION"
gh pr create --title "chore(release): v$VERSION" --body-file <notes with a ## Verification section>
```

The branch must be named exactly `release/v$VERSION`: the workflow releases nothing else.

A squash message that asks GitHub to skip CI would also skip the release. This must print 0:

```bash
gh pr view "release/v$VERSION" -R gcko/Cortado --json title,body,commits \
  | grep -ciE '\[(skip ci|ci skip|no ci|skip actions|actions skip)\]|skip-checks: *true'
```

Merge it with a squash once the owner's approval from step 4 covers it, and record the merge
commit. The merge starts the release workflow:

```bash
PR=$(gh pr view "release/v$VERSION" -R gcko/Cortado --json number,headRefOid --jq '"\(.number) \(.headRefOid)"')
gh api -X PUT "repos/gcko/Cortado/pulls/${PR% *}/merge" -f merge_method=squash -f sha="${PR#* }" \
  -f commit_title="chore(release): v$VERSION (#${PR% *})"
SHA=$(gh pr view "release/v$VERSION" -R gcko/Cortado --json mergeCommit --jq .mergeCommit.oid)
git switch main && git pull --ff-only origin main
git show "$SHA:VERSION"                         # must print $VERSION
```

`gh pr merge` refuses this merge ("base branch policy prohibits the merge"), because the `main`
ruleset lets only the owner's bypass update it. The call above uses that bypass, and merges only the
head that was checked. GitHub deletes the branch.

Merge nothing else to `main` until the tag exists: a later push cancels this commit's `ci.yml` run,
which step 6a needs. If that happened, re-run it with `gh run rerun <run id> -R gcko/Cortado`.

If anything merged to `main` while the proposal waited, `origin/main` now holds more than you
scanned. Re-run step 2 over the range up to `$SHA` before tagging; the approved number may no longer
be the right one.

## 6. Check the draft, tag it, and confirm it landed

The workflow's jobs are `build`, `attest`, `draft` and `publish`. `publish` waits up to 30 minutes for
the tag. If the checks below take longer, it fails without changing anything: create the tag, then
run `gh run rerun "$RUN" -R gcko/Cortado --failed`.

**a. Wait for the draft and for the checks on `main`.** `$VERSION` and `$SHA` come from step 5. Like
`$LAST`, they and `$RUN` do not survive between shell invocations: set them again in each block.

```bash
RUN=$(gh run list -R gcko/Cortado --workflow release.yml --event push --commit "$SHA" --json databaseId --jq '.[0].databaseId')
gh run view "$RUN" -R gcko/Cortado --json jobs --jq '.jobs[] | "\(.name): \(.status) \(.conclusion)"'
gh run list -R gcko/Cortado --workflow ci.yml --event push --commit "$SHA" --json status,conclusion
```

Go on when `build`, `attest` and `draft` say `completed success`, and the `ci.yml` run does too. An
empty `$RUN` a minute after the merge means the workflow did not start: see
[If the workflow fails](#if-the-workflow-fails).

**b. Check the draft against your own build of the same commit.** `release.sh build` gives the same
bytes on every machine, so a difference means the draft is not this commit. `verify` checks the
digests and the build provenance attestation of each file.

```bash
(
  set -e
  check=$(mktemp -d)
  trap 'rm -rf "$check"' EXIT
  .github/scripts/release.sh build "$SHA" "Cortado-$VERSION" "$check/local"
  mkdir "$check/draft"
  gh release download "v$VERSION" -R gcko/Cortado --dir "$check/draft"
  for f in Cortado-source.zip get-cortado.sh SHA256SUMS; do cmp "$check/local/$f" "$check/draft/$f"; done
  SUMS=$(shasum -a 256 < "$check/local/SHA256SUMS" | cut -d' ' -f1) \
    GITHUB_SHA="$SHA" GITHUB_REF=refs/heads/main .github/scripts/release.sh verify "$check/draft"
  gh release view "v$VERSION" -R gcko/Cortado --json isDraft,name,body --jq '"draft: \(.isDraft)\n\(.name)\n\n\(.body)"'
)
```

It must exit 0, say `draft: true`, and show the approved note. On Linux use `sha256sum` for
`shasum -a 256`. If any check fails, do not tag.

**c. Create the tag.** This is the publication: the workflow publishes within about 15 seconds of
seeing it, with the title and note from the commit, then checks the published release. The full SHA
matters, because a tag cannot be moved afterwards.

```bash
gh api repos/gcko/Cortado/git/refs -f ref="refs/tags/v$VERSION" -f sha="$SHA"
gh run watch "$RUN" -R gcko/Cortado --exit-status
```

**d. Confirm that it landed.**

```bash
git ls-remote --tags origin "refs/tags/v$VERSION"                          # exists
git fetch --tags origin && git rev-parse "v$VERSION^{commit}"              # equals $SHA
gh release view "v$VERSION" -R gcko/Cortado --json tagName,url,isDraft     # isDraft false
gh api repos/gcko/Cortado/releases/latest --jq .tag_name                   # v$VERSION
curl -fsLo /dev/null -w '%{http_code}\n' \
  https://github.com/gcko/Cortado/releases/latest/download/get-cortado.sh   # 200: the docs' link works
(
  cd "$(mktemp -d)" && gh release download "v$VERSION" -R gcko/Cortado --pattern Cortado-source.zip &&
    gh attestation verify Cortado-source.zip --repo gcko/Cortado \
      --signer-workflow gcko/Cortado/.github/workflows/release.yml \
      --source-ref refs/heads/main                                           # exit 0
)
```

The `releases/latest` line is what every install's `update` module and `./install.sh --check-update` read.

If the Release published but `releases/latest` names an older tag, the new one was published as a
prerelease or with `--latest=false`; fix it with `gh release edit "v$VERSION" --latest`.

`install.sh --update` and `get-cortado.sh` read only the `Cortado-source.zip` line of `SHA256SUMS`.
The `get-cortado.sh` line lets a reader check the script before running it
(`tests/test_get_cortado.sh` proves both accept it).

### If the workflow fails

Read the failed job first (`gh run view "$RUN" -R gcko/Cortado --log-failed`). Every job can run again:
a draft is reused, and a published release with the same files is left alone. A draft is invisible to
installs, so there is no hurry.

| What happened | Do this |
|---|---|
| A network or GitHub error in any job | `gh run rerun "$RUN" -R gcko/Cortado --failed` |
| `publish` timed out waiting for the tag | Create the tag (step 6c), then the same re-run |
| No run started, or `build` refused the commit | Nothing exists on GitHub yet. Read why: the merge must come from `release/v$VERSION`, change `VERSION`, and be newer than the latest release. A fix on `main` cannot restart it, because only the merge that changes `VERSION` does. Use the manual route, or land the fix and release the next version |
| `draft` says the release is not this workflow's draft | Someone made or changed a release for this tag. Look at it with the owner before going on |
| The draft is good and tagged, but GitHub refused to publish it | Run step 6b again, right before publishing: the draft may have changed since the first check. If it passes, publish at once as the owner: `gh release edit "v$VERSION" -R gcko/Cortado --draft=false --latest`. Then re-run the failed jobs, which check the published release, and do step 6d |
| `publish` says the published release failed its check | Installs can already see it, and the workflow undoes nothing. If GitHub could not be read, re-run the failed jobs. If a file, the title or the note differs, tell the owner at once. With their yes, hide it with `gh release edit "v$VERSION" -R gcko/Cortado --draft`, find out who changed it, and release the next version |
| The tag is on the wrong commit | Never move it. Release the next version |

### The manual route

Use this only when the workflow cannot finish and the owner agrees to publish without it. It builds
the same files here. Without a successful `attest` job they carry no provenance attestation, so remove
the note's "Check where it came from" section, and tell the owner.

Stop the workflow first, so that two publishers never race, and look for what it left:

```bash
gh run cancel "$RUN" -R gcko/Cortado                       # skip it if the run has ended
gh release view "v$VERSION" -R gcko/Cortado --json isDraft,assets,author
```

If a draft is there and passes step 6b, tag it (the first command of step 6c), run step 6b once more,
and at once publish it with the `gh release edit` line above. Then run step 6b a last time: it must
pass again and say `draft: false`. If the draft fails step 6b, delete the draft with the owner's yes
(`gh release delete "v$VERSION" -R gcko/Cortado`, never with `--cleanup-tag`).

Look at the tag before creating a release, because GitHub ignores `--target` when the tag exists:

```bash
git ls-remote --tags origin "refs/tags/v$VERSION"        # nothing, or exactly $SHA
```

If it names another commit, stop and release the next version.

With no release left for the tag, write the note to a file with
`.github/scripts/release.sh notes "$VERSION" "$SHA"`, edit it as above, show it to the owner, then:

```bash
(
  set -e
  assets=$(mktemp -d)
  trap 'rm -rf "$assets"' EXIT
  .github/scripts/release.sh build "$SHA" "Cortado-$VERSION" "$assets/local"
  gh release create "v$VERSION" "$assets/local/Cortado-source.zip" "$assets/local/SHA256SUMS" \
    "$assets/local/get-cortado.sh" \
    -R gcko/Cortado --target "$SHA" --title "Cortado v$VERSION" --notes-file "<the approved note>"
  mkdir "$assets/downloaded"
  gh release download "v$VERSION" -R gcko/Cortado --dir "$assets/downloaded"
  for f in Cortado-source.zip get-cortado.sh SHA256SUMS; do cmp "$assets/local/$f" "$assets/downloaded/$f"; done
)
```

`--target` with a full SHA creates the tag on that commit. The files are attached in the creation
command, so GitHub CLI uploads them before it publishes. Every `cmp` must exit zero. Then do step 6d;
its attestation line passes only if the `attest` job succeeded.

### Rehearse the workflow

A manual run is always a dry run. Do one after any change to `release.yml` or `release.sh`, from `main`:

```bash
gh workflow run release.yml -R gcko/Cortado --ref main
gh run list -R gcko/Cortado --workflow release.yml --event workflow_dispatch --limit 1
gh release list -R gcko/Cortado          # afterwards: no v0.0.0-dryrun draft is left
```

It builds, signs, drafts under the tag name `v0.0.0-dryrun.<run id>`, downloads and verifies the draft,
then deletes it. It creates no tag and leaves one public attestation, for a zip whose folder is named
`Cortado-X.Y.Z-dryrun`. It does not cover the pull request check, the tag wait or the publication. A
run from any other branch only builds.

### The first release

With no release tag on `origin` there is no range for step 2 to diff. Say so in the proposal and
build the evidence from what `gcko/Cortado` has shipped since it became its own project: the rename
(`7503194`, which moved every path and so makes the first release a major) and the merged pull
requests (`gh pr list -R gcko/Cortado --state merged`). The release note's upgrade section must
cover the move from Barista: `docs/migrating-from-barista.md` is the source.

## 6.5 Write the release note for a person

`--generate-notes` produces a list of merged pull request titles. That is a changelog, not a
release note, and a reader who did not follow the work learns nothing from it. Write the note by
hand as the `## X.Y.Z` section of `CHANGELOG.md`, with `###` for any subheading. The workflow adds how
to upgrade and how to check the files' provenance. Keep this order:

1. What changed for someone using the statusline, as two to four plain claims, each one sentence of
   what they can now see or set and, where useful, the pull request that did it.
2. Anything the breaking-change scan found, and what the reader has to do about it.
3. How to upgrade, only when it takes more than the commands the workflow adds.
4. What did not change, when a reader might reasonably wonder.

Never promise something the release did not ship. Every claim must trace to a commit in the range:
check each sentence against the log and delete anything you cannot point at.

## 7. Announce it, if asked

Only after step 6 confirms the Release exists. Announcing a release that has not published is worse
than not announcing.

Write for a person: the version, the one or two things worth knowing, anything breaking, and the
Release URL. If nothing in the range is worth a reader's attention, say that in a line.

Then invoke `humanizer:humanizer` on the draft. If that skill is not installed, apply the standard
by hand from the [`sync-docs` skill's "Voice and tone" section](../sync-docs/SKILL.md#voice-and-tone).

Resolve the channel at run time from the owner's answer, show the owner the final text and the
channel, and send only on an explicit yes. Report the message link back.

## Hard rules

Never change `VERSION` or its literals outside a `release/v*` pull request.

Never publish without an explicit yes in this run. Approval for a previous release is not approval
for this one.

Never create the tag before step 6b passes. The tag publishes the release.

Never read the last release from local tags.

Never announce before `gh api repos/gcko/Cortado/releases/latest` names the new tag.

Never put a claim in the note that is not in the commit range.

Never reuse a number or move a published tag. A wrong release is superseded by the next one.

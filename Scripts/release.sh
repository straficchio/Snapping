#!/bin/zsh
# Release an integration branch end to end.
#
#   Scripts/release.sh 1.7            # push, squash, tag, build, sign, publish
#   Scripts/release.sh 1.7 --dry-run  # print the plan, change nothing
#   Scripts/release.sh 1.7 --resume   # finish an existing tag (CI fix, retry)
#
# The branch name is the version: branch 1.7 becomes tag v1.7, and the script
# refuses to run if the bundle version is not 1.7. The squash commit's body
# lists the branch's commit subjects, one per line. The git steps are followed
# by Scripts/publish_release.sh, which downloads the CI artifact, signs it with
# the Developer ID certificate, notarizes and staples it, and publishes the
# release.
#
# Prerequisites: a clean worktree, the Developer ID certificate in the login
# keychain, notary credentials in the keychain profile (default snapping-notary)
# and gh authenticated for the repository.
set -euo pipefail
cd "$(dirname "$0")/.."

BRANCH=""
RESUME=0
DRY_RUN=0
for arg in "$@"; do
    case "$arg" in
        --resume)  RESUME=1 ;;
        --dry-run) DRY_RUN=1 ;;
        --*)       echo "Unknown option: $arg" >&2; exit 1 ;;
        *)
            if [[ -n "$BRANCH" ]]; then
                echo "usage: $0 <branch> [--resume] [--dry-run]" >&2
                exit 1
            fi
            BRANCH="$arg"
            ;;
    esac
done
if [[ -z "$BRANCH" ]]; then
    echo "usage: $0 <branch> [--resume] [--dry-run]" >&2
    exit 1
fi
if ! printf '%s' "$BRANCH" | grep -Eq '^[0-9]+\.[0-9]+(\.[0-9]+)?$'; then
    echo "Branch must look like 1.7 or 1.7.1, not '$BRANCH'." >&2
    exit 1
fi
TAG="v$BRANCH"

for tool in git gh swift; do
    command -v "$tool" >/dev/null 2>&1 || { echo "$tool is not installed." >&2; exit 1; }
done
gh auth status >/dev/null 2>&1 || { echo "gh is not authenticated." >&2; exit 1; }

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1 || true)}"
if [[ -z "$IDENTITY" ]]; then
    echo "No Developer ID Application identity found; set SIGN_IDENTITY." >&2
    exit 1
fi

if [[ -n "$(git status --porcelain)" ]]; then
    echo "The worktree is not clean. Commit or stash first." >&2
    exit 1
fi
git fetch origin --tags --prune
git rev-parse --verify "refs/heads/$BRANCH" >/dev/null 2>&1 \
    || { echo "No local branch '$BRANCH'." >&2; exit 1; }

APP_VERSION="$(sed -n 's:.*<key>CFBundleShortVersionString</key>[[:space:]]*<string>\([^<]*\)</string>.*:\1:p' \
    Scripts/make_app.sh | head -1)"
FALLBACK_VERSION="$(sed -n 's/.*as? String ?? "\([^"]*\)".*/\1/p' \
    Sources/Snapping/AppInfo.swift | head -1)"
if [[ "$APP_VERSION" != "$BRANCH" ]]; then
    echo "Scripts/make_app.sh says $APP_VERSION, but the branch is $BRANCH." >&2
    exit 1
fi
if [[ -n "$FALLBACK_VERSION" && "$FALLBACK_VERSION" != "$BRANCH" ]]; then
    echo "AppInfo.swift falls back to $FALLBACK_VERSION, but the branch is $BRANCH." >&2
    exit 1
fi

if (( RESUME )); then
    git rev-parse --verify "refs/tags/$TAG" >/dev/null 2>&1 \
        || { echo "No tag $TAG to resume." >&2; exit 1; }
    if [[ "$(git rev-parse "$TAG^{commit}")" != "$(git rev-parse main)" ]]; then
        echo "Tag $TAG does not point at main; retag it first." >&2
        exit 1
    fi
    if ! git merge-base --is-ancestor main origin/main \
            && ! git merge-base --is-ancestor origin/main main; then
        echo "main and origin/main have diverged; reconcile before resuming." >&2
        exit 1
    fi
    if git merge-base --is-ancestor main origin/main \
            && [[ "$(git rev-parse main)" != "$(git rev-parse origin/main)" ]]; then
        echo "origin/main has moved past $TAG; reconcile before resuming." >&2
        exit 1
    fi
else
    if git rev-parse --verify "refs/tags/$TAG" >/dev/null 2>&1; then
        echo "Tag $TAG already exists; use --resume to finish it." >&2
        exit 1
    fi
    if ! git merge-base --is-ancestor main origin/main; then
        echo "main has commits that are not on origin/main; reconcile before releasing." >&2
        exit 1
    fi
    AHEAD="$(git rev-list --count "main..$BRANCH")"
    if (( AHEAD == 0 )); then
        echo "Branch $BRANCH has nothing that main lacks." >&2
        exit 1
    fi
fi

BASE_SHA="$(git rev-parse --short main)"
BRANCH_SHA="$(git rev-parse --short "$BRANCH")"
echo "Release $BRANCH -> $TAG"
echo "  branch  $BRANCH at $BRANCH_SHA"
echo "  base    main at $BASE_SHA"
echo "  signing $IDENTITY"

if (( DRY_RUN )); then
    if (( RESUME )); then
        echo "  steps   push main and $TAG; wait for Build; sign, notarize, publish"
    else
        echo "  steps   push $BRANCH; squash onto main; tag $TAG; push main and tag;"
        echo "          wait for Build; sign, notarize, publish"
    fi
    echo "Dry run: nothing was changed."
    exit 0
fi

if (( RESUME )); then
    echo "Resuming $TAG…"
    git checkout main
    git push origin main
    git push origin "$TAG"
else
    echo "Running tests…"
    swift test

    echo "Pushing $BRANCH…"
    git push origin "$BRANCH"

    echo "Squashing $BRANCH onto main…"
    git checkout main
    git merge --ff-only origin/main
    if ! git merge --squash "$BRANCH"; then
        echo "Squash merge failed; resolve or abort it (git merge --abort), then rerun." >&2
        exit 1
    fi
    if git diff --cached --quiet; then
        echo "Nothing staged after the squash." >&2
        exit 1
    fi
    # Keep the integration branch's summary in the squash commit body, one
    # subject per line, so the release commit is not just its title.
    COMMIT_BODY="$(git log --reverse --no-merges --format='%s' "main..$BRANCH")"
    if [[ -n "$COMMIT_BODY" ]]; then
        git commit -m "Snapping $BRANCH" -m "$COMMIT_BODY"
    else
        git commit -m "Snapping $BRANCH"
    fi

    echo "Tagging $TAG…"
    git tag -a "$TAG" -m "Snapping $BRANCH"
    git push origin main
    git push origin "$TAG"
fi

TAG_SHA="$(git rev-parse "$TAG^{commit}")"
echo "Waiting for the Build workflow for $TAG ($TAG_SHA)…"
DEADLINE=$((SECONDS + 2700))
RUN_ID=""
while (( SECONDS < DEADLINE )); do
    RUN_LINE=""
    if ! RUN_LINE="$(gh run list --workflow build.yml --limit 50 \
            --json databaseId,headBranch,headSha,status,conclusion \
            --jq ".[] | select(.headBranch == \"$TAG\" and .headSha == \"$TAG_SHA\") | [.databaseId, .status, .conclusion] | @tsv" \
            2>/dev/null | head -1)"; then
        RUN_LINE=""
    fi
    if [[ -n "$RUN_LINE" ]]; then
        read -r RUN_ID STATUS CONCLUSION <<< "$RUN_LINE"
        case "$CONCLUSION" in
            success) break ;;
            failure|cancelled|timed_out|startup_failure)
                echo "Build $RUN_ID finished as $CONCLUSION:" >&2
                gh run view "$RUN_ID" --json url --jq .url >&2 || true
                echo "Fix the problem, retag, then rerun with --resume." >&2
                exit 1
                ;;
        esac
    fi
    sleep 10
done
if (( SECONDS >= DEADLINE )); then
    echo "Timed out waiting for the Build workflow." >&2
    exit 1
fi
echo "Build $RUN_ID succeeded."

Scripts/publish_release.sh "$TAG"

cat <<EOF

Next: close the cycle.
  git branch -D $BRANCH
  git push origin --delete $BRANCH
  git checkout -b <next version>
  # bump the version in Scripts/make_app.sh, AppInfo.swift and README.md
EOF

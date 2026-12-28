#!/usr/bin/env bash
# Creates the GitHub environments `test` and `production` used by
# .github/workflows/deploy-servers.yml and puts a placeholder into every
# secret the workflow reads. Afterwards, replace each placeholder with the real
# value under Settings → Environments (or with `gh secret set NAME --env ENV`).
#
# Needs the GitHub CLI, logged in as the repository owner (`gh auth login`).
# Safe to run again: environments are updated in place and secrets that
# already exist are left alone.
#
#   bash scripts/setup-deploy-environments.sh

set -euo pipefail

REPO="${REPO:-lucienkerl/mdb-esp32-cashless}"
PLACEHOLDER="CHANGE_ME"

command -v gh >/dev/null || { echo "gh (GitHub CLI) is not installed"; exit 1; }
gh auth status >/dev/null 2>&1 || { echo "Run 'gh auth login' first"; exit 1; }

owner_id=$(gh api user --jq .id)

create_env() {
    local env="$1" reviewers="$2"
    gh api -X PUT "repos/$REPO/environments/$env" --input - >/dev/null <<EOF
{
  "reviewers": $reviewers,
  "prevent_self_review": false,
  "deployment_branch_policy": { "protected_branches": false, "custom_branch_policies": true }
}
EOF
    # Only main may deploy. 422 = the policy already exists.
    gh api -X POST "repos/$REPO/environments/$env/deployment-branch-policies" \
        -f name=main -f type=branch >/dev/null 2>&1 || true
    echo "✔ environment $env"
}

placeholder_secrets() {
    local env="$1"; shift
    local existing
    existing=$(gh secret list --repo "$REPO" --env "$env" --json name --jq '.[].name' 2>/dev/null || true)
    for name in "$@"; do
        if grep -qx "$name" <<<"$existing"; then
            echo "  · $env/$name exists, left alone"
        else
            gh secret set "$name" --repo "$REPO" --env "$env" --body "$PLACEHOLDER"
            echo "  + $env/$name = $PLACEHOLDER"
        fi
    done
}

create_env test '[]'
placeholder_secrets test \
    TS_OAUTH_CLIENT_ID TS_OAUTH_SECRET SSH_PRIVATE_KEY SSH_KNOWN_HOSTS SSH_HOST SSH_USER DEPLOY_DIR

# Production waits for the owner's approval ("Review deployments") before it runs.
create_env production "[{\"type\":\"User\",\"id\":$owner_id}]"
placeholder_secrets production \
    SSH_PRIVATE_KEY SSH_KNOWN_HOSTS SSH_HOST SSH_USER DEPLOY_DIR

cat <<EOF

Done. Now replace every $PLACEHOLDER value:
  https://github.com/$REPO/settings/environments
Optional: add SSH_PORT to an environment whose SSH port is not 22.
See docs/deploy-servers.md for what goes into each secret.
EOF

# GitHub automation

## Agentic workflow upgrades

`renovate-gh-aw.yml` upgrades agentic workflows on the `renovate/gh-aw` pull
request. Configure the repository secret `GH_AW_UPGRADE_TOKEN` with a
fine-grained personal access token that has Contents and Workflows read/write
access. The token must be able to update the Renovate branch. Rotate it before
it expires.

The workflow requires the same release tag in `github/gh-aw-actions` and
`github/gh-aw`. It verifies the action tag and CLI release checksum, then runs
the matching CLI without self-upgrading. If verification or compilation fails,
the pull request needs manual attention. Its signed upgrade commit modifies
Renovate's branch, so Renovate normally stops updating that branch.

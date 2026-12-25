# Security policy

## Report a vulnerability privately

Do not report a security problem in a public issue, a pull request or a discussion. Report it through GitHub's private vulnerability reporting:

**https://github.com/gcko/Cortado/security/advisories/new**

Only the maintainers can see the report until it is fixed and published.

Include:

- The Cortado version (`cortado version`) and your OS.
- What the problem lets someone do, and what it needs first (a crafted config, a hostile payload, a changed file, a network position).
- The steps to reproduce it, or a proof of concept. Remove tokens, credentials and personal paths from anything you attach.
- Whether you have shared the problem with anyone else.

## Supported versions

Only the latest release is supported. Fixes go into a new release, so update with `cortado update` (or `brew upgrade cortado`) before you report a problem that you cannot reproduce on the latest version.

## Scope

These parts of Cortado are in scope:

- The installer (`install.sh`, `get-cortado.sh`) and what it downloads, verifies and writes.
- Config parsing: `cortado.conf`, the user and project configs, and the permission checks that decide which configs are read.
- Credential handling, including the Claude Code credentials file that the rate-limits module reads.
- Network calls: the rate-limits API, weather, the update check and the installer's downloads.

Problems in Claude Code itself, in other tools that Cortado calls, or in a module you wrote yourself are outside this policy. Report those to their own projects.

## Response

The maintainers will read every report. This project makes no promise about how fast it will respond or fix a problem.

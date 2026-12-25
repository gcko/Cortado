# Contributing to Cortado

Thanks for looking at Cortado. This page covers how to report a problem, how to set up a checkout, and how a change gets merged. The contributor rules themselves live in [AGENTS.md](AGENTS.md), which every contributor and coding agent follows.

Windows is not supported. Cortado runs on macOS and Linux (including WSL).

## Report a bug or suggest a feature

- **Bug:** open an issue with the [bug report form](https://github.com/gcko/Cortado/issues/new?template=bug_report.yml). It asks for the `cortado version` output, your OS and terminal, and the `cortado doctor` output.
- **Feature:** open an issue with the [feature request form](https://github.com/gcko/Cortado/issues/new?template=feature_request.yml). Describe the problem first, then the change you would like.
- **Security problem:** do not open a public issue. Follow [SECURITY.md](SECURITY.md).

Search the existing issues first. A short, specific report with the steps to reproduce gets acted on fastest.

## Set up a checkout

1. Clone the repository and enter it:

   ```bash
   git clone https://github.com/gcko/Cortado.git
   cd Cortado
   ```

2. Install the tools:
   - `jq` (required). On macOS: `brew install jq`.
   - `shellcheck` (for linting). On macOS: `brew install shellcheck`.
   - `perl` and `bc` ship with macOS. `bc` is only used by the optional temperature module.

Cortado is Bash 3.2 compatible, because macOS ships that version. Test with `/bin/bash`, not a newer Bash from Homebrew.

## Run the tests and a sandboxed render

Run every regression suite, in parallel:

```bash
/bin/bash tests/run-suites.sh
```

Run one suite on its own by passing its name, for example `/bin/bash tests/test_utils.sh`.

To see what the statusline prints for a sample payload, render it into a throwaway config directory:

```bash
echo '{"workspace":{"current_dir":"'"$PWD"'"},"model":{"display_name":"Test"},"context_window":{"context_window_size":200000,"current_usage":{"input_tokens":10000}}}' \
  | CLAUDE_CONFIG_DIR="$(mktemp -d)" /bin/bash ./cortado.sh
```

Never point `CLAUDE_CONFIG_DIR` at your real `~/.claude` while you test. A render writes a cache there, and the Barista migration copies settings on first run.

## Pull request flow

1. Branch from `origin/main`. Do not commit to `main`.
2. Write a failing test first, then the change.
3. Run the checks in [Pre-PR Checks](AGENTS.md#pre-pr-checks) and paste their output into the pull request.
4. Open the pull request. Title it with what it ships, in one plain sentence. Put `Closes #N` in the body for each issue it finishes. The pull request template lists the rest.
5. Pull requests are squash-merged.

Contributors do not edit `VERSION`, the README version badge or `CHANGELOG.md`. Maintainers change them in a release. See [PR Workflow](AGENTS.md#pr-workflow).

## Adding a module

A module is one file in `modules/` with a header that the installer, the renderer and the config catalog all read. The steps and the header fields are in [Adding a New Module](AGENTS.md#adding-a-new-module). To write a module that stays in your own `cortado-modules/` folder, see [docs/custom-modules.md](docs/custom-modules.md).

# .zshenv — sourced by ALL zsh invocations (login, interactive, non-interactive, scripts).
# Keep this minimal: only env that must be present everywhere, incl. cron and tool-call shells.

# rust/cargo toolchain on PATH for non-interactive shells
if [ -f "$HOME/.cargo/env" ]; then
    . "$HOME/.cargo/env"
fi

# Age-encrypted secrets (GITHUB_PAT_HOME/WORK/SERVICE, GH_TOKEN, etc.) as env
# vars. ~24ms, negligible even run on every shell. Needed everywhere (not just
# .zshrc) so persona wrappers like ~/bin/gh actually resolve their tokens in
# non-interactive/agent shells, not just interactive ones.
eval "$(manifest -C ~/repos/scottidler/keep/manifest.yml secrets env)"

# gws default persona = work (scott.idler@tatari.tv); gws-home overrides explicitly.
# Set here (not .zshrc) so the bare `gws` command resolves in non-interactive shells too.
export GOOGLE_WORKSPACE_CLI_CONFIG_DIR="$HOME/.config/gws/work"

# gh persona switch lives in ~/bin/gh (HOME/bin/gh), a wrapper ahead of
# /usr/bin/gh on PATH: tatari-tv/ = work, everything else = home. It replaced a
# zsh function that only typed commands saw; subprocess callers (the pr plugin,
# bump) ran /usr/bin/gh directly as the ambient work token. GH_PERSONA forces a
# persona when cwd and target org diverge, e.g. `gh-work api repos/tatari-tv/x`
# from a scratch dir. Full rationale: rules/secrets.md
# (~/repos/.claude/rules/secrets.md), "GitHub: pick the token by repo org".
function gh-work() { GH_PERSONA=work gh "$@" }
function gh-home() { GH_PERSONA=home gh "$@" }

# mise shims on PATH everywhere - node/npm and any mise-installed CLI (e.g. the
# Pi agent, npm:@earendil-works/pi-coding-agent) must resolve in non-interactive
# shells too. Full `mise activate zsh` (cd-triggered version-switch hooks) stays
# interactive-only in .shell-exports.d/mise.env - only the shim PATH is needed here.
export MISE_HOME="${XDG_DATA_HOME:-$HOME/.local/share}/mise"
export MISE_DATA_DIR="$MISE_HOME"
export PATH="$MISE_HOME/bin:$PATH"

# ~/.local/bin on PATH everywhere - fabric lives there, and `sb borg eval` run
# over a non-interactive `ssh ripr.lan` shelled out to it and failed to spawn
# (2026-10-19). The borg/cortex units set it in their own PATH; this matches them.
export PATH="$HOME/.local/bin:$PATH"

# sccache wrapper for cargo builds - otto ci / cargo build run directly by an
# agent (not through an interactive shell) still need the compiler cache.
# Requires sandbox.network.allowAllUnixSockets in ~/.claude/settings.json: the
# Claude sandbox otherwise denies socket(AF_UNIX) and every cargo run dies EPERM.
if hash sccache 2>/dev/null; then
    export RUSTC_WRAPPER=$(which sccache)
    export SCCACHE_SERVER_PORT=4227
fi

# Never write __pycache__/*.pyc anywhere. Keeps source/skill dirs clean; the
# import-speed cost is negligible for the short-lived scripts run here.
export PYTHONDONTWRITEBYTECODE=1

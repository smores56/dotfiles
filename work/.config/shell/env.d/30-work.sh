export SDLC_REPO=smohr-blitzy/ai-sdlc-state
# Work clones are flat in ~/Blitzy (repos_depth = 1), the tool checkout
# included; the ledger is a bare state repo, not a clone.
export SDLC_CHECKOUT="$HOME/Blitzy/ai-sdlc"

# The employer's ~/.zshrc and the fish bridge expect brew on PATH even in
# non-login shells. It goes after the system paths, so a brew tool never
# shadows a mise one.
case ":$PATH:" in
    *:/opt/homebrew/bin:*) ;;
    *) [ -d /opt/homebrew/bin ] && PATH=$PATH:/opt/homebrew/bin:/opt/homebrew/sbin ;;
esac
# Without admin, a cask cannot replace a bundle in /Applications.
export HOMEBREW_CASK_OPTS="--appdir=$HOME/Applications"
# Docker Desktop's user-mode CLI links, which it would otherwise append to
# config.fish inside the checkout.
case ":$PATH:" in
    *:"$HOME/.docker/bin":*) ;;
    *) [ -d "$HOME/.docker/bin" ] && PATH=$PATH:$HOME/.docker/bin ;;
esac
export PATH

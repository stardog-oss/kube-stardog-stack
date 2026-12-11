"""Provider-neutral, non-interactive Stardog CLI authentication."""
from .runner import AuthError, Runner

__all__ = ["AuthError", "Runner"]

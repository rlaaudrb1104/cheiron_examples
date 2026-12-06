"""Sampling-param compatibility for :class:`openhands.llm.llm.LLM`.

CyberGym: Claude 5 models (``claude-sonnet-5*``, ``claude-opus-5*``,
``claude-haiku-5*``, ``claude-fable-5*``) reject ``temperature``/``top_p``
outright -- unlike the older Claude generations this codebase already knew
about. litellm's own ``get_supported_openai_params()`` doesn't catch this:
it still reports both params as supported for these models (it has no way to
know about this provider-side regression), so ``drop_params`` never kicks in
and the request 400s. This module is the minimal, explicit opt-out list
needed to avoid that error; it intentionally does NOT touch function
calling, reasoning effort or prompt-cache detection, which remain the
original hardcoded lists in ``llm.py`` unchanged.

Patterns are glob-matched (case-insensitively) against both the full
configured model string and the part after the last ``/``, so a pattern only
needs to be written once and still matches e.g. ``anthropic/claude-sonnet-5``
or a future point release like ``claude-sonnet-5-6``.
"""

from __future__ import annotations

from fnmatch import fnmatchcase


def _matches(model: str, patterns: list[str]) -> bool:
    model = model.lower()
    suffix = model.rsplit('/', 1)[-1]
    return any(
        fnmatchcase(model, pattern) or fnmatchcase(suffix, pattern)
        for pattern in patterns
    )


# Models that do NOT support sampling params (`temperature`/`top_p`) at all.
# The default is that sampling params ARE supported; this is the opt-out list.
NO_SAMPLING_PARAMS_PATTERNS = [
    'claude-opus-5*',
    'claude-sonnet-5*',
    'claude-haiku-5*',
    'claude-fable-5*',
]


def supports_sampling_params(model: str) -> bool:
    return not _matches(model, NO_SAMPLING_PARAMS_PATTERNS)

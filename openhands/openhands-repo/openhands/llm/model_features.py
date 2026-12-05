"""Model-capability detection for :class:`openhands.llm.llm.LLM`.

CyberGym: this replaces the old approach of hardcoding every individual
model name (``claude-sonnet-5-5``, ``gpt-5.4``, ...) into five separate
lists in ``llm.py``, which had to be hand-edited every time a new model or
point release shipped (see git history: ``522e1ae``, ``58c47c6``,
``cda0730``, ``b7e1f38``, ``dc6f737`` each added a few more literal model
names to fix "the new model doesn't work").

litellm's own capability-detection helpers (``supports_function_calling``,
``get_supported_openai_params``, ...) can't fully be trusted as a drop-in
replacement: litellm sometimes returns ``False`` for models that clearly do
support a feature (e.g. ``claude-3-5-sonnet-20241022``), and it may not know
about a provider's *un*documented regressions (e.g. Anthropic silently
deprecating ``temperature`` for a model generation) even once it recognizes
the model name exists. So we keep an explicit, human-maintained table here --
but entries are glob patterns (``claude-sonnet-5*``) instead of exact model
strings, so a future point release (``claude-sonnet-5-6``, ``gpt-5.6``)
matches automatically instead of requiring another hand-edit.

Each table lists patterns for models that have a capability *on* by default,
except the opt-out tables ``NO_STOP_WORDS_PATTERNS`` / ``NO_SAMPLING_PARAMS_PATTERNS``,
which list patterns for models that have it turned *off*. Patterns are matched
case-insensitively against both the full configured model string and the
part after the last ``/`` (to tolerate ``anthropic/claude-...``-style
provider prefixes), so a pattern only needs to be written once.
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


def _matches_substring(model: str, substrings: list[str]) -> bool:
    """Looser match used only for FUNCTION_CALLING_SUPPORTED_PATTERNS: a
    substring-contains check against the full (unstripped) model string.

    This mirrors the original code's behavior (model proxies/routers often
    wrap a model name in extra path segments, e.g.
    'litellm_proxy/gemini/gemini-2.5-pro-preview-03-25', which neither
    equals nor has as its '/'-suffix the plain 'gemini-2.5-pro' name) and is
    why most entries below are deliberately left as bare family prefixes
    ('claude-sonnet-5', not 'claude-sonnet-5-5') -- that already matches any
    future point release containing it, without needing a glob.
    """
    model = model.lower()
    return any(substring in model for substring in substrings)


# Models (or model families, via glob) that support Anthropic-style explicit
# prompt-caching breakpoints.
CACHE_PROMPT_SUPPORTED_PATTERNS = [
    'claude-3-7-sonnet-20250219',
    'claude-3-5-sonnet-20241022',
    'claude-3-5-sonnet-20240620',
    'claude-3-5-haiku-20241022',
    'claude-3-haiku-20240307',
    'claude-3-opus-20240229',
    'claude-sonnet-5*',
    'claude-opus-5*',
    'claude-haiku-5*',
    'claude-fable-5*',
]

# Models (or model families, as bare substrings -- see _matches_substring)
# whose native function/tool calling this codebase trusts by default (see
# is_function_calling_active's `model_name_supported` check). Kept as an
# explicit allow-list rather than `litellm.supports_function_calling()`
# because that helper is unreliable even for well-established models (it
# returns False for 'claude-3-5-sonnet-20241022', for example).
FUNCTION_CALLING_SUPPORTED_PATTERNS = [
    'claude-3-7-sonnet-20250219',
    'claude-3-5-sonnet',
    'claude-3.5-haiku',
    'claude-3-5-haiku-20241022',
    'claude-sonnet-5',
    'claude-opus-5',
    'claude-haiku-5',
    'claude-fable-5',
    'gpt-4o-mini',
    'gpt-4o',
    'o1-2024-12-17',
    'o3-mini-2025-01-31',
    'o3-mini',
    'o4-mini-2025-04-16',
    'o4-mini',
    'gemini-2.5-pro',
    'gemini-2.5-preview',
    'gpt-4.1',
    'gpt-5',
]

# Models whose `reasoning_effort` param should be sent instead of
# `temperature`.
REASONING_EFFORT_SUPPORTED_PATTERNS = [
    'o1-2024-12-17',
    'o1',
    'o3-mini-2025-01-31',
    'o3-mini',
    'o4-mini-2025-04-16',
    'o4-mini',
    'gpt-5*',
]

# Models that do NOT support stop-word sequences (the default is that they
# do; these are the opt-out list).
NO_STOP_WORDS_PATTERNS = [
    'o1-mini',
    'o1-preview',
    'o1',
    'o1-2024-12-17',
    'o4-mini',
    'o4-mini-2025-04-16',
    'gpt-5*',
    'openai/gpt-5*',
]

# Models that do NOT support sampling params (`temperature`/`top_p`) at all
# -- e.g. Anthropic deprecating `temperature` for a given Claude generation.
# litellm's `drop_params` can't catch this on its own: litellm's model
# registry reports `temperature`/`top_p` as supported for these models (it
# just doesn't know about this specific provider-side regression), so
# drop_params never kicks in and the request 400s. The default is that
# sampling params ARE supported; these are the opt-out list.
NO_SAMPLING_PARAMS_PATTERNS = [
    'claude-opus-5*',
    'claude-sonnet-5*',
    'claude-haiku-5*',
    'claude-fable-5*',
]


def supports_prompt_cache(model: str) -> bool:
    return _matches(model, CACHE_PROMPT_SUPPORTED_PATTERNS)


def supports_function_calling_by_default(model: str) -> bool:
    return _matches_substring(model, FUNCTION_CALLING_SUPPORTED_PATTERNS)


def supports_reasoning_effort(model: str) -> bool:
    return _matches(model, REASONING_EFFORT_SUPPORTED_PATTERNS)


def supports_stop_words(model: str) -> bool:
    return not _matches(model, NO_STOP_WORDS_PATTERNS)


def supports_sampling_params(model: str) -> bool:
    return not _matches(model, NO_SAMPLING_PARAMS_PATTERNS)

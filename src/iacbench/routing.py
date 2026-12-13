"""Pinning which upstream provider serves each OpenRouter call.

One model slug can be served by several upstream providers at differing
numerical precision: meta-llama/llama-4-scout is fp8 on DeepInfra and
bf16 on Novita, and anthropic/claude-sonnet-5 has ten endpoints across
five platforms. Quantisation changes generation quality, so unpinned
routing can serve two cells of the same model at different precision, a
confound that varies with neither model nor prompt.

Per OpenRouter's provider-routing documentation, ``allow_fallbacks``
governs only "backup providers when the primary is unavailable"; it
does not choose the primary, so setting it alone leaves default load
balancing in charge. ``order`` selects the provider. With both set,
routing is fixed and a provider outage surfaces as an error.
"""

from __future__ import annotations

from typing import Any

OPENROUTER_PROVIDER_ORDER = {
    # Endpoint tags: `order` matches on the tag, which distinguishes fp8
    # from bf16 on the same provider.
    # Verified against /models/{slug}/endpoints on 13 September 2026.
    "openai/gpt-5.3-codex": ["openai"],
    # Gemini exposes flex/priority tiers and both AI Studio and Vertex.
    # Account guardrails filter out the AI Studio endpoints
    # (order=[google-ai-studio] returns 404, with the routing funnel
    # showing 1 endpoint surviving guardrails, then 0 after the fallback
    # filter), so the Vertex endpoint is named.
    "google/gemini-3.6-flash": ["google-vertex/global"],
    "anthropic/claude-sonnet-5": ["anthropic"],
    # Routing changes numerical precision for the two open-weight models,
    # so both are pinned to a stated quantisation.
    "meta-llama/llama-4-scout": ["deepinfra/fp8"],
    "qwen/qwen3-coder-next": ["parasail/bf16"],
}


def openrouter_routing(model: str) -> dict[str, Any]:
    """Routing policy for one model: a fixed provider, no fallback."""
    order = OPENROUTER_PROVIDER_ORDER.get(model)
    if not order:
        return {"allow_fallbacks": False}
    return {"order": order, "allow_fallbacks": False}

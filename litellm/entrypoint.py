"""LiteLLM proxy entrypoint with the Headroom compression callback wired in.

Headroom must be registered as an *instance* (`litellm.callbacks =
[HeadroomCallback()]`), not via the YAML `callbacks` dotted-path form: LiteLLM
registers YAML custom callbacks as the class itself, and its async hook
dispatcher then fails with `object HeadroomCallback can't be used in 'await'
expression`, silently disabling compression.
"""
import logging
import sys

from headroom.compress import compress
from headroom.integrations._compress_backend import _DEFAULT_MODEL
from headroom.integrations.litellm_callback import HeadroomCallback

import litellm


class PrefixStableHeadroomCallback(HeadroomCallback):
    """Headroom callback that never rewrites an earlier message in the prefix.

    Headroom 0.46's default `compress()` mutates the system message and earlier
    turns as the conversation grows, which destroys provider prompt caching
    (DeepSeek cache-hit rate collapsed after the Dec 26 rebuild). Agent mode
    plus `compress_system_messages=False` keeps the prefix byte-identical
    across turns while still compressing tool output.
    """

    def _local_compress(self, messages, model):
        result = compress(
            messages=messages,
            model=model or _DEFAULT_MODEL,
            model_limit=self._model_limit,
            hooks=self._hooks,
            mode="agent",
            compress_system_messages=False,
        )
        return {
            "messages": result.messages,
            "tokens_before": result.tokens_before,
            "tokens_after": result.tokens_after,
            "tokens_saved": result.tokens_saved,
            "compression_ratio": result.compression_ratio,
        }


# Per-request compression stats ("Headroom: N->M tokens ...") show up in
# `docker compose logs litellm`. LiteLLM's logging setup mutes the headroom
# logger, so give it an explicit stderr handler.
hdr_logger = logging.getLogger("headroom")
hdr_logger.setLevel(logging.INFO)
hdr_logger.addHandler(logging.StreamHandler())
hdr_logger.propagate = False

litellm.callbacks = [PrefixStableHeadroomCallback()]

from litellm.proxy.proxy_cli import run_server  # noqa: E402

sys.exit(run_server())

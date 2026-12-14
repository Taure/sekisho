# 5. Prompt-cache token accounting

Date: 2026-06-01

## Status

Accepted (v0.1). Corrects the usage accounting from
[ADR 0001](0001-gateway-security-model.md).

## Context

The Anthropic Messages API reports prompt-caching usage in two extra counters
alongside `input_tokens` and `output_tokens`:

- `cache_creation_input_tokens` - tokens written into the cache on this request.
- `cache_read_input_tokens` - tokens served from the cache on this request.

These are billed tokens. Cache writes are billed at a premium over base input,
and cache reads at a steep discount, but both are real spend. sekisho's
`usage/3` and the SSE usage extractor read only `input_tokens`/`output_tokens`,
so for any cache-enabled traffic the ledger under-counted usage and the budget
gate under-charged. A consumer using prompt caching (the common case for agent
and RAG workloads) could overshoot a token budget, and the audit/usage evidence
would not reconcile with the provider invoice.

## Decision

Account the two cache counters everywhere usage is tracked.

- The usage extractors (`sekisho_gateway:usage/3` and `stream_usage/2`) now
  return a **usage map** `#{input, output, cache_creation, cache_read}` instead
  of an `{input, output}` tuple. Cache counters are 0 for providers that do not
  report them (OpenAI chat, embeddings).
- For Anthropic streaming, the cache counters arrive in the `message_start`
  event alongside `input_tokens`, so they are extracted there.
- `sekisho_ledger:record/3` takes the usage map, persists all four counters, and
  charges the budget the **sum of all four** counters. Cached tokens are billed
  tokens, so they count against the lifetime token budget.
- The usage ledger gains two columns, `cache_creation_tokens` and
  `cache_read_tokens` (both `bigint`, default 0), via a generated migration. The
  audit `request` detail carries the same two counters.

This stays within the security posture unchanged: only token counts are
recorded, never any request or response body.

## Consequences

**Positive.**

- The ledger and budget now reconcile with the provider's billed token usage for
  cache-enabled traffic; budgets are enforced against true spend.
- The four-counter usage map is the natural input for per-model cost computation
  (ADR 0006), where cache-creation and cache-read carry distinct prices.

**Negative.**

- A persistence change (two new columns) and a contract change to the internal
  `usage/3`/`stream_usage/2`/`record` signatures - hence this ADR. No public HTTP
  contract changes.
- Token accounting still trusts the upstream's reported counters (same trust
  model as base input/output).

## Amendment (2026-12-14): OpenAI-format cached tokens

The OpenAI format reports cached prompt tokens too, inside `prompt_tokens`, as
`prompt_tokens_details.cached_tokens`. The usage extractors now move that count
from `input` to `cache_read`, so it is charged at the cache-read rate. This
assumes the cached count is a subset of `prompt_tokens`, as it is for OpenAI,
Gemini and Moonshot; a count larger than `prompt_tokens`, or malformed, is
ignored and the whole prompt is charged as input. A new OpenAI-format upstream is
checked against its provider's documented semantics before it is priced.

Because the OpenAI format reported no cache counters before, a price entry may
carry `cache_read => 0` for such a model. After this change that would make
cached tokens free, so:

- `sekisho_pricing:priced/1` refuses a model that charges input but prices cache
  reads at 0, so it cannot be used under a spend limit until the entry is fixed;
- `sekisho_pricing:check_config/0` logs each such entry at boot
  (`cache_read_free`);
- a missing cache rate is charged at the input rate;
- the worst-case hold uses the dearest of the input, cache-write and cache-read
  rates (ADR 0015).

Operators check every `cache_read` before upgrading: where a provider lists no
cached rate, it is set to the input rate.

# 15. Spend limits in currency

Date: 2026-12-13

## Status

Proposed. Builds on [ADR 0008](0008-cost-in-currency.md) (cost per request)
and [ADR 0014](0014-run-ids.md) (run IDs). Amends
[ADR 0009](0009-upstream-retries.md) (which errors are retried).

## Context

The only spend control is a lifetime token budget per key (ADR 0001). Tokens
are a poor proxy for money: an output token can cost many times an input token,
and the rate differs per model. An operator who means "this agent may spend one
dollar a day" cannot say it. A token budget also never resets, so it cannot
express a daily allowance, and it cannot bound one run of an agent.

The ledger already records each request's cost in micros (ADR 0008), so the
gateway knows what has been spent.

## Decision

Four optional limits, in micros of the deployment's currency, checked before
the request is forwarded and before the provider credential is resolved:

| Limit | Where | Counts |
| --- | --- | --- |
| `cost_limit_micros` | key | everything the key has spent |
| `daily_cost_limit_micros` | key | what the key has spent since 00:00 UTC |
| `run_cost_limit_micros` | key | what the key has spent under the request's run ID |
| `spend_limit_micros` | app config | what every key together has spent |

- The key limits are nullable columns, set at issue time (`issue/4` options and
  the `POST /admin/keys` body). The global limit is
  `{sekisho, [{spend_limit_micros, N}]}`. Unset means no limit; a limit of `0`
  refuses every request. A global value that is set but is not a non-negative
  integer (a string or float from a templated config, a negative number) counts
  as `0` and is logged, so a typo stops spend instead of lifting the limit.
- **Worst case.** A request's worst case is its model's whole context window as
  input, at the dearest of the input, cache-write and cache-read rates (amended
  by ADR 0005, 2026-12-14), plus its output cap
  (ADR 0012's output cap, so every chat request has one) times its `n`. An
  embeddings request holds one window per input item, since each is billed. The
  input
  a request costs cannot be known from its size: an image or a document fetched
  by URL, a short base64 image or text of one-character tokens can cost 50 to
  100 times its bytes / 4. The window is the only bound the provider enforces,
  so the price entry of a model used under a limit carries `context_tokens`.
- **Reservation.** A request is admitted only if, for every limit that applies,
  what is spent, plus the worst case of every admitted request not yet charged,
  plus its own worst case, stays within the limit. Its worst case is then held
  in `sekisho_spend_reservations` until its real cost is written to the ledger,
  which deletes the reservation in the same transaction, or until it ends
  uncharged. The check and the insert run under a transaction-scoped advisory
  lock, so concurrent requests see each other's reservations and cannot together
  pass a limit: always the key's lock, taken after the whole gateway's lock when
  the global limit is set. A request that waits more than 2 s gets `503`.
- **Unknown outcomes are charged the hold, or a text-only request's bound.**
  When the provider's usage is not known (a stream that ended before its
  terminal event, `data: [DONE]` or `message_stop`, even if it reported counters
  along the way; a timeout; a body that cannot be read), the request is charged
  at least what it held, the bound on what the provider can bill, not an
  estimate from its size. A request whose content is text only (no image,
  document, file or redacted thinking) has a tighter bound, and is charged at
  least the lower of the two: a token per byte of its body plus 2048 for the
  chat template and tool instructions the provider adds, and its output cap,
  never below what a cut stream reported. Text costs at most a token per byte;
  images and documents do not, which is why they keep the hold. If its
  reservation expired first, and was charged then, only any difference is
  charged.
- **Renewal and expiry.** While the request process lives, a holder process
  renews its reservation every third of `spend_reservation_ttl_s` (default
  900 s), so a stream of any length keeps its hold. A reservation that expires
  all the same (its node died, or its charge could not be written) is charged at
  its worst case: a ledger row with that cost and no tokens, and a
  `spend_reservation_expired` audit entry. The provider may have billed it, so an
  unknown outcome costs budget instead of freeing it.
- **Requests that can be priced.** When any limit applies, a request is refused
  with `400` unless it can be priced in advance:
  - the model has its own price entry with all four rates as non-negative
    integers and `context_tokens` as a positive integer (`model not priced`). ADR 0008's `default` entry does not count: an
    unlisted model, or an alias of an expensive one, would be charged at the
    default rate; and a missing rate would make those tokens free;
  - `max_tokens` and `max_completion_tokens`, when present, are positive
    integers (`invalid output cap`);
  - only the top-level fields the gateway knows how to price, per format
    (`field not allowed under a spend limit`). Anything else may change the rate
    or add fees no price table holds: a priority service tier, audio output,
    predicted outputs, web search options, `mcp_servers`, `container`;
  - no content billed at a rate the price table does not hold: a
    `cache_control` with a `ttl` other than `5m` (one-hour cache writes cost
    twice the input rate), or a content part type outside `text`, `image`,
    `document`, `tool_use`, `tool_result`, `thinking`, `redacted_thinking`
    (Anthropic) or `text`, `image_url`, `file` (OpenAI), such as audio
    (`content not allowed under a spend limit`);
  - `n`, when present, is a positive integer;
  - no provider-side tools: every `tools[]` entry is a custom or function tool;
    on the OpenAI format each names its `type` (`server-side tools not
    allowed`). Web search, web fetch, MCP and code execution run at the provider,
    pull in input the estimate cannot see and carry per-use fees.

  Keys without a limit keep ADR 0008's behaviour.
- **Errors may cost money.** A request that never left sekisho (no connection,
  a proxy that refused the `CONNECT`, an upstream the proxy cannot carry safely,
  an HTTP client that was not running; ADR 0016) is released. An HTTP client
  that exits during the call may already have sent the request, so it is
  charged, streaming or not, and not retried. A non-streaming request is retried only when it never
  connected or the provider answered `429`, `500`, `503` or `529`. A timeout or a connection cut mid-response may have reached the
  provider, which bills what it generated, so it is not retried and is charged.
  Of the error statuses, only a `4xx` and `500`, `501`, `503`, `505`, `529` mean
  the request was not served and is released; any other `5xx` (`502`, `504`,
  `520`, `524`, `598`) may be a gateway or edge timeout after the provider ran
  it, and is charged. Every `2xx` is charged. Requests carry
  `connection: close`, because `httpc` re-sends a request by itself when a
  reused connection drops after the provider received it. This amends ADR 0009,
  which retried every transport error and 5xx and charged none.
- A refused request gets `429` with `{"error": "spend limit exceeded", "limit":
  "key" | "daily" | "run" | "global"}` and a `spend_limit_exceeded` audit entry
  naming the limit and the run. A daily refusal carries `retry-after` with the
  seconds to 00:00 UTC; the other limits do not reset, so they carry none.
  Requests refused as unpriceable are audited as `model_unpriced` or
  `spend_request_refused`.
- A key with a per-run limit requires `x-sekisho-run-id` (`400 run id
  required`): the limit cannot apply to a request without one.
- If the spend cannot be read or the reservation cannot be written (database
  error), the request is refused with `503`, never admitted.
- What a key has spent is kept in a new `spent_cost_micros` counter, bumped in the
  same transaction as the ledger row and `spent_tokens`. The migration fills it
  from the ledger, so spend from before this change counts. Daily and per-run
  spend are summed from the ledger, indexed on `(virtual_key_id, inserted_at)`
  and on `run_id`. Global spend is the sum of the counters.

## Consequences

- An operator can cap spend in money per key, per day, per run and in total, which
  is what budgets are usually set in, and concurrent requests cannot together run
  past a limit.
- Admission under a limit serialises per key, and across the whole gateway when
  the global limit is set: fine at an agent's request rate, a bottleneck at
  thousands of requests per second, and with a global limit one busy key can
  push other keys' admission past the 2 s wait into `503`.
- `connection: close` costs a TLS handshake per upstream request.
- A limit is held at its worst case, which is large: a full context window. On a
  model at USD 2 per million input tokens with a 128 000-token window, each
  request holds about USD 0.26 until it is charged, so a USD 0.75 per-run limit
  admits at most two requests at once, and the last USD 0.26 or so of any limit
  is never usable. A request releases its hold as soon as it is charged, so an
  agent making one call at a time only meets this near the end of a limit.
- A limit is never exceeded by the input a request sends. It can still be
  exceeded by a price table that is wrong: a rate or a context window below the
  provider's. A model with tiered prices (a higher rate above some input size)
  must be priced at its highest tier.
- Under a limit, an unknown outcome is charged at least its hold or its
  text-only bound, usually more than the provider bills. A request with an
  image or a document, or a client that abandons such streams, pays for the
  whole window each time. Before the text-only bound, one deployment's 23
  timed-out text requests of about 7,700 tokens were each charged a 262,144-token
  window: EUR 1.47 of a EUR 13.96 ledger whose provider invoice was EUR 12.46. Without a limit, a charged estimate may be more or less than
  the provider bills. Either way the ledger marks it with a `usage_estimated`
  audit entry.
- If the audit entry for a charge cannot be written, the charge stands and an
  `audit_write_failed` error is logged with the key and event.
- The run ID is chosen by the client (ADR 0014). A per-run limit bounds an honest
  client's runs; a key holder can start new run IDs and is then bounded by the
  key's daily and lifetime limits.
- The daily window is the UTC day, not a rolling 24 hours.
- Unpriced models, `default`-priced models and provider-side tools are refused
  only for keys with a limit. A deployment with a global limit refuses them for
  every key.
- A refused request still writes an audit entry; a client hammering a key at its
  limit fills the audit log unless the key has an RPM limit (ADR 0010).
- Migrations: four columns and an index on keys and the ledger, the reservation
  table, and the backfill. The ledger index is built without `CONCURRENTLY`, and
  the backfill locks the ledger against writes until it commits; on a large
  ledger, run them in a quiet window. A node still running the previous version
  after the migration does not update the new counter, so stop old nodes before
  the new version starts (a recreate rollout, not a rolling one).

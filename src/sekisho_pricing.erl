-module(sekisho_pricing).
-moduledoc """
Config-driven per-model pricing. Computes the cost of a request, in **micros**
(millionths of a currency unit), from its usage counters.

Pricing comes from app config:

```
{sekisho, [
    {pricing, #{
        ~"claude-sonnet-5-5" => #{
            input => 2000000, output => 10000000,
            cache_creation => 2500000, cache_read => 100000
        },
        default => #{input => 0, output => 0, cache_creation => 0, cache_read => 0}
    }}
]}
```

Each per-counter value is the price in **micros per one million tokens** (an
integer, so all arithmetic is exact). A model with no entry falls back to
`default`; with no `default` either, the cost is 0 and the request is logged - so
a missing price never blocks or mis-charges a forward, it is just visibly
unpriced.
""".

-include_lib("kernel/include/logger.hrl").

-export([cost_micros/2, priced/1]).

-define(PER_MILLION, 1_000_000).

-doc "Cost of a usage map for a model, in micros (0 when the model is unpriced).".
-spec cost_micros(binary(), sekisho_ledger:usage()) -> non_neg_integer().
cost_micros(Model, Usage) ->
    case rates(Model) of
        {ok, Rates} -> compute(Rates, Usage);
        none -> 0
    end.

-doc """
True when `Model` has its own entry in the price table, with all four rates as
non-negative integers. The `default` entry does not count: under a spend limit
(ADR 0015) an unlisted model, or an alias of an expensive one, must not be
charged at a default rate; and a missing rate would make those tokens free.
""".
-spec priced(binary()) -> boolean().
priced(Model) ->
    case application:get_env(sekisho, pricing, #{}) of
        #{Model := #{input := I, output := O, cache_creation := C, cache_read := R}} ->
            lists:all(fun(Rate) -> is_integer(Rate) andalso Rate >= 0 end, [I, O, C, R]);
        _ ->
            false
    end.

rates(Model) ->
    Table = application:get_env(sekisho, pricing, #{}),
    case Table of
        #{Model := Rates} ->
            {ok, Rates};
        #{default := Rates} ->
            {ok, Rates};
        #{} ->
            ?LOG_INFO(#{event => model_unpriced, model => Model}),
            none
    end.

compute(Rates, #{input := In, output := Out, cache_creation := Cc, cache_read := Cr}) ->
    line(In, rate(input, Rates)) +
        line(Out, rate(output, Rates)) +
        line(Cc, rate(cache_creation, Rates)) +
        line(Cr, rate(cache_read, Rates)).

rate(Key, Rates) -> maps:get(Key, Rates, 0).

line(Tokens, PerMillionMicros) -> Tokens * PerMillionMicros div ?PER_MILLION.

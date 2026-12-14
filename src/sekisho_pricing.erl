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
integer, so all arithmetic is exact). A missing cache rate is charged at the
input rate, so leaving it out never makes cached tokens free. A model with no
entry falls back to `default`; with no `default` either, the cost is 0 and the
request is logged - so a missing price never blocks or mis-charges a forward, it
is just visibly unpriced.

Under a spend limit (ADR 0015) a model also needs `context_tokens`, its context
window: the worst case of a request is its whole window as input, since the
input a request costs cannot be known from its size.
""".

-include_lib("kernel/include/logger.hrl").

-export([cost_micros/2, priced/1, worst_case_micros/3, check_config/0]).

-define(PER_MILLION, 1_000_000).

-doc "Cost of a usage map for a model, in micros (0 when the model is unpriced).".
-spec cost_micros(binary(), sekisho_ledger:usage()) -> non_neg_integer().
cost_micros(Model, Usage) ->
    case rates(Model) of
        {ok, Rates} -> compute(Rates, Usage);
        none -> 0
    end.

-doc """
True when `Model` can be priced under a spend limit: it has its own entry in the
price table, with all four rates as non-negative integers and `context_tokens`
as a positive integer. The `default` entry does not count: an unlisted model, or
an alias of an expensive one, must not be charged at a default rate; and under a
limit every rate is an explicit price, never an inherited one. A model that
charges input but prices cache reads at 0 is refused too: its cached prompt
tokens would be recorded as free while the provider bills them.
""".
-spec priced(binary()) -> boolean().
priced(Model) ->
    case application:get_env(sekisho, pricing, #{}) of
        #{
            Model := #{
                input := I, output := O, cache_creation := C, cache_read := R, context_tokens := Ctx
            }
        } when is_integer(Ctx), Ctx > 0 ->
            lists:all(fun(Rate) -> is_integer(Rate) andalso Rate >= 0 end, [I, O, C, R]) andalso
                not free_cache_read(I, R);
        _ ->
            false
    end.

-doc """
The most a request for `Model` with `Inputs` inputs (1 for chat; embedding
items are billed one window each) and `Output` output tokens can cost, in
micros, rounded up: a context window per input at the dearest of the input,
cache-write and cache-read rates, plus its output. Only for a model `priced/1`
accepts.
""".
-spec worst_case_micros(binary(), pos_integer(), non_neg_integer()) -> non_neg_integer().
worst_case_micros(Model, Inputs, Output) ->
    case application:get_env(sekisho, pricing, #{}) of
        #{
            Model := #{
                context_tokens := Ctx, input := I, output := O, cache_creation := C, cache_read := R
            }
        } when
            is_integer(Ctx), is_integer(I), is_integer(O), is_integer(C), is_integer(R)
        ->
            InputRate = dearest(I, dearest(C, R)),
            (Inputs * Ctx * InputRate + Output * O + ?PER_MILLION - 1) div ?PER_MILLION
    end.

-doc """
Log, once at boot, each price entry that charges input but prices cache reads
at 0. Without a spend limit its cached prompt tokens are recorded as free; under
one, `priced/1` refuses the model until the entry is fixed.
""".
-spec check_config() -> ok.
check_config() ->
    case application:get_env(sekisho, pricing, #{}) of
        #{} = Table ->
            _ = [
                ?LOG_ERROR(#{event => cache_read_free, model => Model})
             || Model := #{input := I, cache_read := R} <- Table, free_cache_read(I, R)
            ],
            ok;
        _ ->
            ?LOG_ERROR(#{event => pricing_invalid, setting => pricing}),
            ok
    end.

-spec dearest(non_neg_integer(), non_neg_integer()) -> non_neg_integer().
dearest(A, B) when A >= B -> A;
dearest(_A, B) -> B.

free_cache_read(I, R) -> is_integer(I) andalso I > 0 andalso R =:= 0.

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
    Input = rate(input, Rates),
    line(In, Input) +
        line(Out, rate(output, Rates)) +
        line(Cc, maps:get(cache_creation, Rates, Input)) +
        line(Cr, maps:get(cache_read, Rates, Input)).

rate(Key, Rates) -> maps:get(Key, Rates, 0).

line(Tokens, PerMillionMicros) -> Tokens * PerMillionMicros div ?PER_MILLION.

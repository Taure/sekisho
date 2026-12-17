-module(sekisho_pricing_tests).
-include_lib("eunit/include/eunit.hrl").

-export([log/2]).

usage(In, Out, Cc, Cr) ->
    #{input => In, output => Out, cache_creation => Cc, cache_read => Cr}.

with_pricing(Table, Fun) ->
    Prev = application:get_env(sekisho, pricing),
    application:set_env(sekisho, pricing, Table),
    try
        Fun()
    after
        case Prev of
            {ok, V} -> application:set_env(sekisho, pricing, V);
            undefined -> application:unset_env(sekisho, pricing)
        end
    end.

unpriced_model_is_zero_test() ->
    with_pricing(#{}, fun() ->
        ?assertEqual(0, sekisho_pricing:cost_micros(~"anything", usage(100, 50, 0, 0)))
    end).

per_model_cost_test() ->
    Table = #{
        ~"claude" => #{
            input => 3_000_000, output => 15_000_000, cache_creation => 0, cache_read => 0
        }
    },
    with_pricing(Table, fun() ->
        %% 1M input @ 3_000_000 micros/M = 3_000_000; 1M output @ 15_000_000 = 15_000_000
        ?assertEqual(
            18_000_000, sekisho_pricing:cost_micros(~"claude", usage(1_000_000, 1_000_000, 0, 0))
        )
    end).

cache_tokens_priced_test() ->
    Table = #{
        ~"claude" => #{
            input => 3_000_000,
            output => 15_000_000,
            cache_creation => 3_750_000,
            cache_read => 300_000
        }
    },
    with_pricing(Table, fun() ->
        %% input 1000 -> 3000; output 500 -> 7500; cc 1000 -> 3750; cr 10000 -> 3000
        ?assertEqual(
            3000 + 7500 + 3750 + 3000,
            sekisho_pricing:cost_micros(~"claude", usage(1000, 500, 1000, 10000))
        )
    end).

default_fallback_test() ->
    Table = #{default => #{input => 1_000_000, output => 0, cache_creation => 0, cache_read => 0}},
    with_pricing(Table, fun() ->
        ?assertEqual(
            2_000_000, sekisho_pricing:cost_micros(~"unknown", usage(2_000_000, 0, 0, 0))
        )
    end).

priced_test() ->
    Prev = application:get_env(sekisho, pricing),
    try
        Full = #{
            input => 1, output => 2, cache_creation => 0, cache_read => 1, context_tokens => 8
        },
        application:set_env(sekisho, pricing, #{
            ~"m" => Full,
            ~"partial" => #{input => 1, output => 2},
            ~"float" => Full#{output => 2.5},
            ~"negative" => Full#{cache_read => -1},
            ~"no_context" => maps:remove(context_tokens, Full),
            ~"zero_context" => Full#{context_tokens => 0},
            ~"free_cache" => Full#{cache_read => 0},
            ~"free_model" => Full#{input => 0, cache_read => 0}
        }),
        ?assert(sekisho_pricing:priced(~"m")),
        ?assertNot(sekisho_pricing:priced(~"partial")),
        ?assertNot(sekisho_pricing:priced(~"float")),
        ?assertNot(sekisho_pricing:priced(~"negative")),
        ?assertNot(sekisho_pricing:priced(~"no_context")),
        ?assertNot(sekisho_pricing:priced(~"zero_context")),
        ?assertNot(sekisho_pricing:priced(~"free_cache")),
        ?assert(sekisho_pricing:priced(~"free_model")),
        ?assertNot(sekisho_pricing:priced(~"other")),
        application:set_env(sekisho, pricing, #{default => #{input => 1}}),
        ?assertNot(sekisho_pricing:priced(~"other")),
        application:unset_env(sekisho, pricing),
        ?assertNot(sekisho_pricing:priced(~"m"))
    after
        case Prev of
            {ok, V} -> application:set_env(sekisho, pricing, V);
            undefined -> application:unset_env(sekisho, pricing)
        end
    end.

%% The whole window at the dearer of input and cache-write, plus the output,
%% rounded up.
worst_case_test() ->
    Table = #{
        ~"m" => #{
            input => 2_000_000,
            output => 6_000_000,
            cache_creation => 2_500_000,
            cache_read => 200_000,
            context_tokens => 128_000
        }
    },
    with_pricing(Table, fun() ->
        ?assertEqual(320_000 + 60_000, sekisho_pricing:worst_case_micros(~"m", 1, 10_000)),
        ?assertEqual(320_000, sekisho_pricing:worst_case_micros(~"m", 1, 0)),
        ?assertEqual(3 * 320_000, sekisho_pricing:worst_case_micros(~"m", 3, 0))
    end),
    with_pricing(
        #{
            ~"tiny" => #{
                input => 1, output => 1, cache_creation => 0, cache_read => 0, context_tokens => 1
            }
        },
        fun() ->
            ?assertEqual(1, sekisho_pricing:worst_case_micros(~"tiny", 1, 0))
        end
    ).

%% A chat request holds its bytes plus 4096 tokens of template margin as input,
%% never more than the window.
chat_worst_case_test() ->
    Rates = #{
        input => 2_000_000,
        output => 6_000_000,
        cache_creation => 2_500_000,
        cache_read => 200_000,
        context_tokens => 128_000
    },
    Table = #{~"m" => Rates#{request_sized_hold => true}, ~"plain" => Rates},
    with_pricing(Table, fun() ->
        ?assertEqual(
            sekisho_pricing:worst_case_micros(~"plain", 1, 10_000),
            sekisho_pricing:chat_worst_case_micros(~"plain", 20_000, 10_000)
        ),
        ?assertEqual(
            (20_000 + 4096) * 5 div 2 + 60_000,
            sekisho_pricing:chat_worst_case_micros(~"m", 20_000, 10_000)
        ),
        ?assertEqual(4096 * 5 div 2, sekisho_pricing:chat_worst_case_micros(~"m", 0, 0)),
        ?assertEqual(
            sekisho_pricing:worst_case_micros(~"m", 1, 10_000),
            sekisho_pricing:chat_worst_case_micros(~"m", 1_000_000, 10_000)
        )
    end).

missing_cache_rates_charge_input_test() ->
    Table = #{~"m" => #{input => 1_000_000, output => 0}},
    with_pricing(Table, fun() ->
        ?assertEqual(
            3_000_000, sekisho_pricing:cost_micros(~"m", usage(1_000_000, 0, 1_000_000, 1_000_000))
        )
    end).

hold_covers_dear_cache_read_test() ->
    Table = #{
        ~"m" => #{
            input => 1_000_000,
            output => 0,
            cache_creation => 1_000_000,
            cache_read => 3_000_000,
            context_tokens => 1_000
        }
    },
    with_pricing(Table, fun() ->
        ?assertEqual(3_000, sekisho_pricing:worst_case_micros(~"m", 1, 0))
    end).

check_config_test() ->
    Table = #{
        ~"free" => #{input => 1, output => 1, cache_creation => 1, cache_read => 0},
        ~"fine" => #{input => 1, output => 1, cache_creation => 1, cache_read => 1},
        ~"zero" => #{input => 0, output => 0, cache_creation => 0, cache_read => 0}
    },
    ok = logger:add_handler(pricing_capture, ?MODULE, #{config => #{pid => self()}}),
    try
        with_pricing(Table, fun() -> ok = sekisho_pricing:check_config() end),
        ?assertEqual([~"free"], [M || #{event := cache_read_free, model := M} <- reports()]),
        with_pricing([{x, 1}], fun() -> ok = sekisho_pricing:check_config() end),
        ?assertMatch([#{event := pricing_invalid}], reports())
    after
        logger:remove_handler(pricing_capture)
    end.

log(#{msg := {report, R}}, #{config := #{pid := Pid}}) -> Pid ! {report, R};
log(_, _) -> ok.

reports() ->
    receive
        {report, R} -> [R | reports()]
    after 0 -> []
    end.

-module(sekisho_usage_schema).
-moduledoc "One row per forwarded request: the authoritative token usage.".

-behaviour(kura_schema).

-include_lib("kura/include/kura.hrl").

-export([table/0, fields/0, indexes/0]).

table() -> ~"sekisho_usage_ledger".

fields() ->
    [
        #kura_field{name = id, type = string, primary_key = true, nullable = false},
        #kura_field{name = virtual_key_id, type = string, nullable = false},
        #kura_field{name = team, type = string, nullable = false},
        #kura_field{name = upstream_id, type = string, nullable = false},
        #kura_field{name = model, type = string, nullable = false},
        #kura_field{name = input_tokens, type = bigint, nullable = false, default = 0},
        #kura_field{name = output_tokens, type = bigint, nullable = false, default = 0},
        #kura_field{name = cache_creation_tokens, type = bigint, nullable = false, default = 0},
        #kura_field{name = cache_read_tokens, type = bigint, nullable = false, default = 0},
        %% Computed cost in micros (millionths of a currency unit) at request time.
        #kura_field{name = cost_micros, type = bigint, nullable = false, default = 0},
        %% The run this request belongs to (`x-sekisho-run-id`), when sent.
        #kura_field{name = run_id, type = string, nullable = true},
        #kura_field{name = inserted_at, type = utc_datetime, nullable = false}
    ].

%% `GET /admin/usage?run_id=`, per-run reconstruction (ADR 0014) and per-run
%% spend limits; daily spend limits sum a key's rows since midnight (ADR 0015).
indexes() ->
    [{[run_id], #{}}, {[virtual_key_id, inserted_at], #{}}].

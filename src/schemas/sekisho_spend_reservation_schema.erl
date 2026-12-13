-module(sekisho_spend_reservation_schema).
-moduledoc """
The worst-case cost of a request in flight under a spend limit, held from
admission until its real cost is in the ledger (ADR 0015).
""".

-behaviour(kura_schema).

-include_lib("kura/include/kura.hrl").

-export([table/0, fields/0, indexes/0]).

table() -> ~"sekisho_spend_reservations".

fields() ->
    [
        #kura_field{name = id, type = string, primary_key = true, nullable = false},
        #kura_field{name = virtual_key_id, type = string, nullable = false},
        #kura_field{name = run_id, type = string, nullable = true},
        #kura_field{name = model, type = string, nullable = false},
        #kura_field{name = amount_micros, type = bigint, nullable = false},
        #kura_field{name = expires_at, type = utc_datetime, nullable = false},
        #kura_field{name = inserted_at, type = utc_datetime, nullable = false}
    ].

indexes() ->
    [{[virtual_key_id, run_id], #{}}, {[expires_at], #{}}].

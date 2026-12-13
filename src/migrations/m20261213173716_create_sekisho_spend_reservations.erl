-module(m20261213173716_create_sekisho_spend_reservations).
-moduledoc false.
-behaviour(kura_migration).
-include_lib("kura/include/kura.hrl").
-export([up/0, down/0]).

-spec up() -> [kura_migration:operation()].
up() ->
    [
        {create_table, ~"sekisho_spend_reservations", [
            #kura_column{name = id, type = string, primary_key = true, nullable = false},
            #kura_column{name = virtual_key_id, type = string, nullable = false},
            #kura_column{name = run_id, type = string},
            #kura_column{name = model, type = string, nullable = false},
            #kura_column{name = amount_micros, type = bigint, nullable = false},
            #kura_column{name = expires_at, type = utc_datetime, nullable = false},
            #kura_column{name = inserted_at, type = utc_datetime, nullable = false}
        ]},
        {create_index, ~"sekisho_spend_reservations", [virtual_key_id, run_id], #{}},
        {create_index, ~"sekisho_spend_reservations", [expires_at], #{}},
        %% Spend limits (ADR 0015) count what a key spent before they existed:
        %% the ledger is the record, the counter starts from it. The lock holds
        %% off ledger writes from a node still running until this commits.
        {execute, ~"LOCK TABLE sekisho_usage_ledger IN SHARE MODE"},
        {execute,
            ~"UPDATE sekisho_virtual_keys k SET spent_cost_micros = COALESCE((SELECT SUM(u.cost_micros) FROM sekisho_usage_ledger u WHERE u.virtual_key_id = k.id), 0)"}
    ].

-spec down() -> [kura_migration:operation()].
down() ->
    [{drop_table, ~"sekisho_spend_reservations"}].

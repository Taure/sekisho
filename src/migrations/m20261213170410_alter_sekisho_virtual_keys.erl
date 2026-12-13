-module(m20261213170410_alter_sekisho_virtual_keys).
-moduledoc false.
-behaviour(kura_migration).
-include_lib("kura/include/kura.hrl").
-export([up/0, down/0]).

-spec up() -> [kura_migration:operation()].
up() ->
    [
        {alter_table, ~"sekisho_virtual_keys", [
            {add_column, #kura_column{name = cost_limit_micros, type = bigint}},
            {add_column, #kura_column{name = daily_cost_limit_micros, type = bigint}},
            {add_column, #kura_column{name = run_cost_limit_micros, type = bigint}},
            {add_column, #kura_column{
                name = spent_cost_micros, type = bigint, nullable = false, default = 0
            }}
        ]},
        {create_index, ~"sekisho_usage_ledger", [virtual_key_id, inserted_at], #{}}
    ].

-spec down() -> [kura_migration:operation()].
down() ->
    [
        {drop_index, ~"sekisho_usage_ledger_virtual_key_id_inserted_at_index"},
        {alter_table, ~"sekisho_virtual_keys", [
            {drop_column, spent_cost_micros},
            {drop_column, run_cost_limit_micros},
            {drop_column, daily_cost_limit_micros},
            {drop_column, cost_limit_micros}
        ]}
    ].

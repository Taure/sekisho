-module(m20261213165448_update_schema).
-moduledoc false.
-behaviour(kura_migration).
-include_lib("kura/include/kura.hrl").
-export([up/0, down/0]).

-spec up() -> [kura_migration:operation()].
up() ->
    [{alter_table, ~"sekisho_usage_ledger", [
        {add_column, #kura_column{name = run_id, type = string}}
    ]},
     {alter_table, ~"sekisho_virtual_keys", [
        {add_column, #kura_column{name = require_run_id, type = boolean, nullable = false, default = false}}
    ]}].

-spec down() -> [kura_migration:operation()].
down() ->
    [{alter_table, ~"sekisho_usage_ledger", [
        {drop_column, run_id}
    ]},
     {alter_table, ~"sekisho_virtual_keys", [
        {drop_column, require_run_id}
    ]}].

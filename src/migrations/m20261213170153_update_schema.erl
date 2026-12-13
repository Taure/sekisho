-module(m20261213170153_update_schema).
-moduledoc false.
-behaviour(kura_migration).
-include_lib("kura/include/kura.hrl").
-export([up/0, down/0]).

-spec up() -> [kura_migration:operation()].
up() ->
    [{create_index, ~"sekisho_usage_ledger", [run_id], #{}}].

-spec down() -> [kura_migration:operation()].
down() ->
    [{drop_index, ~"sekisho_usage_ledger_run_id_index"}].

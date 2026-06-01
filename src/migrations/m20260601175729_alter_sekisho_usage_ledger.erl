-module(m20260601175729_alter_sekisho_usage_ledger).
-moduledoc false.
-behaviour(kura_migration).
-include_lib("kura/include/kura.hrl").
-export([up/0, down/0]).

-spec up() -> [kura_migration:operation()].
up() ->
    [{alter_table, ~"sekisho_usage_ledger", [
        {add_column, #kura_column{name = cache_creation_tokens, type = bigint, nullable = false, default = 0}},
        {add_column, #kura_column{name = cache_read_tokens, type = bigint, nullable = false, default = 0}}
    ]}].

-spec down() -> [kura_migration:operation()].
down() ->
    [{alter_table, ~"sekisho_usage_ledger", [
        {drop_column, cache_creation_tokens},
        {drop_column, cache_read_tokens}
    ]}].

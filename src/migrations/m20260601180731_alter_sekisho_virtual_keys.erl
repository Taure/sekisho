-module(m20260601180731_alter_sekisho_virtual_keys).
-moduledoc false.
-behaviour(kura_migration).
-include_lib("kura/include/kura.hrl").
-export([up/0, down/0]).

-spec up() -> [kura_migration:operation()].
up() ->
    [{alter_table, ~"sekisho_virtual_keys", [
        {add_column, #kura_column{name = expires_at, type = utc_datetime}}
    ]}].

-spec down() -> [kura_migration:operation()].
down() ->
    [{alter_table, ~"sekisho_virtual_keys", [
        {drop_column, expires_at}
    ]}].

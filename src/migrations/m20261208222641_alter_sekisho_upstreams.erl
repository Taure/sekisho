-module(m20261208222641_alter_sekisho_upstreams).
-moduledoc false.
-behaviour(kura_migration).
-include_lib("kura/include/kura.hrl").
-export([up/0, down/0]).

-spec up() -> [kura_migration:operation()].
up() ->
    [{alter_table, ~"sekisho_upstreams", [
        {add_column, #kura_column{name = credential_version, type = integer, nullable = false, default = 0}}
    ]}].

-spec down() -> [kura_migration:operation()].
down() ->
    [{alter_table, ~"sekisho_upstreams", [
        {drop_column, credential_version}
    ]}].

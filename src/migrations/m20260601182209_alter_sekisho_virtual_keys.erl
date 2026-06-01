-module(m20260601182209_alter_sekisho_virtual_keys).
-moduledoc false.
-behaviour(kura_migration).
-include_lib("kura/include/kura.hrl").
-export([up/0, down/0]).

-spec up() -> [kura_migration:operation()].
up() ->
    [{alter_table, ~"sekisho_virtual_keys", [
        {add_column, #kura_column{name = rpm_limit, type = integer}},
        {add_column, #kura_column{name = tpm_limit, type = integer}}
    ]}].

-spec down() -> [kura_migration:operation()].
down() ->
    [{alter_table, ~"sekisho_virtual_keys", [
        {drop_column, rpm_limit},
        {drop_column, tpm_limit}
    ]}].

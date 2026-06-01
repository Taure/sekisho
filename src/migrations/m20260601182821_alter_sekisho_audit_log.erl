-module(m20260601182821_alter_sekisho_audit_log).
-moduledoc false.
-behaviour(kura_migration).
-include_lib("kura/include/kura.hrl").
-export([up/0, down/0]).

-spec up() -> [kura_migration:operation()].
up() ->
    [{alter_table, ~"sekisho_audit_log", [
        {add_column, #kura_column{name = entry_hash, type = string, nullable = false, default = <<>>}},
        {add_column, #kura_column{name = prev_hash, type = string, nullable = false, default = <<>>}},
        {add_column, #kura_column{name = seq, type = bigint, nullable = false, default = 0}}
    ]}].

-spec down() -> [kura_migration:operation()].
down() ->
    [{alter_table, ~"sekisho_audit_log", [
        {drop_column, entry_hash},
        {drop_column, prev_hash},
        {drop_column, seq}
    ]}].

-module(sekisho_audit).
-moduledoc """
Append-only, tamper-evident audit writer.

Every entry is linked into a hash chain: `entry_hash = sha256(prev_hash ||
canonical(entry))`, where `canonical/1` is a deterministic, fixed-field-order
serialisation of the entry's content (never including the hashes themselves).
Altering, reordering, or deleting any historical entry breaks the chain from that
point on, which `verify/0` detects.

Writes are serialised through this gen_server so the chain has a single total
order and every entry chains off the genuine current head - no forks under
concurrent writers. The head hash and sequence are held in process state and
recovered from the database on init.

Callers must pass only non-secret fields - never a provider credential or a full
virtual key. `detail` is a JSON map. No request or response body bytes ever reach
this module (the no-body-retention guarantee). See ADR 0011.
""".

-behaviour(gen_server).

-export([start_link/0, write/1, verify/0, canonical/1, entry_hash/2]).
-export([init/1, handle_call/3, handle_cast/2]).

-define(SCHEMA, sekisho_audit_schema).
-define(GENESIS, ~"").

-type fields() :: #{
    event := binary(),
    virtual_key_id => binary(),
    team => binary(),
    model => binary(),
    detail => map()
}.

-spec start_link() -> gen_server:start_ret().
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-doc "Append an audit row, chained off the current head. Returns the insert result.".
-spec write(fields()) -> {ok, map()} | {error, term()}.
write(Fields) ->
    gen_server:call(?MODULE, {write, Fields}, 15_000).

-doc """
Walk the whole chain in sequence order and recompute each hash. Returns
`{ok, Count}` when every link verifies, or `{error, {tampered, Seq}}` at the
first entry whose recomputed hash or `prev_hash` link does not match.
""".
-spec verify() -> {ok, non_neg_integer()} | {error, term()}.
verify() ->
    case all_in_order() of
        {ok, Rows} -> verify_chain(Rows, ?GENESIS, 0);
        {error, _} = Err -> Err
    end.

init([]) ->
    {Head, Seq} = recover_head(),
    {ok, #{head => Head, seq => Seq}}.

handle_call({write, Fields}, _From, #{head := Prev, seq := Seq0} = State) ->
    Seq = Seq0 + 1,
    Entry = base_entry(Fields, Seq),
    Hash = entry_hash(Prev, Entry),
    case insert(Entry, Prev, Hash) of
        {ok, _} = Ok ->
            {reply, Ok, State#{head => Hash, seq => Seq}};
        {error, _} = Err ->
            {reply, Err, State}
    end.

handle_cast(_Msg, State) ->
    {noreply, State}.

base_entry(Fields, Seq) ->
    Base = #{
        id => binary:encode_hex(crypto:strong_rand_bytes(16), lowercase),
        event => maps:get(event, Fields),
        seq => Seq,
        inserted_at => calendar:universal_time()
    },
    maps:merge(Base, maps:with([virtual_key_id, team, model, detail], Fields)).

insert(Entry, Prev, Hash) ->
    Changes = Entry#{prev_hash => Prev, entry_hash => Hash},
    CS = kura_changeset:cast(?SCHEMA, #{}, Changes, [
        id, event, virtual_key_id, team, model, detail, prev_hash, entry_hash, seq, inserted_at
    ]),
    sekisho_repo:insert(CS).

-doc "Lowercase hex of `sha256(prev_hash || canonical(entry))`.".
-spec entry_hash(binary(), map()) -> binary().
entry_hash(Prev, Entry) ->
    binary:encode_hex(crypto:hash(sha256, [Prev, canonical(Entry)]), lowercase).

-doc """
Deterministic, fixed-field-order serialisation of an entry's content. Excludes
`prev_hash`/`entry_hash` (the chain links) so the hash binds only the content and
position. Independent of map iteration order.
""".
-spec canonical(map()) -> iodata().
canonical(Entry) ->
    [
        field(~"id", Entry),
        field(~"event", Entry),
        field(~"virtual_key_id", Entry),
        field(~"team", Entry),
        field(~"model", Entry),
        detail_field(Entry),
        seq_field(Entry),
        inserted_field(Entry)
    ].

field(Name, Entry) ->
    Key = binary_to_existing_atom(Name),
    [Name, ~"=", to_bin(maps:get(Key, Entry, undefined)), ~"\n"].

detail_field(Entry) ->
    [~"detail=", canonical_json(maps:get(detail, Entry, undefined)), ~"\n"].

seq_field(Entry) ->
    [~"seq=", integer_to_binary(maps:get(seq, Entry, 0)), ~"\n"].

inserted_field(Entry) ->
    [~"inserted_at=", to_bin(maps:get(inserted_at, Entry, undefined)), ~"\n"].

%% Stable JSON over the detail map: sort keys so serialisation does not depend on
%% map ordering.
canonical_json(undefined) ->
    ~"null";
canonical_json(Map) when is_map(Map) ->
    Sorted = lists:sort(maps:to_list(Map)),
    iolist_to_binary(json:encode(Sorted, fun canonical_encoder/2)).

canonical_encoder(KVs, Encode) when is_list(KVs) ->
    json:encode_key_value_list(KVs, Encode);
canonical_encoder(Other, Encode) ->
    json:encode_value(Other, Encode).

to_bin(undefined) ->
    ~"";
to_bin(B) when is_binary(B) -> B;
to_bin(N) when is_integer(N) -> integer_to_binary(N);
to_bin({{Y, Mo, D}, {H, Mi, S}}) ->
    iolist_to_binary(
        io_lib:format("~4..0w-~2..0w-~2..0wT~2..0w:~2..0w:~2..0wZ", [Y, Mo, D, H, Mi, S])
    );
to_bin(Other) ->
    iolist_to_binary(io_lib:format("~p", [Other])).

recover_head() ->
    case all_in_order() of
        {ok, []} ->
            {?GENESIS, 0};
        {ok, Rows} ->
            Last = lists:last(Rows),
            {maps:get(entry_hash, Last), maps:get(seq, Last)};
        {error, _} ->
            {?GENESIS, 0}
    end.

all_in_order() ->
    Q0 = kura_query:from(?SCHEMA),
    Q1 = kura_query:order_by(Q0, [{seq, asc}]),
    sekisho_repo:all(Q1).

verify_chain([], _Prev, Count) ->
    {ok, Count};
verify_chain([Row | Rest], Prev, Count) ->
    Expected = entry_hash(Prev, Row),
    case {maps:get(prev_hash, Row) =:= Prev, maps:get(entry_hash, Row) =:= Expected} of
        {true, true} -> verify_chain(Rest, Expected, Count + 1);
        _ -> {error, {tampered, maps:get(seq, Row)}}
    end.

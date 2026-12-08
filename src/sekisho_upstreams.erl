-module(sekisho_upstreams).
-moduledoc """
The upstream store and resolver. An upstream is a configured provider target;
its credential is encrypted at rest. `resolve/1` turns a stored upstream into a
ready-to-forward target: the base URL plus the auth headers, decrypting the
credential (and minting a GCP token for `gcp_oauth`) transiently.

The credential is encrypted with the row's id, base URL, format and auth mode as
associated data (`credential_version` 1), so a ciphertext moved to another row,
or left in a row whose target was changed, does not decrypt. A row still at
version 0 (encrypted before the binding) does not resolve until
`rebind_credentials/0` has run. See ADR 0013.
""".

-include_lib("kernel/include/logger.hrl").

-export([create/1, get/1, resolve/1, rebind_credentials/0]).

-define(SCHEMA, sekisho_upstream_schema).
-define(BOUND, 1).

-type spec() :: #{
    name := binary(),
    format := binary(),
    base_url := binary(),
    auth_mode := binary(),
    credential := binary()
}.

-type target() :: #{
    base_url := binary(),
    format := binary(),
    auth_mode := binary(),
    headers := [{binary(), binary()}]
}.

-doc "Create an upstream, encrypting its credential at rest. Returns the id.".
-spec create(spec()) -> {ok, binary()} | {error, term()}.
create(#{
    name := Name, format := Format, base_url := BaseUrl, auth_mode := AuthMode, credential := Cred
}) ->
    Id = binary:encode_hex(crypto:strong_rand_bytes(16), lowercase),
    Now = calendar:universal_time(),
    Changes = #{
        id => Id,
        name => Name,
        format => Format,
        base_url => BaseUrl,
        auth_mode => AuthMode,
        credential_enc => sekisho_crypto:encrypt(Cred, aad(Id, BaseUrl, Format, AuthMode)),
        credential_version => ?BOUND,
        enabled => true,
        inserted_at => Now,
        updated_at => Now
    },
    CS = kura_changeset:cast(?SCHEMA, #{}, Changes, [
        id,
        name,
        format,
        base_url,
        auth_mode,
        credential_enc,
        credential_version,
        enabled,
        inserted_at,
        updated_at
    ]),
    case sekisho_repo:insert(CS) of
        {ok, _Row} -> {ok, Id};
        {error, _} = Err -> Err
    end.

-doc "Fetch an upstream row by id.".
-spec get(binary()) -> {ok, map()} | {error, not_found}.
get(Id) ->
    case sekisho_repo:get(?SCHEMA, Id) of
        {ok, #{} = Row} -> {ok, Row};
        _ -> {error, not_found}
    end.

-doc """
Resolve a stored upstream into a forward target (base URL + auth headers).
Fails closed with `{error, credential_unbound}` for a row not yet rebound and
`{error, decrypt_failed}` for a credential that does not decrypt under the row.
""".
-spec resolve(map()) -> {ok, target()} | {error, term()}.
resolve(#{credential_version := ?BOUND} = Row) ->
    #{id := Id, format := Format, base_url := BaseUrl, auth_mode := AuthMode} = Row,
    case credential(Row) of
        {ok, Cred} -> target(Id, Format, BaseUrl, AuthMode, Cred);
        {error, _} = Err -> Err
    end;
resolve(#{id := Id}) ->
    ?LOG_ERROR(#{event => credential_unbound, upstream_id => Id}),
    {error, credential_unbound}.

-doc """
Re-encrypt every version 0 credential under its row's associated data and mark
it version 1. Run once after upgrading, from a database state you trust: it
binds whatever target each row holds when it runs. Idempotent: bound rows are
skipped, and each update applies only to a row still at version 0 with the
ciphertext that was read.
""".
-spec rebind_credentials() -> {ok, #{rebound := non_neg_integer(), failed := [binary()]}}.
rebind_credentials() ->
    Q = kura_query:where(kura_query:from(?SCHEMA), {credential_version, '=', 0}),
    {ok, Rows} = sekisho_repo:all(Q),
    Results = [{maps:get(id, Row), rebind(Row)} || Row <- Rows],
    {ok, #{
        rebound => length([Id || {Id, ok} <- Results]),
        failed => [Id || {Id, error} <- Results]
    }}.

rebind(#{id := Id, format := Format, base_url := BaseUrl, auth_mode := AuthMode} = Row) ->
    #{credential_enc := Enc} = Row,
    try sekisho_crypto:decrypt(Enc, <<>>) of
        Cred ->
            Bound = sekisho_crypto:encrypt(Cred, aad(Id, BaseUrl, Format, AuthMode)),
            updated(
                sekisho_repo:query(
                    ~"UPDATE sekisho_upstreams SET credential_enc = $1, credential_version = 1, updated_at = now() WHERE id = $2 AND credential_version = 0 AND credential_enc = $3",
                    [Bound, Id, Enc]
                )
            )
    catch
        error:decrypt_failed ->
            ?LOG_ERROR(#{event => credential_rebind_failed, upstream_id => Id}),
            error
    end.

updated({ok, _}) -> ok;
updated({error, _}) -> error.

credential(#{id := Id, format := Format, base_url := BaseUrl, auth_mode := AuthMode} = Row) ->
    #{credential_enc := Enc} = Row,
    try
        {ok, sekisho_crypto:decrypt(Enc, aad(Id, BaseUrl, Format, AuthMode))}
    catch
        error:decrypt_failed ->
            ?LOG_ERROR(#{event => credential_decrypt_failed, upstream_id => Id}),
            {error, decrypt_failed}
    end.

target(Id, Format, BaseUrl, AuthMode, Cred) ->
    case headers(AuthMode, Format, Id, Cred) of
        {ok, Headers} ->
            {ok, #{
                base_url => BaseUrl, format => Format, auth_mode => AuthMode, headers => Headers
            }};
        {error, _} = Err ->
            Err
    end.

%% Each field length-prefixed, so no two different rows share associated data.
aad(Id, BaseUrl, Format, AuthMode) ->
    Fields = [~"sekisho.upstream.credential.v1", Id, BaseUrl, Format, AuthMode],
    <<<<(byte_size(Field)):32, Field/binary>> || Field <- Fields>>.

headers(~"api_key", ~"anthropic", _Id, Key) ->
    {ok, [{~"x-api-key", Key}, {~"anthropic-version", ~"2023-06-01"}]};
headers(~"api_key", ~"openai", _Id, Key) ->
    {ok, [{~"authorization", <<"Bearer ", Key/binary>>}]};
headers(~"gcp_oauth", _Format, Id, ServiceAccountJson) ->
    case sekisho_token_cache:token(Id, json:decode(ServiceAccountJson)) of
        {ok, Token} -> {ok, [{~"authorization", <<"Bearer ", Token/binary>>}]};
        {error, _} = Err -> Err
    end.

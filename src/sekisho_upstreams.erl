-module(sekisho_upstreams).
-moduledoc """
The upstream store and resolver. An upstream is a configured provider target;
its credential is encrypted at rest. `resolve/1` turns a stored upstream into a
ready-to-forward target: the base URL plus the auth headers, decrypting the
credential (and minting a GCP token for `gcp_oauth`) transiently.

The credential is encrypted with the row's id, base URL, format and auth mode as
associated data (`credential_version` 1), so a ciphertext moved to another row,
or left in a row whose target was changed, does not decrypt. A row still at
version 0 (encrypted before the binding) does not resolve until the operator
has rebound it: `rebind_credentials/0` lists them, `rebind_credentials/1`
rebinds the ones approved. See ADR 0013.

A `base_url` must be `https` with a host and no userinfo; plain `http` is
accepted only to `localhost` or `127.0.0.0/8`, and the host must be plain
letters, digits, dots, colons and hyphens (no percent-encoding). `create/1` and `rebind_credentials/1` refuse
anything else.
""".

-include_lib("kernel/include/logger.hrl").

-export([create/1, get/1, resolve/1, rebind_credentials/0, rebind_credentials/1]).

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

-doc """
Create an upstream, encrypting its credential at rest. Returns the id, or
`{error, invalid_base_url}` for a `base_url` that is not a safe target.
""".
-spec create(spec()) -> {ok, binary()} | {error, term()}.
create(#{base_url := BaseUrl} = Spec) ->
    case url_host(BaseUrl) of
        {ok, _Host} -> insert(Spec);
        {error, _} = Err -> Err
    end.

insert(#{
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
resolve(#{}) ->
    {error, credential_unbound}.

-doc """
Dry run: list every version 0 row with the target it would be bound to. Changes
nothing. `host` is the host the credential would be sent to, as parsed from
`base_url`, and `base_url_ok` is `false` for a `base_url` that
`rebind_credentials/1` will refuse. Check each `host` before approving the row.
""".
-spec rebind_credentials() -> {ok, [map()]}.
rebind_credentials() ->
    {ok, Rows} = sekisho_repo:all(legacy_rows()),
    {ok, [listed(Row) || Row <- Rows]}.

-doc """
Rebind the approved version 0 rows: `Approved` maps a row id to the `base_url`
the operator checked in the dry run. A row is rebound only if it is still
version 0 with the same ciphertext, `base_url`, `format` and `auth_mode` as when
it was read, and its `base_url` is the approved one and a safe target (see
`create/1`); anything else is refused and left as it is. Refuses everything once `{legacy_credentials, retired}` is
set.
""".
-spec rebind_credentials(#{binary() => binary()}) ->
    {ok, #{rebound := [binary()], refused := [binary()]}} | {error, legacy_retired}.
rebind_credentials(Approved) when is_map(Approved) ->
    case sekisho_crypto:legacy_retired() of
        true ->
            {error, legacy_retired};
        false when map_size(Approved) =:= 0 ->
            {ok, #{rebound => [], refused => []}};
        false ->
            Ids = maps:keys(Approved),
            {ok, Rows} = sekisho_repo:all(kura_query:where(legacy_rows(), {id, in, Ids})),
            Results = [{Id, rebind(Row, maps:get(Id, Approved))} || #{id := Id} = Row <- Rows],
            Rebound = [Id || {Id, rebound} <- Results],
            {ok, #{rebound => Rebound, refused => Ids -- Rebound}}
    end.

listed(#{base_url := BaseUrl} = Row) ->
    Listed = maps:with([id, name, base_url, format, auth_mode], Row),
    Listed#{
        host => parsed_host(BaseUrl), base_url_ok => url_host(BaseUrl) =/= {error, invalid_base_url}
    }.

legacy_rows() ->
    kura_query:where(kura_query:from(?SCHEMA), {credential_version, '=', 0}).

rebind(#{id := Id, base_url := BaseUrl} = Row, BaseUrl) ->
    case url_host(BaseUrl) of
        {ok, _Host} ->
            rebind_approved(Row);
        {error, _} ->
            ?LOG_WARNING(#{
                event => credential_rebind_refused, upstream_id => Id, reason => invalid_base_url
            }),
            refused
    end;
rebind(#{id := Id}, _Approved) ->
    ?LOG_WARNING(#{event => credential_rebind_refused, upstream_id => Id, reason => base_url}),
    refused.

rebind_approved(#{id := Id, base_url := BaseUrl} = Row) ->
    #{format := Format, auth_mode := AuthMode, credential_enc := Enc} = Row,
    try sekisho_crypto:decrypt(Enc, <<>>) of
        Cred ->
            Bound = sekisho_crypto:encrypt(Cred, aad(Id, BaseUrl, Format, AuthMode)),
            updated(
                Id,
                sekisho_repo:query(
                    ~"UPDATE sekisho_upstreams SET credential_enc = $1, credential_version = 1, updated_at = now() WHERE id = $2 AND credential_version = 0 AND credential_enc = $3 AND base_url = $4 AND format = $5 AND auth_mode = $6 RETURNING id",
                    [Bound, Id, Enc, BaseUrl, Format, AuthMode]
                )
            )
    catch
        error:decrypt_failed ->
            ?LOG_ERROR(#{event => credential_rebind_failed, upstream_id => Id}),
            refused
    end.

updated(_Id, {ok, [_]}) ->
    rebound;
updated(Id, _Other) ->
    ?LOG_WARNING(#{event => credential_rebind_refused, upstream_id => Id, reason => changed}),
    refused.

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

url_host(Url) when is_binary(Url) ->
    case uri_string:parse(Url) of
        #{userinfo := _} ->
            {error, invalid_base_url};
        #{scheme := Scheme, host := Host} when is_binary(Scheme), Host =/= <<>> ->
            case plain_host(Host) of
                true -> scheme(string:lowercase(Scheme), Host);
                false -> {error, invalid_base_url}
            end;
        _ ->
            {error, invalid_base_url}
    end;
url_host(_Url) ->
    {error, invalid_base_url}.

%% Letters, digits, dots, colons and hyphens only. `uri_string` keeps a
%% percent-encoded host as written but httpc connects to it decoded, so
%% `https://%65vil.example` would be shown as one host and reach another.
plain_host(Host) ->
    re:run(Host, ~"\\A[A-Za-z0-9.:-]+\\z", [{capture, none}]) =:= match.

scheme(~"https", Host) ->
    {ok, Host};
scheme(~"http", Host) ->
    case loopback(Host) of
        true -> {ok, Host};
        false -> {error, invalid_base_url}
    end;
scheme(_Scheme, _Host) ->
    {error, invalid_base_url}.

loopback(~"localhost") ->
    true;
loopback(Host) ->
    case inet:parse_address(binary_to_list(Host)) of
        {ok, {127, _, _, _}} -> true;
        _ -> false
    end.

parsed_host(Url) when is_binary(Url) ->
    case uri_string:parse(Url) of
        #{host := Host} -> Host;
        _ -> undefined
    end;
parsed_host(_Url) ->
    undefined.

%% Each field length-prefixed, so no two different rows share associated data.
aad(Id, BaseUrl, Format, AuthMode) ->
    Fields = [~"sekisho.upstream.credential.v1", Id, BaseUrl, Format, AuthMode],
    <<<<(byte_size(Field)):32, Field/binary>> || Field <- Fields>>.

headers(~"api_key", ~"anthropic", _Id, Key) ->
    {ok, [{~"x-api-key", Key}, {~"anthropic-version", ~"2023-06-01"}]};
headers(~"api_key", ~"openai", _Id, Key) ->
    {ok, [{~"authorization", <<"Bearer ", Key/binary>>}]};
headers(~"gcp_oauth", _Format, Id, ServiceAccountJson) ->
    case json:decode(ServiceAccountJson) of
        #{} = ServiceAccount -> bearer(sekisho_token_cache:token(Id, ServiceAccount));
        _ -> {error, invalid_credential}
    end.

bearer({ok, Token}) -> {ok, [{~"authorization", <<"Bearer ", Token/binary>>}]};
bearer({error, _} = Err) -> Err.

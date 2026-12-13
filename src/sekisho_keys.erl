-module(sekisho_keys).
-moduledoc """
Virtual-key issuance and verification.

A token is `sk-sekisho-<id>-<secret>`: the `id` is the (non-secret) row id, used
for an O(1) lookup; the `secret` is verified against a per-key salted SHA-256
hash. The plaintext token is returned once at issue time and never stored - the
database holds only `sha256(salt || secret)` and the salt.
""".

-export([issue/3, issue/4, verify/1, revoke/1]).
%% Exported for unit tests (pure, no database).
-export([parse_token/1, hash_secret/2, decode_hex/1, expired/2]).

-define(SCHEMA, sekisho_virtual_key_schema).

-doc """
Issue a virtual key for a team against an upstream, with an optional token
budget (`infinity` for unlimited). Returns the plaintext token once.
""".
-spec issue(binary(), binary(), non_neg_integer() | infinity) ->
    {ok, #{id := binary(), token := binary()}} | {error, term()}.
issue(Team, UpstreamId, Budget) ->
    issue(Team, UpstreamId, Budget, #{}).

-doc """
As `issue/3`, with options. `expires_at` (a `calendar:datetime()` in UTC) sets a
hard expiry, after which the key fails verification; absent means never expires.
`require_run_id => true` refuses requests that do not name their run (ADR 0014).
`cost_limit_micros`, `daily_cost_limit_micros` and `run_cost_limit_micros` set
spend limits in currency micros (ADR 0015).
""".
-spec issue(binary(), binary(), non_neg_integer() | infinity, map()) ->
    {ok, #{id := binary(), token := binary()}} | {error, term()}.
issue(Team, UpstreamId, Budget, Opts) when is_binary(Team), is_binary(UpstreamId), is_map(Opts) ->
    Id = rand_hex(16),
    SecretRaw = crypto:strong_rand_bytes(32),
    SaltRaw = crypto:strong_rand_bytes(16),
    SecretHex = binary:encode_hex(SecretRaw, lowercase),
    Now = calendar:universal_time(),
    Base = #{
        id => Id,
        token_hash => hash_secret(SaltRaw, SecretRaw),
        token_salt => binary:encode_hex(SaltRaw, lowercase),
        team => Team,
        upstream_id => UpstreamId,
        spent_tokens => 0,
        spent_cost_micros => 0,
        enabled => true,
        inserted_at => Now,
        updated_at => Now
    },
    Changes = maybe_limits(maybe_expiry(maybe_budget(Base, Budget), Opts), Opts),
    CS = kura_changeset:cast(?SCHEMA, #{}, Changes, [
        id,
        token_hash,
        token_salt,
        team,
        upstream_id,
        budget_tokens,
        spent_tokens,
        enabled,
        expires_at,
        rpm_limit,
        tpm_limit,
        cost_limit_micros,
        daily_cost_limit_micros,
        run_cost_limit_micros,
        spent_cost_micros,
        require_run_id,
        inserted_at,
        updated_at
    ]),
    case sekisho_repo:insert(CS) of
        {ok, _Row} ->
            {ok, #{id => Id, token => <<"sk-sekisho-", Id/binary, "-", SecretHex/binary>>}};
        {error, _} = Err ->
            Err
    end.

-doc """
Disable a key by id (sets `enabled = false`). Idempotent: revoking an unknown or
already-disabled key returns `ok`. A revoked key fails verification immediately.
""".
-spec revoke(binary()) -> ok | {error, term()}.
revoke(Id) when is_binary(Id) ->
    case
        sekisho_repo:query(
            ~"UPDATE sekisho_virtual_keys SET enabled = false, updated_at = now() WHERE id = $1",
            [Id]
        )
    of
        {ok, _} -> ok;
        {error, _} = Err -> Err
    end.

-doc """
Verify a presented token. Returns the key row on success, or `{error, invalid}`
/ `{error, disabled}` / `{error, expired}`. Never logs the token.
""".
-spec verify(binary()) -> {ok, map()} | {error, invalid | disabled | expired}.
verify(Token) when is_binary(Token) ->
    case parse_token(Token) of
        {ok, Id, SecretHex} -> verify_secret(Id, SecretHex);
        error -> {error, invalid}
    end;
verify(_) ->
    {error, invalid}.

verify_secret(Id, SecretHex) ->
    case decode_hex(SecretHex) of
        {ok, SecretRaw} -> verify_secret_decoded(Id, SecretRaw);
        error -> {error, invalid}
    end.

verify_secret_decoded(Id, SecretRaw) ->
    case sekisho_repo:get(?SCHEMA, Id) of
        {ok, #{token_hash := Hash, token_salt := SaltHex, enabled := Enabled} = Row} ->
            SaltRaw = binary:decode_hex(SaltHex),
            case constant_eq(hash_secret(SaltRaw, SecretRaw), Hash) of
                true when not Enabled -> {error, disabled};
                true -> check_expiry(Row);
                false -> {error, invalid}
            end;
        _ ->
            {error, invalid}
    end.

check_expiry(#{expires_at := ExpiresAt} = Row) ->
    case expired(ExpiresAt, calendar:universal_time()) of
        true -> {error, expired};
        false -> {ok, Row}
    end;
check_expiry(Row) ->
    {ok, Row}.

-doc "True when `ExpiresAt` (or `undefined` = never) is at or before `Now`.".
-spec expired(calendar:datetime() | undefined, calendar:datetime()) -> boolean().
expired(undefined, _Now) ->
    false;
expired(ExpiresAt, Now) ->
    calendar:datetime_to_gregorian_seconds(ExpiresAt) =<
        calendar:datetime_to_gregorian_seconds(Now).

%% A malformed (non-hex / odd-length) secret is an invalid credential, not a
%% crash. Decoding before the database lookup also keeps the 401 response
%% identical whether or not the key id exists.
decode_hex(Hex) ->
    try
        {ok, binary:decode_hex(Hex)}
    catch
        _:_ -> error
    end.

-doc "Parse `sk-sekisho-<id>-<secret>` into its id and secret (hex) parts.".
-spec parse_token(binary()) -> {ok, binary(), binary()} | error.
parse_token(Token) ->
    case binary:split(Token, ~"-", [global]) of
        [~"sk", ~"sekisho", Id, Secret] when byte_size(Id) > 0, byte_size(Secret) > 0 ->
            {ok, Id, Secret};
        _ ->
            error
    end.

-doc "Lowercase hex of `sha256(salt || secret)`.".
-spec hash_secret(binary(), binary()) -> binary().
hash_secret(SaltRaw, SecretRaw) ->
    binary:encode_hex(crypto:hash(sha256, <<SaltRaw/binary, SecretRaw/binary>>), lowercase).

maybe_budget(Base, infinity) -> Base;
maybe_budget(Base, N) when is_integer(N), N >= 0 -> Base#{budget_tokens => N}.

maybe_expiry(Base, #{expires_at := {{_, _, _}, {_, _, _}} = ExpiresAt}) ->
    Base#{expires_at => ExpiresAt};
maybe_expiry(Base, _Opts) ->
    Base.

maybe_limits(Base0, Opts) ->
    Base1 = maybe_limit(Base0, rpm_limit, maps:get(rpm_limit, Opts, undefined)),
    Base2 = maybe_limit(Base1, tpm_limit, maps:get(tpm_limit, Opts, undefined)),
    Base3 = maybe_limit(Base2, cost_limit_micros, maps:get(cost_limit_micros, Opts, undefined)),
    Base4 = maybe_limit(
        Base3, daily_cost_limit_micros, maps:get(daily_cost_limit_micros, Opts, undefined)
    ),
    Base5 = maybe_limit(
        Base4, run_cost_limit_micros, maps:get(run_cost_limit_micros, Opts, undefined)
    ),
    case maps:get(require_run_id, Opts, false) of
        Flag when is_boolean(Flag) -> Base5#{require_run_id => Flag}
    end.

maybe_limit(Base, _Field, undefined) -> Base;
maybe_limit(Base, Field, N) when is_integer(N), N >= 0 -> Base#{Field => N}.

rand_hex(Bytes) ->
    binary:encode_hex(crypto:strong_rand_bytes(Bytes), lowercase).

%% Constant-time comparison over equal-length binaries (no early exit).
constant_eq(A, B) when is_binary(A), is_binary(B), byte_size(A) =:= byte_size(B) ->
    ceq(A, B, 0);
constant_eq(_, _) ->
    false.

ceq(<<>>, <<>>, Acc) -> Acc =:= 0;
ceq(<<X, A/binary>>, <<Y, B/binary>>, Acc) -> ceq(A, B, Acc bor (X bxor Y)).

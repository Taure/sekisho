-module(sekisho_audit_tests).
-include_lib("eunit/include/eunit.hrl").

entry() ->
    #{
        id => ~"abc123",
        event => ~"request",
        virtual_key_id => ~"vk1",
        team => ~"t",
        model => ~"claude",
        detail => #{input_tokens => 11, output_tokens => 7},
        seq => 1,
        inserted_at => {{2026, 6, 1}, {12, 0, 0}}
    }.

canonical_is_deterministic_test() ->
    A = iolist_to_binary(sekisho_audit:canonical(entry())),
    B = iolist_to_binary(sekisho_audit:canonical(entry())),
    ?assertEqual(A, B).

canonical_independent_of_detail_key_order_test() ->
    E1 = entry(),
    E2 = (entry())#{detail => #{output_tokens => 7, input_tokens => 11}},
    ?assertEqual(
        iolist_to_binary(sekisho_audit:canonical(E1)),
        iolist_to_binary(sekisho_audit:canonical(E2))
    ).

canonical_excludes_hash_fields_test() ->
    Base = entry(),
    WithHashes = Base#{prev_hash => ~"deadbeef", entry_hash => ~"cafebabe"},
    ?assertEqual(
        iolist_to_binary(sekisho_audit:canonical(Base)),
        iolist_to_binary(sekisho_audit:canonical(WithHashes))
    ).

entry_hash_chains_on_prev_test() ->
    H1 = sekisho_audit:entry_hash(~"", entry()),
    H2 = sekisho_audit:entry_hash(~"different-prev", entry()),
    ?assertNotEqual(H1, H2),
    ?assertEqual(64, byte_size(H1)).

entry_hash_changes_when_content_changes_test() ->
    H1 = sekisho_audit:entry_hash(~"prev", entry()),
    Tampered = (entry())#{event => ~"tampered"},
    H2 = sekisho_audit:entry_hash(~"prev", Tampered),
    ?assertNotEqual(H1, H2).

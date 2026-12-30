(* Store contract tests over the in-memory Store_fake. The suite itself is
   in contract.ml (shared with test_live_pg.ml). *)

open Agentkb
open Contract

module Fake_harness = struct
  include Store_fake
  let fresh () = Store_fake.create ()
end

module Fake_suite = Suite (Fake_harness)

let () = Alcotest.run "store contract (fake)" [ ("store contract", Fake_suite.cases) ]

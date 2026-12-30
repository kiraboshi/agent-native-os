(** In-memory [Store_sig.S] (hash tables behind one mutex). Used by every
    [dune runtest] and for running the service without PostgreSQL.

    - [with_tx] runs the body directly; when the outermost transaction
      returns [Error] the state is restored to the snapshot taken at its
      start (a failed transaction leaves no trace).
    - [search_lexical] is the same contiguous-substring rule as PostgreSQL:
      score 0 exact title, 10 title prefix, 100 body/title substring.
    - [search_bm25] is a fake: token-overlap count (more shared tokens rank
      first, score is the negated count); [ensure_bm25_index] registers the
      index name and [bm25_index_ready] reports it.
    - [swap_generation] returns [Err.Conflict] ("stale: …") when the active
      pointer or source revision moved. *)

include Store_sig.S

(** A fresh, empty store. *)
val create : unit -> t

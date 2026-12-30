(** Yojson boundary helpers (same shape as agentkb's Json module). *)

let member_opt (k : string) (j : Yojson.Safe.t) : Yojson.Safe.t option =
  match j with `Assoc fields -> List.assoc_opt k fields | _ -> None

let string_opt (k : string) (j : Yojson.Safe.t) : string option =
  match member_opt k j with Some (`String s) -> Some s | _ -> None

let bool_opt (k : string) (j : Yojson.Safe.t) : bool option =
  match member_opt k j with Some (`Bool b) -> Some b | _ -> None

let int_opt (k : string) (j : Yojson.Safe.t) : int option =
  match member_opt k j with Some (`Int n) -> Some n | _ -> None

let list_opt (k : string) (j : Yojson.Safe.t) : Yojson.Safe.t list option =
  match member_opt k j with Some (`List l) -> Some l | _ -> None

let to_string (j : Yojson.Safe.t) : string = Yojson.Safe.to_string j

let of_string (s : string) : (Yojson.Safe.t, string) result =
  match Yojson.Safe.from_string s with j -> Ok j | exception Yojson.Json_error m -> Error m

let assoc (l : (string * Yojson.Safe.t) list) : Yojson.Safe.t = `Assoc l

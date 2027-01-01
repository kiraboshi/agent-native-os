type status = Pending_policy | Awaiting_human | Auto_approved | Signing | Settled | Released

type deny_reason =
  | Human_approval_required
  | Approval_digest_mismatch
  | Invalid_state

let admit_to_signing ~expected_digest (status : status) (witness : Approval.proof option) =
  match status, witness with
  | Auto_approved, _ -> Ok Signing
  | Awaiting_human, Some p -> (
      if String.equal (Approval.extract_digest p) expected_digest then Ok Signing
      else Error Approval_digest_mismatch)
  | Awaiting_human, None -> Error Human_approval_required
  | _ -> Error Invalid_state

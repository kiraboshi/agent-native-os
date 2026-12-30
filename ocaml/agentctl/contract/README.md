# agentctl compatibility fixtures

The OCaml core tests use small JSON fixtures and the Python implementation as
the reference for durable state and command envelopes. The fixture harness is
intentionally independent of the live host: it creates scratch roots and
compares parsed JSON, never running privileged provisioning.

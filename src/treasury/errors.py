"""Typed error vocabulary for Treasury Bank modules and HTTP wire."""


class TreasuryError(Exception):
    """Domain error with a stable machine-readable ``code`` and HTTP status."""

    def __init__(self, code: str, message: str, *, status: int = 400):
        if not isinstance(message, str):
            message = str(message)
        super().__init__(f"{code}: {message}")
        self.code = code
        self.message = message[:400]
        self.status = int(status)

    def to_dict(self) -> dict:
        return {"code": self.code, "message": self.message}


class KeystoreError(TreasuryError):
    def __init__(self, code: str, message: str):
        super().__init__(code, message, status=500)


class AuditIntegrityError(TreasuryError):
    def __init__(self, message: str):
        # Never include raw secrets in message (only sequence / hash prefixes).
        super().__init__("audit_chain_corrupt", message, status=500)

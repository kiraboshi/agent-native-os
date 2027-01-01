#!/usr/bin/python3
"""Entry point for ``treasuryd`` (systemd ExecStart target)."""
import os
import sys

_SRC = os.path.dirname(os.path.abspath(__file__))
if _SRC not in sys.path:
    sys.path.insert(0, _SRC)

from treasury.cli import main  # noqa: E402

if __name__ == "__main__":
    sys.exit(main(prog="treasuryd", default_command="serve"))

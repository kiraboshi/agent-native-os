"""Unit and live Bitcoin Core 31.1 regtest consensus tests for treasury.coin.

Run from worktree root (or any cwd):
    PYTHONPATH=src /usr/bin/python3 -m unittest src/test_treasury_coin.py -v

Every regtest node is loopback-only (``-listen=0``, RPC bound to 127.0.0.1 on a random free
port), owns its own temporary datadir, runs inside a single unittest process invocation, and
is stopped and removed on teardown. ``stdout``/``stderr`` of bitcoind are sent to DEVNULL (never
unread pipes, which would fill and block Core's logger).
"""

from __future__ import annotations

import base64
import http.client
import json
import os
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.parse

_SRC_DIR = os.path.dirname(os.path.abspath(__file__))
if _SRC_DIR not in sys.path:
    sys.path.insert(0, _SRC_DIR)

from treasury import coin  # noqa: E402

BITCOIND = os.environ.get(
    "BITCOIND", "/nix/store/dmlrb2m89pjnkf78v8c7z61kzz78g3qz-bitcoin-31.1/bin/bitcoind"
)
BITCOIN_CLI = os.environ.get(
    "BITCOIN_CLI", "/nix/store/dmlrb2m89pjnkf78v8c7z61kzz78g3qz-bitcoin-31.1/bin/bitcoin-cli"
)

HAS_BITCOIND = os.path.exists(BITCOIND)


class BitcoindRPCError(Exception):
    def __init__(self, code: int, message: str):
        super().__init__(f"RPC error {code}: {message}")
        self.code = code
        self.message = message


def _free_port() -> int:
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    try:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])
    finally:
        s.close()


class RegtestNode:
    """Owns a private loopback-only regtest bitcoind process with zero default wallets."""

    def __init__(self) -> None:
        self.datadir = tempfile.mkdtemp(prefix="tr-reg-")
        self.p2p_port = _free_port()
        self.rpc_port = _free_port()
        self.rpc_user = "regtestuser"
        self.rpc_password = "regtestpass-" + secrets.token_hex(16)
        self.proc: subprocess.Popen[bytes] | None = None
        self._stopped = False
        self._start()

    def _write_conf(self) -> None:
        with open(os.path.join(self.datadir, "bitcoin.conf"), "w", encoding="utf-8") as f:
            f.write("[regtest]\nserver=1\nlisten=0\ntxindex=1\n")

    def _start(self) -> None:
        self._write_conf()
        argv = [
            BITCOIND,
            f"-datadir={self.datadir}",
            "-regtest",
            "-server",
            "-listen=0",
            "-dnsseed=0",
            "-discover=0",
            "-natpmp=0",
            "-printtoconsole=0",
            "-rpcbind=127.0.0.1",
            f"-rpcport={self.rpc_port}",
            f"-rpcuser={self.rpc_user}",
            f"-rpcpassword={self.rpc_password}",
            "-rpcallowip=127.0.0.1",
            "-fallbackfee=0.00001",
            "-mintxfee=0.000001",
            "-txindex=1",
        ]
        # DEVNULL is mandatory: unread PIPE buffers fill at ~64 KiB and freeze Core's logger.
        self.proc = subprocess.Popen(argv, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        deadline = time.monotonic() + 25.0
        last_err: Exception | None = None
        while time.monotonic() < deadline:
            if self.proc.poll() is not None:
                raise RuntimeError(f"bitcoind exited early with code {self.proc.returncode}")
            try:
                info = self.rpc("getblockchaininfo", timeout=3)
                if info.get("chain") == "regtest":
                    return
            except Exception as exc:
                last_err = exc
            time.sleep(0.05)
        self.stop()
        raise RuntimeError(f"bitcoind RPC did not become ready in 25s: {last_err}")

    def rpc(
        self,
        method: str,
        params: object = None,
        wallet: str | None = None,
        timeout: int = 60,
        auth_password: str | None = None,
    ):
        path = "/wallet/" + urllib.parse.quote(wallet, safe="") if wallet else "/"
        body = json.dumps(
            {
                "jsonrpc": "1.0",
                "id": "tr-test",
                "method": method,
                "params": params if params is not None else [],
            }
        ).encode("utf-8")
        pw = self.rpc_password if auth_password is None else auth_password
        token = base64.b64encode(f"{self.rpc_user}:{pw}".encode("utf-8")).decode("ascii")
        conn = http.client.HTTPConnection("127.0.0.1", self.rpc_port, timeout=timeout)
        try:
            conn.request(
                "POST",
                path,
                body,
                {
                    "Authorization": "Basic " + token,
                    "Content-Type": "application/json",
                    "Connection": "close",
                },
            )
            resp = conn.getresponse()
            raw = resp.read()
            if resp.status == 401:
                raise BitcoindRPCError(401, "unauthorized")
            try:
                payload = json.loads(raw.decode("utf-8"))
            except Exception as exc:
                raise RuntimeError(
                    f"non-JSON RPC response status={resp.status}: {raw[:200]!r}"
                ) from exc
            err = payload.get("error")
            if err is not None:
                code = int(err.get("code", -1))
                msg = str(err.get("message", ""))
                raise BitcoindRPCError(code, msg)
            return payload.get("result")
        finally:
            conn.close()

    def create_wallet(
        self,
        name: str,
        descriptors: bool = True,
        disable_private_keys: bool = False,
        blank: bool = False,
    ) -> str:
        self.rpc(
            "createwallet",
            {
                "wallet_name": name,
                "disable_private_keys": disable_private_keys,
                "blank": blank,
                "passphrase": "",
                "avoid_reuse": False,
                "descriptors": descriptors,
                "load_on_startup": False,
            },
        )
        return name

    def wallet_address(self, wallet: str, addr_type: str = "bech32m") -> str:
        return self.rpc("getnewaddress", ["", addr_type], wallet=wallet)

    def mine(self, nblocks: int, address: str | None = None, wallet: str | None = None) -> list[str]:
        addr = address or self.wallet_address(wallet or "miner", "bech32m")
        return self.rpc("generatetoaddress", [nblocks, addr])

    def stop(self) -> None:
        if self._stopped:
            return
        self._stopped = True
        if self.proc is not None:
            if self.proc.poll() is None:
                try:
                    self.rpc("stop", timeout=8)
                except Exception:
                    pass
                try:
                    self.proc.wait(timeout=15)
                except Exception:
                    try:
                        self.proc.terminate()
                        self.proc.wait(timeout=5)
                    except Exception:
                        try:
                            self.proc.kill()
                            self.proc.wait(timeout=5)
                        except Exception:
                            pass
        shutil.rmtree(self.datadir, ignore_errors=True)

    def __enter__(self) -> RegtestNode:
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.stop()


# ---------------------------------------------------------------------------
# Shared regtest helpers reused by test_treasury_psbt.py
# ---------------------------------------------------------------------------


def btc_from_sats_str(sats: int) -> str:
    neg = sats < 0
    s = str(-sats if neg else sats).zfill(9)
    whole, frac = s[:-8], s[-8:]
    out = f"{whole}.{frac}".rstrip("0").rstrip(".")
    return ("-" if neg else "") + (out if out else "0")


def init_funded_wallet(node: RegtestNode, wallet: str = "miner", nblocks: int = 101) -> str:
    node.create_wallet(wallet, descriptors=True)
    miner_addr = node.wallet_address(wallet, "bech32m")
    node.mine(nblocks, miner_addr)
    return miner_addr


def fund_external_script(
    node: RegtestNode,
    wallet: str,
    miner_addr: str,
    script_pubkey: bytes,
    value_sats: int,
    blocks_to_mine: int = 1,
) -> tuple[str, int, coin.TxOut, int]:
    """Send ``value_sats`` to ``script_pubkey`` from ``wallet``, mine, and return outpoint info."""
    addr = coin.p2wscript_to_address(script_pubkey, "bcrt")
    if addr is None:
        raise ValueError("script_pubkey is not a standard segwit script")
    txid = node.rpc("sendtoaddress", [addr, btc_from_sats_str(value_sats)], wallet=wallet)
    heights_before = node.rpc("getblockcount")
    if blocks_to_mine > 0:
        node.mine(blocks_to_mine, miner_addr)
    raw = node.rpc("getrawtransaction", [txid, True])
    vout_idx = None
    for o in raw["vout"]:
        if bytes.fromhex(o["scriptPubKey"]["hex"]) == script_pubkey and round(
            o["value"] * 100_000_000
        ) == value_sats:
            vout_idx = int(o["n"])
            break
    if vout_idx is None:
        raise AssertionError("funding tx did not contain expected script and amount")
    return txid, vout_idx, coin.TxOut(value_sats, script_pubkey), int(heights_before) + blocks_to_mine


def find_outpoint(node: RegtestNode, txid: str, script_pubkey: bytes) -> tuple[int, coin.TxOut]:
    raw = node.rpc("getrawtransaction", [txid, True])
    matches = [
        o
        for o in raw["vout"]
        if bytes.fromhex(o["scriptPubKey"]["hex"]) == script_pubkey
    ]
    if not matches:
        raise AssertionError(f"script {script_pubkey.hex()} not found in tx {txid}")
    o = matches[0]
    val = int(round(o["value"] * 100_000_000))
    return int(o["n"]), coin.TxOut(val, script_pubkey)


def new_privkey() -> tuple[int, bytes]:
    while True:
        b = secrets.token_bytes(32)
        d = int.from_bytes(b, "big")
        if 1 <= d < coin.SECP_N:
            return d, b


def pk_leaf_script(xonly32: bytes) -> bytes:
    """Simple tapscript: <xonly32> OP_CHECKSIG."""
    return coin.push_data(xonly32) + bytes([coin.OP_CHECKSIG])


# Official BIP-340 vectors 0..14 (bitcoin/bips bip-0340/test-vectors.csv).
BIP340_VECTORS = [
    # (index, secret or None, pub, aux or None, msg, sig, expected_valid)
    (
        0,
        "0000000000000000000000000000000000000000000000000000000000000003",
        "F9308A019258C31049344F85F89D5229B531C845836F99B08601F113BCE036F9",
        "0000000000000000000000000000000000000000000000000000000000000000",
        "0000000000000000000000000000000000000000000000000000000000000000",
        "E907831F80848D1069A5371B402410364BDF1C5F8307B0084C55F1CE2DCA821525F66A4A85EA8B71E482A74F382D2CE5EBEEE8FDB2172F477DF4900D310536C0",
        True,
    ),
    (
        1,
        "B7E151628AED2A6ABF7158809CF4F3C762E7160F38B4DA56A784D9045190CFEF",
        "DFF1D77F2A671C5F36183726DB2341BE58FEAE1DA2DECED843240F7B502BA659",
        "0000000000000000000000000000000000000000000000000000000000000001",
        "243F6A8885A308D313198A2E03707344A4093822299F31D0082EFA98EC4E6C89",
        "6896BD60EEAE296DB48A229FF71DFE071BDE413E6D43F917DC8DCF8C78DE33418906D11AC976ABCCB20B091292BFF4EA897EFCB639EA871CFA95F6DE339E4B0A",
        True,
    ),
    (
        2,
        "C90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B14E5C9",
        "DD308AFEC5777E13121FA72B9CC1B7CC0139715309B086C960E18FD969774EB8",
        "C87AA53824B4D7AE2EB035A2B5BBBCCC080E76CDC6D1692C4B0B62D798E6D906",
        "7E2D58D8B3BCDF1ABADEC7829054F90DDA9805AAB56C77333024B9D0A508B75C",
        "5831AAEED7B44BB74E5EAB94BA9D4294C49BCF2A60728D8B4C200F50DD313C1BAB745879A5AD954A72C45A91C3A51D3C7ADEA98D82F8481E0E1E03674A6F3FB7",
        True,
    ),
    (
        3,
        "0B432B2677937381AEF05BB02A66ECD012773062CF3FA2549E44F58ED2401710",
        "25D1DFF95105F5253C4022F628A996AD3A0D95FBF21D468A1B33F8C160D8F517",
        "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF",
        "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF",
        "7EB0509757E246F19449885651611CB965ECC1A187DD51B64FDA1EDC9637D5EC97582B9CB13DB3933705B32BA982AF5AF25FD78881EBB32771FC5922EFC66EA3",
        True,
    ),
    (
        4,
        None,
        "D69C3509BB99E412E68B0FE8544E72837DFA30746D8BE2AA65975F29D22DC7B9",
        None,
        "4DF3C3F68FCC83B27E9D42C90431A72499F17875C81A599B566C9889B9696703",
        "00000000000000000000003B78CE563F89A0ED9414F5AA28AD0D96D6795F9C6376AFB1548AF603B3EB45C9F8207DEE1060CB71C04E80F593060B07D28308D7F4",
        True,
    ),
    (
        5,
        None,
        "EEFDEA4CDB677750A420FEE807EACF21EB9898AE79B9768766E4FAA04A2D4A34",
        None,
        "243F6A8885A308D313198A2E03707344A4093822299F31D0082EFA98EC4E6C89",
        "6CFF5C3BA86C69EA4B7376F31A9BCB4F74C1976089B2D9963DA2E5543E17776969E89B4C5564D00349106B8497785DD7D1D713A8AE82B32FA79D5F7FC407D39B",
        False,
    ),
    (
        6,
        None,
        "DFF1D77F2A671C5F36183726DB2341BE58FEAE1DA2DECED843240F7B502BA659",
        None,
        "243F6A8885A308D313198A2E03707344A4093822299F31D0082EFA98EC4E6C89",
        "FFF97BD5755EEEA420453A14355235D382F6472F8568A18B2F057A14602975563CC27944640AC607CD107AE10923D9EF7A73C643E166BE5EBEAFA34B1AC553E2",
        False,
    ),
    (
        7,
        None,
        "DFF1D77F2A671C5F36183726DB2341BE58FEAE1DA2DECED843240F7B502BA659",
        None,
        "243F6A8885A308D313198A2E03707344A4093822299F31D0082EFA98EC4E6C89",
        "1FA62E331EDBC21C394792D2AB1100A7B432B013DF3F6FF4F99FCB33E0E1515F28890B3EDB6E7189B630448B515CE4F8622A954CFE545735AAEA5134FCCDB2BD",
        False,
    ),
    (
        8,
        None,
        "DFF1D77F2A671C5F36183726DB2341BE58FEAE1DA2DECED843240F7B502BA659",
        None,
        "243F6A8885A308D313198A2E03707344A4093822299F31D0082EFA98EC4E6C89",
        "6CFF5C3BA86C69EA4B7376F31A9BCB4F74C1976089B2D9963DA2E5543E177769961764B3AA9B2FFCB6EF947B6887A226E8D7C93E00C5ED0C1834FF0D0C2E6DA6",
        False,
    ),
    (
        9,
        None,
        "DFF1D77F2A671C5F36183726DB2341BE58FEAE1DA2DECED843240F7B502BA659",
        None,
        "243F6A8885A308D313198A2E03707344A4093822299F31D0082EFA98EC4E6C89",
        "0000000000000000000000000000000000000000000000000000000000000000123DDA8328AF9C23A94C1FEECFD123BA4FB73476F0D594DCB65C6425BD186051",
        False,
    ),
    (
        10,
        None,
        "DFF1D77F2A671C5F36183726DB2341BE58FEAE1DA2DECED843240F7B502BA659",
        None,
        "243F6A8885A308D313198A2E03707344A4093822299F31D0082EFA98EC4E6C89",
        "00000000000000000000000000000000000000000000000000000000000000017615FBAF5AE28864013C099742DEADB4DBA87F11AC6754F93780D5A1837CF197",
        False,
    ),
    (
        11,
        None,
        "DFF1D77F2A671C5F36183726DB2341BE58FEAE1DA2DECED843240F7B502BA659",
        None,
        "243F6A8885A308D313198A2E03707344A4093822299F31D0082EFA98EC4E6C89",
        "4A298DACAE57395A15D0795DDBFD1DCB564DA82B0F269BC70A74F8220429BA1D69E89B4C5564D00349106B8497785DD7D1D713A8AE82B32FA79D5F7FC407D39B",
        False,
    ),
    (
        12,
        None,
        "DFF1D77F2A671C5F36183726DB2341BE58FEAE1DA2DECED843240F7B502BA659",
        None,
        "243F6A8885A308D313198A2E03707344A4093822299F31D0082EFA98EC4E6C89",
        "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F69E89B4C5564D00349106B8497785DD7D1D713A8AE82B32FA79D5F7FC407D39B",
        False,
    ),
    (
        13,
        None,
        "DFF1D77F2A671C5F36183726DB2341BE58FEAE1DA2DECED843240F7B502BA659",
        None,
        "243F6A8885A308D313198A2E03707344A4093822299F31D0082EFA98EC4E6C89",
        "6CFF5C3BA86C69EA4B7376F31A9BCB4F74C1976089B2D9963DA2E5543E177769FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141",
        False,
    ),
    (
        14,
        None,
        "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC30",
        None,
        "243F6A8885A308D313198A2E03707344A4093822299F31D0082EFA98EC4E6C89",
        "6CFF5C3BA86C69EA4B7376F31A9BCB4F74C1976089B2D9963DA2E5543E17776969E89B4C5564D00349106B8497785DD7D1D713A8AE82B32FA79D5F7FC407D39B",
        False,
    ),
]


class CoinHashAndSerializationTests(unittest.TestCase):
    def test_hashes_and_tagged_hash(self) -> None:
        self.assertEqual(coin.hash160(b"").hex(), "b472a266d0bd89c13706a4132ccfb16f7c3b9fcb")
        self.assertEqual(
            coin.sha256(b"abc").hex(),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        )
        self.assertEqual(coin.hash256(b"abc"), coin.sha256(coin.sha256(b"abc")))
        self.assertEqual(coin.hash160(b"abc"), __import__("hashlib").new("ripemd160", coin.sha256(b"abc")).digest())
        t1 = coin.tagged_hash("TapLeaf", b"x")
        self.assertEqual(t1, coin.tagged_hash(b"TapLeaf", b"x"))
        self.assertEqual(len(t1), 32)
        self.assertNotEqual(t1, coin.tagged_hash("Other", b"x"))

    def test_integer_serializers_reject_bool_and_range(self) -> None:
        self.assertEqual(coin.ser_u32_le(0), b"\x00\x00\x00\x00")
        self.assertEqual(coin.ser_u32_le(0x12345678), b"\x78\x56\x34\x12")
        self.assertEqual(coin.ser_u32_be(0x12345678), b"\x12\x34\x56\x78")
        self.assertEqual(coin.ser_i32_le(-1), b"\xff\xff\xff\xff")
        self.assertEqual(coin.ser_i32_le(-(1 << 31)), b"\x00\x00\x00\x80")
        self.assertEqual(coin.ser_u64_le(1 << 40), b"\x00\x00\x00\x00\x00\x01\x00\x00")
        for fn in (coin.ser_u32_le, coin.ser_u32_be, coin.ser_u64_le):
            for bad in (True, False, -1, 1 << 64, 1.5, "1"):
                with self.assertRaises(ValueError):
                    fn(bad)  # type: ignore[arg-type]
        for fn in (coin.ser_u32_le, coin.ser_u32_be):
            with self.assertRaises(ValueError):
                fn(1 << 32)
        for bad in (True, False, -(1 << 31) - 1, 1 << 31):
            with self.assertRaises(ValueError):
                coin.ser_i32_le(bad)

    def test_varint_canonical_and_limits(self) -> None:
        cases = {
            0: "00",
            1: "01",
            252: "fc",
            253: "fdfd00",
            254: "fdfe00",
            65535: "fdffff",
            65536: "fe00000100",
            1_000_000: "fe40420f00",
            0x01FFFFFF: "feffffff01",
        }
        for val, hx in cases.items():
            b = coin.varint(val)
            self.assertEqual(b.hex(), hx)
            got, pos = coin.read_varint(b)
            self.assertEqual((got, pos), (val, len(b)))
        with self.assertRaises(ValueError):
            coin.varint(True)
        for bad_hex in (
            "fdfc00",  # non-canonical u16
            "feffff0000",  # non-canonical u32
            "fffeffffff00000000",  # non-canonical u64
            "fd",  # truncated
            "fd01",
            "fe010203",
            "ff0102",
            "fe00000002",  # >= 0x02000000 limit
            "ffffffffffffffff00",  # u64 huge > limit
        ):
            with self.assertRaises(ValueError, msg=bad_hex):
                coin.read_varint(bytes.fromhex(bad_hex))
        with self.assertRaises(ValueError):
            coin.read_varint(b"\x01", pos=-1)
        with self.assertRaises(ValueError):
            coin.read_varint(b"", pos=0)
        # Non-zero offset parse
        val, npos = coin.read_varint(b"\xaa" + coin.varint(253), 1)
        self.assertEqual((val, npos), (253, 4))

    def test_push_data_and_script_num_vectors(self) -> None:
        self.assertEqual(coin.push_data(b""), b"\x00")
        self.assertEqual(coin.push_data(b"\x01"), b"\x51")
        self.assertEqual(coin.push_data(b"\x10"), b"\x60")
        self.assertEqual(coin.push_data(b"\x81"), b"\x4f")
        self.assertEqual(coin.push_data(b"\x11"), b"\x01\x11")
        self.assertEqual(coin.push_data(b"\x80"), b"\x01\x80")
        self.assertEqual(coin.push_data(b"\x00"), b"\x01\x00")
        self.assertEqual(coin.push_data(b"a" * 75)[:1], bytes([75]))
        self.assertEqual(coin.push_data(b"a" * 76)[:2], b"\x4c\x4c")
        self.assertEqual(coin.push_data(b"a" * 256)[:3], b"\x4d\x00\x01")

        ser_expected = {
            0: b"",
            1: b"\x01",
            -1: b"\x81",
            16: b"\x10",
            17: b"\x11",
            127: b"\x7f",
            128: b"\x80\x00",
            129: b"\x81\x00",
            -128: b"\x80\x80",
            255: b"\xff\x00",
            256: b"\x00\x01",
            1000: b"\xe8\x03",
            -1000: b"\xe8\x83",
        }
        push_expected_hex = {
            0: "00",
            1: "51",
            -1: "4f",
            16: "60",
            17: "0111",
            127: "017f",
            128: "028000",
            129: "028100",
            -128: "028080",
            255: "02ff00",
            256: "020001",
            1000: "02e803",
            -1000: "02e883",
        }
        for n, sb in ser_expected.items():
            self.assertEqual(coin.ser_script_num(n), sb, f"ser_script_num({n})")
            self.assertEqual(coin.push_script_num(n).hex(), push_expected_hex[n])
        with self.assertRaises(ValueError):
            coin.push_script_num(True)


class CoinScriptAndAddressTests(unittest.TestCase):
    def test_p2wpkh_and_p2wsh_scripts(self) -> None:
        # Compressed secp256k1 generator point (well-known pubkey hash 751e76e8...).
        g_pub = coin.pubkey_compressed_33(1)
        self.assertEqual(
            g_pub.hex(),
            "0279be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798",
        )
        self.assertEqual(coin.hash160(g_pub).hex(), "751e76e8199196d454941c45d1b3a323f1433bd6")
        self.assertEqual(
            coin.p2wpkh_script(g_pub).hex(),
            "0014751e76e8199196d454941c45d1b3a323f1433bd6",
        )
        ws = b"\x51"
        self.assertEqual(coin.p2wsh_script(ws), b"\x00\x20" + coin.sha256(ws))
        self.assertNotEqual(coin.p2wsh_script(ws)[2:], coin.hash256(ws))

    def test_bech32_and_bech32m_strict(self) -> None:
        # BIP-173 reference vector for 0014751e76e8199196d454941c45d1b3a323f1433bd6.
        spk = bytes.fromhex("0014751e76e8199196d454941c45d1b3a323f1433bd6")
        addr = coin.bech32_encode_addr("bc", 0, spk[2:])
        self.assertEqual(addr, "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4")
        self.assertEqual(coin.bech32_decode_addr(addr), ("bc", 0, spk[2:]))

        prog_v1 = coin.tap_tweak_pubkey(coin.pubkey_xonly_32(5), None)
        a_v1 = coin.bech32_encode_addr("bcrt", 1, prog_v1)
        hrp, ver, prog = coin.bech32_decode_addr(a_v1)
        self.assertEqual((hrp, ver, prog), ("bcrt", 1, prog_v1))

        # Cross-checksum-spec rejection: v0 + bech32m and v1 + bech32 must fail.
        # Build by hand using internal reference helpers to forge wrong-spec checksums.
        data_v0 = [0] + coin._convertbits(list(spk[2:]), 8, 5, True)
        chk_bad_v0 = coin._bech32_create_checksum("bc", data_v0, coin._BECH32M_CONST)
        wrong_v0_b32m = "bc1" + "".join(coin._BECH_CHARSET[x] for x in data_v0 + chk_bad_v0)
        with self.assertRaises(ValueError):
            coin.bech32_decode_addr(wrong_v0_b32m)

        data_v1 = [1] + coin._convertbits(list(prog_v1), 8, 5, True)
        chk_bad_v1 = coin._bech32_create_checksum("bcrt", data_v1, coin._BECH32_CONST)
        wrong_v1_b32 = "bcrt1" + "".join(coin._BECH_CHARSET[x] for x in data_v1 + chk_bad_v1)
        with self.assertRaises(ValueError):
            coin.bech32_decode_addr(wrong_v1_b32)

        for bad in (
            "",
            "bc1",
            "A" + addr[1:],  # mixed case
            addr.upper().replace("BC1", "BC1") if False else "bC" + addr[2:],
            addr + "qqqqqqq",  # too long / checksum bad
            "bc1" + "a" * 100,
            "bc1zzzzzzzzzz",
            a_v1[:-1] + ("q" if a_v1[-1] != "q" else "p"),
            12345,  # type: ignore[arg-type]
        ):
            try:
                coin.bech32_decode_addr(bad)  # type: ignore[arg-type]
                raise AssertionError(f"should have failed: {bad!r}")
            except ValueError:
                pass

        # Non-canonical padding: append an extra zero 5-bit group before checksum.
        forged_data = data_v0 + [0]  # extra trailing 5-bit group -> invalid leftover bits
        chk_p = coin._bech32_create_checksum("bc", forged_data, coin._BECH32_CONST)
        bad_pad = "bc1" + "".join(coin._BECH_CHARSET[x] for x in forged_data + chk_p)
        with self.assertRaises(ValueError):
            coin.bech32_decode_addr(bad_pad)

    def test_address_script_helpers_and_network_check(self) -> None:
        x = coin.pubkey_xonly_32(42)
        q = coin.tap_tweak_pubkey(x, None)
        a_from_internal = coin.p2tr_address_for_internal_key(x, "bcrt")
        a_from_output = coin.p2tr_address_from_output_key(q, "bcrt")
        self.assertEqual(a_from_internal, a_from_output)
        sp_tr = coin.p2tr_script_from_output_key(q)
        self.assertEqual(sp_tr, b"\x51\x20" + q)
        self.assertEqual(coin.p2tr_address_for_internal_key(x, "bcrt"), a_from_internal)
        self.assertEqual(coin.address_to_scriptpubkey(a_from_internal), sp_tr)
        self.assertEqual(coin.address_to_scriptpubkey(a_from_internal, "bcrt"), sp_tr)
        self.assertEqual(coin.p2wscript_to_address(sp_tr, "bcrt"), a_from_internal)

        sp_wpkh = coin.p2wpkh_script(coin.pubkey_compressed_33(9))
        a_wpkh = coin.p2wscript_to_address(sp_wpkh, "bcrt")
        self.assertIsNotNone(a_wpkh)
        self.assertEqual(coin.address_to_scriptpubkey(a_wpkh or "", "bcrt"), sp_wpkh)
        self.assertIsNone(coin.p2wscript_to_address(b"\x6a\x00", "bcrt"))

        with self.assertRaises(ValueError) as ctx:
            coin.address_to_scriptpubkey(a_from_internal, "bc")
        self.assertIn("wrong_network_address", str(ctx.exception))


class CoinCurveAndSignatureTests(unittest.TestCase):
    def test_secp256k1_point_math(self) -> None:
        self.assertTrue(coin.is_on_curve(coin.SECP_G))
        self.assertFalse(coin.is_on_curve((1, 2)))
        self.assertFalse(coin.is_on_curve(None))
        self.assertFalse(coin.is_on_curve((coin.SECP_P, 0)))
        self.assertEqual(
            coin.lift_x_even(coin.SECP_GX.to_bytes(32, "big")), coin.SECP_G
        )
        with self.assertRaises(ValueError):
            coin.lift_x_even(coin.SECP_P.to_bytes(32, "big"))
        with self.assertRaises(ValueError):
            coin.lift_x_even(b"\x00" * 31)
        # x = 5 is a non-residue on secp256k1 (verify and assert raises).
        non_res = next(
            x for x in range(2, 100) if pow(x * x * x + 7, (coin.SECP_P - 1) // 2, coin.SECP_P) != 1
        )
        with self.assertRaises(ValueError):
            coin.lift_x_even(non_res.to_bytes(32, "big"))

        self.assertEqual(coin.pubkey_point_from_privkey(1), coin.SECP_G)
        p2 = coin.point_mul(2, coin.SECP_G)
        self.assertIsNotNone(p2)
        self.assertEqual(coin.point_add(coin.SECP_G, p2), coin.pubkey_point_from_privkey(3))
        self.assertIsNone(coin.point_mul(coin.SECP_N, coin.SECP_G))
        self.assertEqual(
            coin.pubkey_compressed_33(1).hex(),
            "0279be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798",
        )
        for bad in (0, coin.SECP_N, -1, True):
            with self.assertRaises(ValueError):
                coin.pubkey_point_from_privkey(bad)  # type: ignore[arg-type]

    def test_schnorr_bip340_official_vectors(self) -> None:
        for idx, sk, pk, aux, msg, sig, valid in BIP340_VECTORS:
            with self.subTest(vector=idx):
                pk_b = bytes.fromhex(pk)
                msg_b = bytes.fromhex(msg)
                sig_b = bytes.fromhex(sig)
                self.assertEqual(coin.schnorr_verify(pk_b, msg_b, sig_b), valid)
                if sk is not None:
                    sk_b = bytes.fromhex(sk)
                    aux_b = bytes.fromhex(aux or "00" * 32)
                    self.assertEqual(coin.pubkey_xonly_32(sk_b), pk_b)
                    self.assertEqual(coin.schnorr_sign(sk_b, msg_b, aux_b), sig_b)

    def test_schnorr_random_aux_and_invalid_inputs(self) -> None:
        d, db = new_privkey()
        msg = coin.sha256(b"message")
        s1 = coin.schnorr_sign(db, msg)  # aux_rand=None -> os randomness
        s2 = coin.schnorr_sign(db, msg)
        self.assertNotEqual(s1, s2)
        px = coin.pubkey_xonly_32(db)
        self.assertTrue(coin.schnorr_verify(px, msg, s1))
        self.assertTrue(coin.schnorr_verify(px, msg, s2))
        self.assertFalse(coin.schnorr_verify(px, bytes(32), s1))
        self.assertFalse(coin.schnorr_verify(px, msg, s1[:-1]))
        self.assertFalse(coin.schnorr_verify(px, msg, b"\xff" * 64))
        # Never raises even on non-bytes / non-curve x inputs.
        for bad_args in (
            (b"", b"", b""),
            (b"x" * 32, b"y" * 32, b"z" * 63),
            (None, msg, b"0" * 64),  # type: ignore[arg-type]
            ("str", msg, b"0" * 64),  # type: ignore[arg-type]
        ):
            self.assertFalse(coin.schnorr_verify(*bad_args))
        with self.assertRaises(ValueError):
            coin.schnorr_sign(b"\x00" * 32, msg, b"\x00" * 32)

    def test_taproot_tweak_pubkey_and_privkey(self) -> None:
        coin.lift_x_even(coin.NUMS_XONLY)
        self.assertIs(coin.NUMS_INTERNAL_XONLY, coin.NUMS_XONLY)
        self.assertEqual(
            coin.NUMS_XONLY.hex(),
            "50929b74c1a04954b78b4b6035e97a5e078a5a0f28ec96d547bfee9ace803ac0",
        )
        msg = coin.sha256(b"tweak-check")
        for i in range(16):
            _d, db = new_privkey()
            mr = coin.sha256(f"root-{i}".encode()) if i % 2 == 0 else None
            q_priv = coin.tap_tweak_privkey(db, mr)
            self.assertIsInstance(q_priv, bytes)
            self.assertEqual(len(q_priv), 32)
            ix = coin.pubkey_xonly_32(db)
            out_x = coin.tap_tweak_pubkey(ix, mr)
            self.assertEqual(coin.pubkey_xonly_32(q_priv), out_x)
            sig = coin.schnorr_sign(q_priv, msg)
            self.assertTrue(coin.schnorr_verify(out_x, msg, sig))
        with self.assertRaises(ValueError):
            coin.tap_tweak_pubkey(b"\x00" * 31, None)

    def test_ecdsa_low_s_der_rfc6979_and_openssl_crosscheck(self) -> None:
        d, db = new_privkey()
        pub33 = coin.pubkey_compressed_33(db)
        digest = coin.sha256(b"ecdsa test digest")
        old = coin._HAS_CRYPTOGRAPHY
        try:
            coin._HAS_CRYPTOGRAPHY = True
            s_ossl = coin.ecdsa_sign_der(db, digest)
            self.assertTrue(coin.ecdsa_verify(pub33, digest, s_ossl))
            coin._HAS_CRYPTOGRAPHY = False
            s_pure1 = coin.ecdsa_sign_der(d, digest)
            s_pure2 = coin.ecdsa_sign_der(d, digest)
            self.assertEqual(s_pure1, s_pure2, "RFC6979 must be deterministic")
            self.assertTrue(coin.ecdsa_verify(pub33, digest, s_pure1))
        finally:
            coin._HAS_CRYPTOGRAPHY = old

        # Cross-verify with OpenSSL public key verification (strict DER + prehashed digest).
        try:
            from cryptography.hazmat.primitives import hashes as chashes
            from cryptography.hazmat.primitives.asymmetric import ec as cec
            from cryptography.hazmat.primitives.asymmetric import utils as cutils

            pub_obj = cec.derive_private_key(d, cec.SECP256K1()).public_key()
            for sig in (s_ossl, s_pure1):
                pub_obj.verify(sig, digest, cec.ECDSA(cutils.Prehashed(chashes.SHA256())))
        except ImportError:
            pass

        # Low-s check + high-s acceptance by verifier (per spec) + der_encode_rs bounds.
        r_int, s_int = coin._parse_der_rs(s_pure1)
        self.assertLessEqual(s_int, coin.SECP_N // 2)
        high_s_der = coin.der_encode_rs(r_int, coin.SECP_N - s_int)
        self.assertTrue(coin.ecdsa_verify(pub33, digest, high_s_der))
        for bad_rs in ((0, 1), (1, 0), (coin.SECP_N, 1), (1, True)):
            with self.assertRaises(ValueError):
                coin.der_encode_rs(*bad_rs)  # type: ignore[arg-type]

        # Strict DER parser must reject trailing garbage, non-minimal ints, negative ints.
        self.assertFalse(coin.ecdsa_verify(pub33, digest, s_pure1 + b"\x00"))
        self.assertFalse(coin.ecdsa_verify(pub33, digest, s_pure1[:-1]))
        self.assertFalse(coin.ecdsa_verify(pub33, digest, b"\x31" + s_pure1[1:]))
        nonmin_r = bytes.fromhex("3009020200010203000101")  # r=1 padded non-minimally
        self.assertFalse(coin.ecdsa_verify(pub33, digest, nonmin_r))
        neg_r = bytes.fromhex("3007020181020101")  # negative r without leading 00
        self.assertFalse(coin.ecdsa_verify(pub33, digest, neg_r))
        self.assertFalse(coin.ecdsa_verify(b"\x05" + pub33[1:], digest, s_pure1))
        self.assertFalse(coin.ecdsa_verify(pub33, b"\x00" * 31, s_pure1))

    def test_ecdsa_tampering_and_boundary_scalars(self) -> None:
        digest = coin.sha256(b"ecdsa boundary test")
        for d in (1, coin.SECP_N - 1, coin.SECP_N // 2):
            sig = coin.ecdsa_sign_der(d, digest)
            pub = coin.pubkey_compressed_33(d)
            self.assertTrue(coin.ecdsa_verify(pub, digest, sig))
            self.assertFalse(coin.ecdsa_verify(pub, coin.sha256(b"different"), sig))
            self.assertFalse(coin.ecdsa_verify(coin.pubkey_compressed_33(d % (coin.SECP_N - 2) + 1), digest, sig))
            # Flip one bit in last byte (s value) -> verify False.
            tampered = sig[:-1] + bytes([sig[-1] ^ 0x01])
            self.assertFalse(coin.ecdsa_verify(pub, digest, tampered))
            # Long-form DER sequence length (0x30 0x81 ...) rejected by strict parser.
            long_len = b"\x30\x81" + bytes([len(sig) - 2]) + sig[2:]
            self.assertFalse(coin.ecdsa_verify(pub, digest, long_len))
        with self.assertRaises(ValueError):
            coin.ecdsa_sign_der(0, digest)
        with self.assertRaises(ValueError):
            coin.ecdsa_sign_der(True, digest)
        with self.assertRaises(ValueError):
            coin.ecdsa_sign_der(1, b"\x00" * 31)

    def test_pure_stdlib_import_and_signing(self) -> None:
        code = (
            "import sys; assert sys.modules.get('cryptography') is None; "
            "from treasury import coin, psbt; "
            "assert not coin._HAS_CRYPTOGRAPHY, 'expected pure stdlib mode'; "
            "d=b'\\x01'*32; digest=b'\\x02'*32; "
            "s=coin.ecdsa_sign_der(d, digest); "
            "assert coin.ecdsa_verify(coin.pubkey_compressed_33(d), digest, s); "
            "m=coin.sha256(b'm'); px=coin.pubkey_xonly_32(d); "
            "assert coin.schnorr_verify(px, m, coin.schnorr_sign(d, m, b'\\x00'*32)); "
            "print('PURE_STDLIB_OK')"
        )
        # Run with -S (no site-packages) AND an import hook blocking cryptography to be doubly sure.
        hook = (
            "import sys\n"
            "class _Block:\n"
            "    def find_spec(self, name, path=None, target=None):\n"
            "        if name == 'cryptography' or name.startswith('cryptography.'):\n"
            "            raise ImportError('blocked for pure stdlib test')\n"
            "        return None\n"
            "sys.meta_path.insert(0, _Block())\n"
        )
        env = dict(os.environ, PYTHONPATH=_SRC_DIR)
        res = subprocess.run(
            [sys.executable, "-c", hook + code],
            env=env,
            capture_output=True,
            text=True,
            timeout=30,
        )
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertIn("PURE_STDLIB_OK", res.stdout)


class CoinTransactionTests(unittest.TestCase):
    def _sample_tx(self) -> coin.Tx:
        vin = [
            coin.TxIn(b"\x11" * 32, 1, b"", 0xFFFFFFFE),
            coin.TxIn(b"\x22" * 32, 0, b"", 10),
        ]
        vout = [
            coin.TxOut(100_000, b"\x51\x20" + b"\x33" * 32),
            coin.TxOut(50_000, coin.p2wpkh_script(coin.pubkey_compressed_33(7))),
        ]
        return coin.Tx(
            version=2,
            vin=vin,
            vout=vout,
            locktime=12345,
            witnesses=[[b"\xaa" * 64], [b"\xbb" * 72, b"\x02" + b"\x11" * 32]],
        )

    def test_serialize_parse_weight_txid_wtxid(self) -> None:
        tx = self._sample_tx()
        wit_bytes = tx.serialize(include_witness=True)
        base_bytes = tx.serialize(include_witness=False)
        self.assertEqual(wit_bytes[4:6], b"\x00\x01")
        self.assertNotEqual(base_bytes[4:6], b"\x00\x01")
        self.assertEqual(tx.txid_hex(), coin.hash256(base_bytes)[::-1].hex())
        self.assertEqual(tx.wtxid_hex(), coin.hash256(wit_bytes)[::-1].hex())
        self.assertNotEqual(tx.txid_hex(), tx.wtxid_hex())
        self.assertEqual(tx.weight(), len(base_bytes) * 3 + len(wit_bytes))
        self.assertEqual(tx.vsize(), (tx.weight() + 3) // 4)
        parsed = coin.parse_tx(wit_bytes)
        self.assertEqual(parsed.serialize(), wit_bytes)
        self.assertEqual(parsed.txid_hex(), tx.txid_hex())
        self.assertEqual(parsed.wtxid_hex(), tx.wtxid_hex())
        self.assertEqual(parsed.vin[0].outpoint_str, "11" * 32 + ":1")
        self.assertEqual(coin.tx_from_hex(wit_bytes.hex()).serialize(), wit_bytes)
        # Legacy serialization is accepted by parse_tx and unsigned PSBT uses it.
        parsed_legacy = coin.Tx.parse(base_bytes)
        self.assertIsNone(parsed_legacy.witnesses)
        self.assertEqual(parsed_legacy.serialize(include_witness=False), base_bytes)

    def test_witness_only_change_preserves_txid(self) -> None:
        tx = self._sample_tx()
        tx2 = self._sample_tx()
        tx2.witnesses = [[b"\xcc" * 64], [b"\xdd" * 71]]
        self.assertEqual(tx.txid_hex(), tx2.txid_hex())
        self.assertNotEqual(tx.wtxid_hex(), tx2.wtxid_hex())

    def test_strict_tx_parsing_rejections(self) -> None:
        tx = self._sample_tx()
        raw = tx.serialize()
        with self.assertRaises(ValueError):
            coin.parse_tx(raw + b"\x00")
        with self.assertRaises(ValueError):
            coin.Tx.parse(raw + b"garbage")
        # Allow trailing only when explicitly requested via strip_trailing_check=False.
        t_no_check = coin.Tx.parse(raw + b"\x00", strip_trailing_check=False)
        self.assertEqual(t_no_check.txid_hex(), tx.txid_hex())
        with self.assertRaises(ValueError):
            coin.Tx.parse(raw, allow_witness=False)
        # Superfluous witness record (segwit flag set but all witness stacks empty).
        superfluous = (
            tx.serialize(include_witness=False)[:4]
            + b"\x00\x01"
            + tx.serialize(include_witness=False)[4:-4]
            + b"\x00" * len(tx.vin)
            + tx.serialize(include_witness=False)[-4:]
        )
        with self.assertRaises(ValueError):
            coin.parse_tx(superfluous)
        # Invalid segwit flag 0x02 after marker 0x00.
        bad_flag = raw[:4] + b"\x00\x02" + raw[6:]
        with self.assertRaises(ValueError):
            coin.parse_tx(bad_flag)
        # Non-canonical input count varint (0xfd0100 for 1 input).
        base = tx.serialize(include_witness=False)
        noncanon = base[:4] + b"\xfd\x01\x00" + base[5:]
        with self.assertRaises(ValueError):
            coin.parse_tx(noncanon)
        # Truncations.
        for cut in (1, 5, 10, 40, len(raw) - 3):
            with self.assertRaises(ValueError):
                coin.parse_tx(raw[:cut])
        with self.assertRaises(ValueError):
            coin.tx_from_hex("zz")
        with self.assertRaises(ValueError):
            coin.TxIn(b"\x00" * 31, 0)
        with self.assertRaises(ValueError):
            coin.TxIn(b"\x00" * 32, True)
        with self.assertRaises(ValueError):
            coin.TxOut(True, b"\x51")
        with self.assertRaises(ValueError):
            coin.TxOut(-1, b"\x51")
        with self.assertRaises(ValueError):
            coin.Tx(2, [coin.TxIn(b"\x00" * 32, 0)], [coin.TxOut(1, b"\x51")], 0, [[], []])

    def test_bip143_structure(self) -> None:
        tx = self._sample_tx()
        sp = coin.p2wpkh_script(coin.pubkey_compressed_33(3))
        h_all = coin.bip143_sighash(tx, 0, sp, 100_000, coin.SIGHASH_ALL)
        h_acp = coin.bip143_sighash(
            tx, 0, sp, 100_000, coin.SIGHASH_ALL | coin.SIGHASH_ANYONECANPAY
        )
        self.assertEqual(len(h_all), 32)
        self.assertNotEqual(h_all, h_acp)
        # Changing an unrelated input's sequence affects SIGHASH_ALL but not ACP.
        tx2 = self._sample_tx()
        tx2.vin[1].sequence = 99
        self.assertNotEqual(
            coin.bip143_sighash(tx, 0, sp, 100_000, coin.SIGHASH_ALL),
            coin.bip143_sighash(tx2, 0, sp, 100_000, coin.SIGHASH_ALL),
        )
        self.assertEqual(
            h_acp,
            coin.bip143_sighash(
                tx2, 0, sp, 100_000, coin.SIGHASH_ALL | coin.SIGHASH_ANYONECANPAY
            ),
        )


class TaprootTreeAndVaultUnitTests(unittest.TestCase):
    def test_tapleaf_tapbranch_and_merkle_proofs(self) -> None:
        a = coin.tapbranch_hash(b"\x01" * 32, b"\x02" * 32)
        b = coin.tapbranch_hash(b"\x02" * 32, b"\x01" * 32)
        self.assertEqual(a, b)  # symmetric because children sorted lexicographically
        s0 = pk_leaf_script(coin.pubkey_xonly_32(1))
        s1 = pk_leaf_script(coin.pubkey_xonly_32(2))
        s2 = pk_leaf_script(coin.pubkey_xonly_32(3))
        s3 = pk_leaf_script(coin.pubkey_xonly_32(4))
        s4 = pk_leaf_script(coin.pubkey_xonly_32(5))

        # Single leaf: merkle root == leaf hash directly, control block is 33 bytes.
        root1 = coin.tap_merkle_root([s0])
        self.assertEqual(root1, coin.tapleaf_hash(s0))
        cb1, mr1 = coin.control_block_for_leaf(coin.NUMS_XONLY, [s0], 0)
        self.assertEqual(mr1, root1)
        self.assertEqual(len(cb1), 33)
        self.assertEqual(cb1[1:], coin.NUMS_XONLY)
        ok_x, _ = coin.tap_tweak_pubkey(coin.NUMS_XONLY, root1), None
        self.assertEqual(coin.tap_tweak_pubkey(coin.NUMS_XONLY, root1), ok_x)
        out_key, lh = coin.taproot_output_key_from_control_block(s0, cb1)
        self.assertEqual(out_key, coin.tap_tweak_pubkey(coin.NUMS_XONLY, root1))
        self.assertEqual(lh, coin.tapleaf_hash(s0))
        _, parity_odd = coin.tap_tweak_output_key_and_parity(coin.NUMS_XONLY, root1)
        self.assertEqual(cb1[0] & 1, 1 if parity_odd else 0)

        for scripts in ([s0, s1], [s0, s1, s2], [s0, s1, s2, s3], [s0, s1, s2, s3, s4]):
            mr = coin.tap_merkle_root(scripts)
            for idx, sc in enumerate(scripts):
                proof, mr2 = coin.merkle_proof_for_leaf(scripts, idx)
                self.assertEqual(mr2, mr)
                self.assertEqual(coin.merkle_root_from_proof(coin.tapleaf_hash(sc), proof), mr)
                cb, cb_mr = coin.control_block_for_leaf(coin.NUMS_XONLY, scripts, idx)
                self.assertEqual(cb_mr, mr)
                self.assertEqual(len(cb), 33 + 32 * len(proof))
                cb_out, _ = coin.taproot_output_key_from_control_block(sc, cb)
                self.assertEqual(cb_out, coin.tap_tweak_pubkey(coin.NUMS_XONLY, mr))
                # Lookup by script hex string and by script bytes also supported.
                cb_hex, _ = coin.control_block_for_leaf(coin.NUMS_XONLY, scripts, sc.hex())  # type: ignore[arg-type]
                self.assertEqual(cb_hex, cb)

        for bad_list in ([], ["x"] * 1001):  # type: ignore[list-item]
            with self.assertRaises(ValueError):
                coin.tap_merkle_root(bad_list)  # type: ignore[arg-type]
        with self.assertRaises(ValueError):
            coin.merkle_proof_for_leaf([s0], 1)

    def test_csv_vault_info_and_script_layout(self) -> None:
        _d, db = new_privkey()
        cx = coin.pubkey_xonly_32(db)
        vault = coin.csv_vault_info(cx, 20, hrp="bcrt")
        expected_script = (
            coin.push_script_num(20)
            + bytes([coin.OP_CHECKSEQUENCEVERIFY, coin.OP_DROP])
            + coin.push_data(cx)
            + bytes([coin.OP_CHECKSIG])
        )
        self.assertEqual(vault.leaf_script, expected_script)
        self.assertEqual(vault.merkle_root, vault.leaf_hash)
        self.assertEqual(vault.leaf_hash, coin.tapleaf_hash(vault.leaf_script))
        self.assertEqual(vault.internal_xonly, coin.NUMS_XONLY)
        self.assertEqual(vault.output_key_xonly, coin.tap_tweak_pubkey(coin.NUMS_XONLY, vault.leaf_hash))
        self.assertEqual(vault.script_pubkey, b"\x51\x20" + vault.output_key_xonly)
        self.assertEqual(vault.address, coin.bech32_encode_addr("bcrt", 1, vault.output_key_xonly))
        self.assertEqual(len(vault.control_block), 33)
        self.assertEqual(vault.control_block[1:], coin.NUMS_XONLY)
        stack = coin.csv_clawback_witness_signature_stack(b"\x01" * 64, vault)
        self.assertEqual(stack, [b"\x01" * 64, vault.leaf_script, vault.control_block])

        for bad in (0, -1, 65536, True, 1.5):
            with self.assertRaises(ValueError):
                coin.csv_clawback_script(cx, bad)  # type: ignore[arg-type]
        self.assertEqual(
            len(coin.csv_clawback_script(cx, 1)),
            len(coin.push_script_num(1)) + 3 + len(coin.push_data(cx)),
        )
        self.assertEqual(
            coin.taproot_sighash, coin.tap_sighash
        )

    def test_wif_and_base58check(self) -> None:
        self.assertEqual(coin.base58check_decode(coin.base58check_encode(b"")), b"")
        raw = b"\x00\x00\x00\x01test"
        enc = coin.base58check_encode(raw)
        self.assertTrue(enc.startswith("11"))
        self.assertEqual(coin.base58check_decode(enc), raw)
        bad = enc[:-1] + ("1" if enc[-1] != "1" else "2")
        with self.assertRaises(ValueError):
            coin.base58check_decode(bad)
        d = 0x123456789ABCDEF
        priv_b = d.to_bytes(32, "big")
        w = coin.wif_encode(priv_b, testnet=True)
        dec, is_test = coin.wif_decode(w)
        self.assertEqual((dec, is_test), (priv_b, True))
        wm = coin.wif_encode(priv_b, testnet=False)
        _, is_test2 = coin.wif_decode(wm)
        self.assertFalse(is_test2)


@unittest.skipUnless(HAS_BITCOIND, "bitcoind 31.1 not present")
class RegtestCoinConsensusTests(unittest.TestCase):
    node: RegtestNode
    wallet = "miner"
    miner_addr = ""

    @classmethod
    def setUpClass(cls) -> None:
        cls.node = RegtestNode()
        cls.miner_addr = init_funded_wallet(cls.node, cls.wallet, 101)

    @classmethod
    def tearDownClass(cls) -> None:
        cls.node.stop()

    def test_00_regtest_isolation_and_auth(self) -> None:
        info = self.node.rpc("getblockchaininfo")
        self.assertEqual(info["chain"], "regtest")
        with self.assertRaises(BitcoindRPCError) as ctx:
            self.node.rpc("getblockchaininfo", auth_password="wrong-password")
        self.assertEqual(ctx.exception.code, 401)
        # No default wallet auto-created by bitcoind: listwallets has our explicit miner only.
        self.assertEqual(self.node.rpc("listwallets"), [self.wallet])

    def test_keypath_taproot_sighash_variants_consensus(self) -> None:
        keys = [new_privkey() for _ in range(7)]
        iks = [coin.pubkey_xonly_32(priv_b) for _d, priv_b in keys]
        addrs = [coin.p2tr_address_for_internal_key(x, "bcrt") for x in iks]
        addr_to_idx = {a: i for i, a in enumerate(addrs)}
        txid = self.node.rpc(
            "sendmany", ["", {a: btc_from_sats_str(1_000_000) for a in addrs}], wallet=self.wallet
        )
        self.node.mine(1, self.miner_addr)
        raw = self.node.rpc("getrawtransaction", [txid, True])
        per_key: list[tuple[int, coin.TxOut] | None] = [None] * len(addrs)
        for o in raw["vout"]:
            sp = bytes.fromhex(o["scriptPubKey"]["hex"])
            for a, idx in addr_to_idx.items():
                if coin.address_to_scriptpubkey(a) == sp:
                    per_key[idx] = (int(o["n"]), coin.TxOut(int(round(o["value"] * 100_000_000)), sp))
        self.assertTrue(all(x is not None for x in per_key))

        flags = [
            coin.SIGHASH_DEFAULT,
            coin.SIGHASH_ALL,
            coin.SIGHASH_NONE,
            coin.SIGHASH_SINGLE,
            coin.SIGHASH_ALL | coin.SIGHASH_ANYONECANPAY,
            coin.SIGHASH_NONE | coin.SIGHASH_ANYONECANPAY,
            coin.SIGHASH_SINGLE | coin.SIGHASH_ANYONECANPAY,
        ]
        dest_sp = coin.p2tr_script_from_output_key(coin.tap_tweak_pubkey(iks[0], None))
        accepted_tx: str | None = None
        for i, st in enumerate(flags):
            entry = per_key[i]
            assert entry is not None
            vout_idx, po = entry
            d_int, priv_b = keys[i]
            tin = coin.TxIn(bytes.fromhex(txid)[::-1], vout_idx, b"", 0xFFFFFFFE)
            tx = coin.Tx(
                version=2,
                vin=[tin],
                vout=[coin.TxOut(po.value_sats - 1000, dest_sp)],
                locktime=0,
            )
            digest = coin.taproot_sighash(tx, 0, [po], leaf_hash=None, sighash_type=st)
            q_priv = coin.tap_tweak_privkey(priv_b, None)
            sig = coin.schnorr_sign(q_priv, digest)
            self.assertTrue(coin.schnorr_verify(coin.tap_tweak_pubkey(iks[i], None), digest, sig))
            wit = [sig] if st == coin.SIGHASH_DEFAULT else [sig + bytes([st])]
            tx.witnesses = [wit]
            raw_hex = tx.serialize(include_witness=True).hex()
            res = self.node.rpc("testmempoolaccept", [[raw_hex]])[0]
            self.assertTrue(res["allowed"], f"flag 0x{st:02x} rejected: {res}")
            if st == coin.SIGHASH_DEFAULT:
                accepted_tx = raw_hex
        assert accepted_tx is not None
        sent_txid = self.node.rpc("sendrawtransaction", [accepted_tx])
        self.node.mine(1, self.miner_addr)
        spent_check = self.node.rpc("getrawtransaction", [sent_txid, True])
        self.assertEqual(spent_check["txid"], sent_txid)

        # Invalid tweak or wrong key signature must fail consensus.
        bad_tx = coin.parse_tx(bytes.fromhex(accepted_tx))
        bad_tx.witnesses = [[b"\x00" * 64]]
        res_bad = self.node.rpc("testmempoolaccept", [[bad_tx.serialize().hex()]])[0]
        self.assertFalse(res_bad["allowed"])

    def test_csv_clawback_vault_lifecycle(self) -> None:
        d_child, priv_child = new_privkey()
        child_x = coin.pubkey_xonly_32(priv_child)
        lock_blocks = 20
        vault = coin.csv_vault_info(child_x, lock_blocks, hrp="bcrt")
        self.assertEqual(vault.merkle_root, vault.leaf_hash)
        self.assertEqual(len(vault.control_block), 33)

        amount = 50_000_000
        txid, vout_idx, po, funding_height = fund_external_script(
            self.node, self.wallet, self.miner_addr, vault.script_pubkey, amount, 1
        )
        self.assertEqual(po.value_sats, amount)
        dest_d, dest_priv = new_privkey()
        dest_sp = coin.p2tr_script_from_output_key(coin.pubkey_xonly_32(dest_priv))
        fee = 2000

        def build_clawback(seq: int, wrong_key: bool = False):
            tin = coin.TxIn(bytes.fromhex(txid)[::-1], vout_idx, b"", seq)
            tx = coin.Tx(
                version=2,
                vin=[tin],
                vout=[coin.TxOut(amount - fee, dest_sp)],
                locktime=0,
            )
            digest = coin.taproot_sighash(
                tx, 0, [po], leaf_hash=vault.leaf_hash, sighash_type=coin.SIGHASH_DEFAULT
            )
            sign_b = (priv_child + b"") if not wrong_key else (priv_child[:-1] + bytes([priv_child[-1] ^ 1]))
            skey = (d_child if not wrong_key else d_child ^ 1).to_bytes(32, "big")
            sig = coin.schnorr_sign(skey, digest)
            self.assertTrue(
                coin.schnorr_verify(child_x if not wrong_key else coin.pubkey_xonly_32(skey), digest, sig)
            )
            stack = coin.csv_clawback_witness_signature_stack(sig, vault)
            tx.witnesses = [stack]
            return tx

        # 1) Early spend must be rejected by BIP-68 sequence lock (not script/signature error).
        early_tx = build_clawback(lock_blocks)
        early_hex = early_tx.serialize().hex()
        acc_early = self.node.rpc("testmempoolaccept", [[early_hex]])[0]
        self.assertFalse(acc_early["allowed"])
        self.assertIn("non-BIP68-final", acc_early.get("reject-reason", ""), acc_early)

        # Also sequence with disable flag set bypasses relative lock check -> script CSV itself fails.
        tx_disable = build_clawback(coin.CSV_SEQUENCE_DISABLE_FLAG | lock_blocks)
        acc_dis = self.node.rpc("testmempoolaccept", [[tx_disable.serialize().hex()]])[0]
        self.assertFalse(acc_dis["allowed"])

        # 2) Mine lock_blocks more blocks after confirmation block -> age sufficient.
        self.node.mine(lock_blocks, self.miner_addr)
        tip_after = self.node.rpc("getblockcount")
        self.assertGreaterEqual(tip_after + 1 - funding_height, lock_blocks)

        # Verify wrong key still fails script CHECKSIG after maturity.
        wrong_tx = build_clawback(lock_blocks, wrong_key=True)
        acc_wrong = self.node.rpc("testmempoolaccept", [[wrong_tx.serialize().hex()]])[0]
        self.assertFalse(acc_wrong["allowed"])

        # 3) Mature clawback accepted by mempool AND mined into a block.
        mature_hex = early_tx.serialize().hex()
        acc_mature = self.node.rpc("testmempoolaccept", [[mature_hex]])[0]
        self.assertTrue(acc_mature["allowed"], acc_mature)
        mined_txid = self.node.rpc("sendrawtransaction", [mature_hex])
        self.assertEqual(mined_txid, early_tx.txid_hex())
        self.node.mine(1, self.miner_addr)
        # Recipient output exists with expected value; vault UTXO spent.
        dest_utxo = self.node.rpc("gettxout", [mined_txid, 0])
        self.assertIsNotNone(dest_utxo)
        self.assertEqual(int(round(dest_utxo["value"] * 100_000_000)), amount - fee)
        self.assertIsNone(self.node.rpc("gettxout", [txid, vout_idx]))
        # Recipient script_pubkey matches destination.
        self.assertEqual(bytes.fromhex(dest_utxo["scriptPubKey"]["hex"]), dest_sp)

    def test_multi_leaf_tree_second_leaf_script_path(self) -> None:
        keys = [new_privkey() for _ in range(4)]
        scripts = [pk_leaf_script(coin.pubkey_xonly_32(priv_b)) for _d, priv_b in keys]
        mr = coin.tap_merkle_root(scripts)
        ix = coin.NUMS_XONLY
        addr = coin.p2tr_address_for_internal_key(ix, "bcrt", mr)
        self.assertEqual(coin.p2tr_address_for_internal_key(ix, "bcrt", mr), addr)
        sp = coin.address_to_scriptpubkey(addr)
        txid, vout_idx, po, _h = fund_external_script(
            self.node, self.wallet, self.miner_addr, sp, 10_000_000, 1
        )
        idx = 1  # spend via the SECOND leaf
        proof, proof_mr = coin.merkle_proof_for_leaf(scripts, idx)
        cb, cb_mr = coin.control_block_for_leaf(ix, scripts, idx)
        self.assertEqual(proof_mr, mr)
        self.assertEqual(cb_mr, mr)
        self.assertEqual(len(proof), len(cb[33:]) // 32)
        self.assertEqual(coin.merkle_root_from_proof(coin.tapleaf_hash(scripts[idx]), proof), mr)

        dest_sp = coin.p2tr_script_from_output_key(coin.tap_tweak_pubkey(coin.pubkey_xonly_32(new_privkey()[1]), None))
        tin = coin.TxIn(bytes.fromhex(txid)[::-1], vout_idx, b"", 0xFFFFFFFE)
        tx = coin.Tx(version=2, vin=[tin], vout=[coin.TxOut(po.value_sats - 1500, dest_sp)], locktime=0)
        lh = coin.tapleaf_hash(scripts[idx])
        digest = coin.taproot_sighash(tx, 0, [po], leaf_hash=lh, sighash_type=coin.SIGHASH_DEFAULT)
        sig = coin.schnorr_sign(keys[idx][1], digest)
        tx.witnesses = [[sig, scripts[idx], cb]]
        acc = self.node.rpc("testmempoolaccept", [[tx.serialize().hex()]])[0]
        self.assertTrue(acc["allowed"], acc)
        txid2 = self.node.rpc("sendrawtransaction", [tx.serialize().hex()])
        self.node.mine(1, self.miner_addr)
        self.assertIsNotNone(self.node.rpc("gettxout", [txid2, 0]))

    def test_script_number_push_consensus_vectors(self) -> None:
        nums = [0, 1, -1, 16, 17, 127, 128, 129, -128, 255, 256, 1000, -1000]
        child_d, child_priv = new_privkey()
        child_x = coin.pubkey_xonly_32(child_priv)
        scripts: list[bytes] = []
        addrs: list[str] = []
        for n in nums:
            ref_push = coin.push_data(coin.ser_script_num(n))  # minimal push of known bytes
            # Script: <push_script_num(n)> <ref_push> OP_EQUALVERIFY <child_x> OP_CHECKSIG.
            sc = (
                coin.push_script_num(n)
                + ref_push
                + b"\x88"  # OP_EQUALVERIFY
                + coin.push_data(child_x)
                + bytes([coin.OP_CHECKSIG])
            )
            scripts.append(sc)
            addrs.append(coin.p2tr_address_for_internal_key(coin.NUMS_XONLY, "bcrt", coin.tapleaf_hash(sc)))
        self.assertEqual(len(set(addrs)), len(addrs))
        txid = self.node.rpc(
            "sendmany", ["", {a: btc_from_sats_str(1_000_000) for a in addrs}], wallet=self.wallet
        )
        self.node.mine(1, self.miner_addr)
        dest_sp = coin.p2tr_script_from_output_key(coin.tap_tweak_pubkey(child_x, None))

        for i, (n, sc, addr) in enumerate(zip(nums, scripts, addrs)):
            sp = coin.address_to_scriptpubkey(addr)
            vout_idx, po = find_outpoint(self.node, txid, sp)
            cb, mr_cb = coin.control_block_for_leaf(coin.NUMS_XONLY, [sc], 0)
            self.assertEqual(mr_cb, coin.tapleaf_hash(sc))
            tin = coin.TxIn(bytes.fromhex(txid)[::-1], vout_idx, b"", 0xFFFFFFFE)
            tx = coin.Tx(version=2, vin=[tin], vout=[coin.TxOut(po.value_sats - 1000, dest_sp)], locktime=0)
            digest = coin.taproot_sighash(tx, 0, [po], leaf_hash=coin.tapleaf_hash(sc), sighash_type=coin.SIGHASH_DEFAULT)
            sig = coin.schnorr_sign(child_priv, digest)
            tx.witnesses = [[sig, sc, cb]]
            acc = self.node.rpc("testmempoolaccept", [[tx.serialize().hex()]])[0]
            self.assertTrue(acc["allowed"], f"n={n} failed consensus script check: {acc}")

    def test_script_path_sighash_all_and_acp_and_multinput_index_consensus(self) -> None:
        # 1) CSV script-path SIGHASH_ALL (0x01) and SIGHASH_ALL|ACP (0x81) after CSV maturity.
        _dc, priv_child = new_privkey()
        child_x = coin.pubkey_xonly_32(priv_child)
        vault = coin.csv_vault_info(child_x, 4, hrp="bcrt")
        txid, vout_idx, po, _ = fund_external_script(
            self.node, self.wallet, self.miner_addr, vault.script_pubkey, 6_000_000, 1
        )
        self.node.mine(5, self.miner_addr)
        dest_sp = coin.p2tr_script_from_output_key(coin.tap_tweak_pubkey(child_x, None))
        for st in (coin.SIGHASH_ALL, coin.SIGHASH_ALL | coin.SIGHASH_ANYONECANPAY):
            tin = coin.TxIn(bytes.fromhex(txid)[::-1], vout_idx, b"", 4)
            tx = coin.Tx(version=2, vin=[tin], vout=[coin.TxOut(po.value_sats - 1200, dest_sp)], locktime=0)
            digest = coin.taproot_sighash(tx, 0, [po], leaf_hash=vault.leaf_hash, sighash_type=st)
            sig = coin.schnorr_sign(priv_child, digest)
            stack = coin.csv_clawback_witness_signature_stack(sig + bytes([st]), vault)
            tx.witnesses = [stack]
            acc = self.node.rpc("testmempoolaccept", [[tx.serialize().hex()]])[0]
            self.assertTrue(acc["allowed"], f"script path sighash 0x{st:02x} failed: {acc}")

        # 2) 2-input, 2-output key-path tx: input index 1 commits to input_index=1 and SIGHASH_SINGLE output 1.
        ks = [new_privkey() for _ in range(2)]
        iks2 = [coin.pubkey_xonly_32(kb) for _d, kb in ks]
        ads = [coin.p2tr_address_for_internal_key(x, "bcrt") for x in iks2]
        ft = self.node.rpc(
            "sendmany", ["", {ads[0]: btc_from_sats_str(2_000_000), ads[1]: btc_from_sats_str(2_500_000)}], wallet=self.wallet
        )
        self.node.mine(1, self.miner_addr)
        raw_f = self.node.rpc("getrawtransaction", [ft, True])
        per_addr: dict[str, tuple[int, coin.TxOut]] = {}
        for o in raw_f["vout"]:
            sp_h = o["scriptPubKey"]["hex"]
            for a in ads:
                if coin.address_to_scriptpubkey(a).hex() == sp_h:
                    per_addr[a] = (int(o["n"]), coin.TxOut(int(round(o["value"] * 100_000_000)), bytes.fromhex(sp_h)))
        vin2 = [
            coin.TxIn(bytes.fromhex(ft)[::-1], per_addr[ads[0]][0], b"", 0xFFFFFFFE),
            coin.TxIn(bytes.fromhex(ft)[::-1], per_addr[ads[1]][0], b"", 0xFFFFFFFE),
        ]
        prev2 = [per_addr[ads[0]][1], per_addr[ads[1]][1]]
        out_sp_0 = coin.p2tr_script_from_output_key(iks2[0])
        out_sp_1 = coin.p2tr_script_from_output_key(coin.tap_tweak_pubkey(iks2[1], None))
        tx_multi = coin.Tx(
            version=2,
            vin=vin2,
            vout=[coin.TxOut(prev2[0].value_sats - 1000, out_sp_0), coin.TxOut(prev2[1].value_sats - 1100, out_sp_1)],
            locktime=0,
        )
        # Input index 1 SIGHASH_SINGLE commits to output index 1 only (not output 0).
        d1_s, kb1_s = ks[1]
        q1 = coin.tap_tweak_privkey(kb1_s, None)
        dg_single = coin.taproot_sighash(tx_multi, 1, prev2, leaf_hash=None, sighash_type=coin.SIGHASH_SINGLE)
        tx_mut_other_out = coin.Tx(
            version=2,
            vin=vin2,
            vout=[coin.TxOut(777_777, out_sp_0), tx_multi.vout[1]],  # output 0 mutated!
            locktime=0,
        )
        self.assertEqual(
            dg_single,
            coin.taproot_sighash(tx_mut_other_out, 1, prev2, leaf_hash=None, sighash_type=coin.SIGHASH_SINGLE),
        )
        sig1 = coin.schnorr_sign(q1, dg_single)
        # Spend input 0 via script path (vault not used here; sign input 0 with key path SIGHASH_ALL) -> both inputs signed.
        dg0 = coin.taproot_sighash(tx_multi, 0, prev2, leaf_hash=None, sighash_type=coin.SIGHASH_DEFAULT)
        sig0 = coin.schnorr_sign(coin.tap_tweak_privkey(ks[0][1], None), dg0)
        tx_multi.witnesses = [[sig0], [sig1 + b"\x03"]]
        acc_m = self.node.rpc("testmempoolaccept", [[tx_multi.serialize().hex()]])[0]
        self.assertTrue(acc_m["allowed"], f"multi-input SINGLE at idx1 failed: {acc_m}")

        # Parameter validation errors in taproot_sighash.
        with self.assertRaises(ValueError):
            coin.taproot_sighash(tx_multi, 1, prev2[:1])  # prevouts length mismatch
        with self.assertRaises(ValueError):
            coin.taproot_sighash(tx_multi, 0, prev2, sighash_type=0x80)  # invalid BIP-341 hash_type 0x80
        with self.assertRaises(ValueError):
            coin.taproot_sighash(tx_multi, 0, prev2, sighash_type=0x04)
        tx_no_out_for_1 = coin.Tx(version=2, vin=vin2, vout=[coin.TxOut(1000, out_sp_0)])
        with self.assertRaises(ValueError):
            coin.taproot_sighash(tx_no_out_for_1, 1, prev2, sighash_type=coin.SIGHASH_SINGLE)
        with self.assertRaises(ValueError):
            coin.taproot_sighash(tx_multi, True, prev2)  # bool input_index rejected

    def test_p2wpkh_bip143_and_bitcoind_key_crosscheck(self) -> None:
        d, priv_b = new_privkey()
        pub33 = coin.pubkey_compressed_33(priv_b)
        sp = coin.p2wpkh_script(pub33)
        txid, vout_idx, po, _ = fund_external_script(self.node, self.wallet, self.miner_addr, sp, 5_000_000, 1)
        dest_sp = coin.p2tr_script_from_output_key(coin.tap_tweak_pubkey(coin.NUMS_XONLY, None))
        tin = coin.TxIn(bytes.fromhex(txid)[::-1], vout_idx, b"", 0xFFFFFFFE)
        tx = coin.Tx(version=2, vin=[tin], vout=[coin.TxOut(po.value_sats - 1000, dest_sp)], locktime=0)
        digest = coin.bip143_sighash(tx, 0, sp, po.value_sats, coin.SIGHASH_ALL)
        sig_der = coin.ecdsa_sign_der(priv_b, digest)
        tx.witnesses = [[sig_der + b"\x01", pub33]]
        acc = self.node.rpc("testmempoolaccept", [[tx.serialize().hex()]])[0]
        self.assertTrue(acc["allowed"], acc)

        # bitcoind's own signrawtransactionwithkey must produce a DER signature that verifies
        # against OUR BIP-143 digest (cross-validates digest byte-for-byte against Core's ECDSA hash).
        unsigned_hex = tx.serialize(include_witness=False).hex()
        prevtx_entry = {
            "txid": txid,
            "vout": vout_idx,
            "scriptPubKey": sp.hex(),
            "amount": btc_from_sats_str(po.value_sats),
        }
        core_signed = self.node.rpc(
            "signrawtransactionwithkey",
            {
                "hexstring": unsigned_hex,
                "privkeys": [coin.wif_encode(priv_b, testnet=True)],
                "prevtxs": [prevtx_entry],
            },
        )
        self.assertTrue(core_signed["complete"], core_signed)
        parsed_core = coin.tx_from_hex(core_signed["hex"])
        core_sig_with_flag = parsed_core.witnesses[0][0]  # type: ignore[index]
        core_pub = parsed_core.witnesses[0][1]  # type: ignore[index]
        self.assertEqual(core_pub, pub33)
        self.assertTrue(coin.ecdsa_verify(pub33, digest, core_sig_with_flag[:-1]))
        # Our low-S policy check also applies to Core's signature.
        _r, s_val = coin._parse_der_rs(core_sig_with_flag[:-1])
        self.assertLessEqual(s_val, coin.SECP_N // 2)


if __name__ == "__main__":
    unittest.main()

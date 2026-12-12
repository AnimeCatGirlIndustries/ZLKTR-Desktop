# /// script
# dependencies = ["zeroconf==0.136.0"]
# ///
"""Check a temporary copy of the application using an independent DNS-SD decoder.

Run with --interface LOCAL_IPV4 and --evidence DIR, a new directory outside the repository.
Only a synthetic temporary folder is served. Existing servers are not touched.
The check announces on the selected interface for a few seconds and withdraws
before exiting. Captures and process output go only to the evidence directory.
"""

import argparse
import json
import os
import socket
import struct
import subprocess
import tempfile
import time
from pathlib import Path

from zeroconf import DNSIncoming, DNSOutgoing, DNSQuestion, const

SERVICE = "_zlktr._tcp.local."
GROUP = "224.0.0.251"


def txt_pairs(raw):
    result = {}
    while raw:
        length = raw[0]
        pair, raw = raw[1 : length + 1], raw[length + 1 :]
        key, _, value = pair.partition(b"=")
        result[key] = value
    return result


def receive_ours(sock, name, goodbye=False, timeout=5):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            raw, _ = sock.recvfrom(9000)
        except socket.timeout:
            continue
        message = DNSIncoming(raw)
        if not message.valid:
            continue
        answers = message.answers()
        text = next((r for r in answers if r.type == const._TYPE_TXT and
                     txt_pairs(r.text).get(b"name") == name.encode()), None)
        if text is None or (text.ttl == 0) != goodbye:
            continue
        ptr = next(r for r in answers if r.type == const._TYPE_PTR and r.name == SERVICE)
        srv = next(r for r in answers if r.type == const._TYPE_SRV and r.name == ptr.alias)
        address = next(r for r in answers if r.type == const._TYPE_A and r.name == srv.server)
        assert text.name == ptr.alias and len(answers) == 4
        assert txt_pairs(text.text)[b"kind"] == b"desktop"
        assert all((r.ttl == 0) == goodbye for r in answers)
        return raw, srv.port, address.address, int(txt_pairs(text.text)[b"uid"], 16)
    raise TimeoutError("expected desktop discovery packet was not received")


def exact(sock, count):
    data = b""
    while len(data) < count:
        more = sock.recv(count - len(data))
        if not more:
            raise EOFError("9P server closed early")
        data += more
    return data


def rpc(sock, kind, tag, body):
    sock.sendall(struct.pack("<IBH", 7 + len(body), kind, tag) + body)
    length = struct.unpack("<I", exact(sock, 4))[0]
    assert 7 <= length <= 65536
    reply = exact(sock, length - 4)
    assert reply[0] == kind + 1 and struct.unpack("<H", reply[1:3])[0] == tag
    return reply[3:]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, default=Path("zig-out/bin/zlktr"))
    parser.add_argument("--interface", required=True)
    parser.add_argument("--evidence", type=Path, required=True)
    args = parser.parse_args()
    args.evidence.mkdir(parents=True, exist_ok=True)
    interface = socket.inet_aton(args.interface)
    name = f"Desktop check {os.getpid()}"
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as listener:
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        if hasattr(socket, "SO_REUSEPORT"):
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEPORT, 1)
        listener.bind(("", 5353))
        listener.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, socket.inet_aton(GROUP) + interface)
        listener.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, interface)
        listener.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_TTL, 255)
        listener.settimeout(0.2)
        with socket.socket() as reserved:
            reserved.bind(("127.0.0.1", 0))
            port = reserved.getsockname()[1]
        with tempfile.TemporaryDirectory(prefix="zlktr-discovery-") as root:
            # The application with its headless shell: what it serves and announces is what
            # its store holds at the start, and a code is shown only when asked for.
            data = Path(root, "data")
            data.mkdir()
            shared = Path(root, "shared")
            shared.mkdir()
            Path(shared, "synthetic.wav").write_bytes(b"synthetic test data")
            Path(data, "desktop.conf").write_text(
                f"name = {name}\nport = {port}\nshare = {shared}\ninterface = {args.interface}\n"
            )
            with (args.evidence / "server.stdout.log").open("xb") as out, (args.evidence / "server.stderr.log").open("xb") as err:
                process = subprocess.Popen(
                    [str(args.binary.resolve())], env={**os.environ, "ZLKTR_DATA": str(data)},
                    stdin=subprocess.PIPE, stdout=out, stderr=err,
                )
                try:
                    process.stdin.write(b"show_code\n")
                    process.stdin.flush()
                    first, found_port, address, uid = receive_ours(listener, name)
                    assert found_port == port and address == interface
                    (args.evidence / "announce-1.bin").write_bytes(first)
                    second, *_ = receive_ours(listener, name)
                    (args.evidence / "announce-2.bin").write_bytes(second)
                    time.sleep(1.05)
                    query = DNSOutgoing(const._FLAGS_QR_QUERY)
                    query.add_question(DNSQuestion(SERVICE, const._TYPE_PTR, const._CLASS_IN))
                    listener.sendto(query.packets()[0], (GROUP, 5353))
                    response, response_port, _, response_uid = receive_ours(listener, name)
                    assert response_port == port and response_uid == uid
                    (args.evidence / "query-response.bin").write_bytes(response)
                    with socket.create_connection(("127.0.0.1", port), timeout=3) as client:
                        rpc(client, 100, 65535, struct.pack("<IH", 65536, 6) + b"9P2000")
                        user = b"000000000000007f"  # synthetic peer
                        rpc(client, 102, 1, struct.pack("<IH", 1, len(user)) + user + b"\0\0")
                        challenge = rpc(client, 116, 2, struct.pack("<IQI", 1, 0, 57))[4:]
                        assert len(challenge) == 57 and struct.unpack("<Q", challenge[1:9])[0] == uid
                        # Keep the TCP connection idle during shutdown: this catches
                        # buffered readers that swallow cancellation and hang.
                        process.terminate()
                        goodbye, goodbye_port, _, goodbye_uid = receive_ours(listener, name, goodbye=True)
                        assert goodbye_port == port and goodbye_uid == uid
                        (args.evidence / "goodbye.bin").write_bytes(goodbye)
                        assert process.wait(timeout=5) == 0
                    result = {
                        "announcements": 2, "query_reply": True,
                        "advertised_identity_matches_9p": True,
                        "goodbye_all_ttls_zero": True, "idle_connection_shutdown": True,
                        "reference_decoder": "python-zeroconf 0.136.0",
                    }
                    (args.evidence / "result.json").write_text(json.dumps(result, indent=2) + "\n")
                    print(json.dumps(result))
                finally:
                    if process.poll() is None:
                        process.terminate()
                        try:
                            process.wait(timeout=3)
                        except subprocess.TimeoutExpired:
                            process.kill()
                            process.wait()


if __name__ == "__main__":
    main()

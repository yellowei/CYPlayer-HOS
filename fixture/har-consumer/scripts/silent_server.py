"""A TCP listener that accepts and then says nothing.

The fixture's blackhole case: 10.255.255.1 answers EHOSTUNREACH in under a second, so it
proves the process survives but not that the deadline fires.  This one accepts the
connection and never writes, which is what a stalled/blackholed HTTP server looks like.

    python scripts/silent_server.py 8124
"""
import socket
import sys

PORT = int(sys.argv[1] if len(sys.argv) > 1 else 8124)

srv = socket.socket()
srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
srv.bind(("0.0.0.0", PORT))
srv.listen(8)
held = []
while True:
    conn, addr = srv.accept()
    held.append(conn)          # keep it open, never answer

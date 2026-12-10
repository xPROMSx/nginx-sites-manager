"""DNS for Pebble HTTP-01 in the isolated Fresh runner."""
# Adapted from tests/fresh/fixtures.py in 3x-ui Auto Nginx.
# Copyright (C) 2026 xPROMSx contributors
# SPDX-License-Identifier: GPL-3.0-only
import socket
import socketserver
import struct
import threading

DOMAINS = {f'site{i}.nsm.example'.encode() for i in range(1, 11)} | {b'extra.nsm.example'}


def reply(packet):
    end = 12
    labels = []
    while end < len(packet) and packet[end]:
        size = packet[end]
        labels.append(packet[end + 1:end + 1 + size])
        end += size + 1
    if end + 5 > len(packet):
        return None
    kind, family = struct.unpack_from('!HH', packet, end + 1)
    known = b'.'.join(labels).lower() in DOMAINS
    address = known and kind == 1 and family == 1
    flags = 0x8180 if known else 0x8183
    return (packet[:2] + struct.pack('!5H', flags, 1, int(address), 0, 0)
            + packet[12:end + 5] + (b'\xc0\x0c' + struct.pack('!HHIH', 1, 1, 1, 4)
                                    + socket.inet_aton('127.0.0.1') if address else b''))


class DNS(socketserver.BaseRequestHandler):
    def handle(self):
        packet, sock = self.request
        response = reply(packet)
        if response is not None:
            sock.sendto(response, self.client_address)


class TCPDNS(socketserver.StreamRequestHandler):
    def handle(self):
        self.connection.settimeout(5)
        header = self.rfile.read(2)
        if len(header) != 2:
            return
        length, = struct.unpack('!H', header)
        response = reply(self.rfile.read(length))
        if response is not None:
            self.wfile.write(struct.pack('!H', len(response)) + response)


class TCPServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True


if __name__ == '__main__':
    endpoint = ('127.0.0.1', 1053)
    with socketserver.UDPServer(endpoint, DNS) as udp, TCPServer(endpoint, TCPDNS) as tcp:
        threading.Thread(target=udp.serve_forever, daemon=True).start()
        tcp.serve_forever()

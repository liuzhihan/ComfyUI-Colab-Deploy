#!/usr/bin/env python3
"""纯 Python localtunnel (loca.lt) 客户端 —— cloudflared 的备用通道，不依赖 Node.js。

协议（localtunnel 官方服务端）：
  1) GET https://loca.lt/?new  ->  {"id": "...", "port": 22335, "url": "https://xxx.loca.lt", "max_conn_count": 2}
  2) 与 (loca.lt, port) 建 N 条 TCP 长连接；公网 HTTP 请求会被服务端通过这些连接灌进来，
     我们原样转发到 127.0.0.1:PORT，再把响应写回去。

用法（一般由 scripts/launch.sh 调用，不需要手动跑）：
  python3 scripts/lib/localtunnel.py --port 8188 --conns 8 --url-file /path/public_url.txt
输出：
  your url is: https://xxx.loca.lt
  endpoint ip: 34.42.65.29        # 浏览器第一次打开 loca.lt 时要填的 IP（每 7 天一次）
"""
import argparse
import json
import os
import select
import socket
import sys
import threading
import time
import urllib.parse
import urllib.request

HOST_DEFAULT = "https://loca.lt"


def log(msg):
    print("[lt] " + msg, flush=True)


def fetch_info(host, subdomain=None):
    base = host.rstrip("/")
    url = base + "/" + (subdomain if subdomain else "?new")
    req = urllib.request.Request(url, headers={"User-Agent": "localtunnel/2.0.2", "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read().decode("utf-8"))


def fetch_endpoint_ip(host):
    """loca.lt 认的“隧道宿主机公网 IP”，就是浏览器 consent 页要填的那个。"""
    try:
        req = urllib.request.Request(host.rstrip("/") + "/mytunnelpassword", headers={"User-Agent": "curl/8.0"})
        with urllib.request.urlopen(req, timeout=15) as r:
            ip = r.read().decode("utf-8", "replace").strip()
        if ip:
            return ip
    except Exception:
        pass
    return ""


def relay(remote, local):
    """双向转发；任一侧 EOF 就半关闭另一侧的写端，两侧都结束才返回。"""
    socks = [remote, local]
    try:
        while socks:
            r, _, _ = select.select(socks, [], [], 30)
            if not r:
                continue
            for s in r:
                try:
                    data = s.recv(65536)
                except OSError:
                    return
                if not data:
                    socks.remove(s)
                    other = local if s is remote else remote
                    try:
                        other.shutdown(socket.SHUT_WR)
                    except OSError:
                        pass
                    continue
                other = local if s is remote else remote
                try:
                    other.sendall(data)
                except OSError:
                    return
    finally:
        for s in (remote, local):
            try:
                s.close()
            except OSError:
                pass


def worker(remote_host, remote_port, local_host, local_port, idx, stats):
    while True:
        remote = None
        try:
            remote = socket.create_connection((remote_host, remote_port), timeout=20)
            remote.settimeout(None)
            try:
                remote.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
            except OSError:
                pass
            local = socket.create_connection((local_host, local_port), timeout=15)
            local.settimeout(None)
            stats["conns"] += 1
            relay(remote, local)
        except OSError:
            try:
                if remote is not None:
                    remote.close()
            except OSError:
                pass
            time.sleep(0.5)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, required=True, help="本地端口（ComfyUI 的 PORT）")
    ap.add_argument("--host", default=HOST_DEFAULT, help="localtunnel 服务端，默认 https://loca.lt")
    ap.add_argument("--subdomain", default="", help="可选：请求固定子域（多半已被占用）")
    ap.add_argument("--local-host", default="127.0.0.1")
    ap.add_argument("--conns", type=int, default=8, help="并发隧道连接数（ComfyUI 会同时发很多请求，8 条比较稳）")
    ap.add_argument("--url-file", default="", help="把公网 URL 写到这个文件")
    a = ap.parse_args()

    remote_host = urllib.parse.urlparse(a.host).hostname or a.host

    info = None
    for attempt in range(1, 6):
        try:
            info = fetch_info(a.host, a.subdomain or None)
            break
        except Exception as e:  # noqa: BLE001
            log("第 %d 次申请隧道失败：%s" % (attempt, e))
            time.sleep(2)
    if not info:
        log("申请隧道失败，退出")
        sys.exit(1)

    url = info["url"]
    remote_port = int(info["port"])
    server_max = int(info.get("max_conn_count") or 1)
    conns = max(1, a.conns)

    print("your url is: %s" % url, flush=True)
    endpoint_ip = fetch_endpoint_ip(a.host)
    if endpoint_ip:
        print("endpoint ip: %s" % endpoint_ip, flush=True)
    log("隧道 %s:%d -> %s:%d，连接数 %d（服务端 max_conn_count=%d）" % (remote_host, remote_port, a.local_host, a.port, conns, server_max))

    if a.url_file:
        try:
            os.makedirs(os.path.dirname(a.url_file), exist_ok=True)
            with open(a.url_file, "w", encoding="utf-8") as f:
                f.write(url + "\n")
        except OSError as e:
            log("写 url 文件失败：%s" % e)

    stats = {"conns": 0}
    for i in range(conns):
        threading.Thread(target=worker, args=(remote_host, remote_port, a.local_host, a.port, i, stats), daemon=True).start()

    try:
        while True:
            time.sleep(3600)
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
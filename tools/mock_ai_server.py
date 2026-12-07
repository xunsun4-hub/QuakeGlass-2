#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""模拟一个兼容 OpenAI 格式的本机模型服务（和 Ollama 用同一个端口 11434）。

只用于自动构建时检查应用能否连上本机接口、能否正确处理流式回答；
它不会分析任何数据，回答是固定的文字。

用法：python3 tools/mock_ai_server.py
"""

import json
import socket
import socketserver
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODEL = "mock-model"


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):  # 不往终端打印访问记录
        pass

    def do_GET(self):
        if self.path.rstrip("/") == "/v1/models":
            body = json.dumps({"object": "list", "data": [{"id": MODEL, "object": "model"}]}).encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        else:
            self.send_error(404)

    def do_POST(self):
        if self.path.rstrip("/") != "/v1/chat/completions":
            self.send_error(404)
            return
        length = int(self.headers.get("Content-Length", "0"))
        request = json.loads(self.rfile.read(length) or b"{}")
        turns = request.get("messages", [])
        question = turns[-1].get("content", "") if turns else ""
        first_line = question.strip().splitlines()[0][:40] if question.strip() else ""
        reply = (
            f"（模拟回答，用于自动检查，不是真实的分析）\n"
            f"已收到 {len(turns)} 段对话内容，最后一个问题的开头是：“{first_line}”。\n"
            f"- 这段文字是**逐段发送**的，用来检查流式显示；\n"
            f"- 真实使用时，这里会是本机模型根据列表数据给出的回答。"
        )

        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Connection", "close")
        self.end_headers()
        step = 6
        for start in range(0, len(reply), step):
            chunk = {"choices": [{"index": 0, "delta": {"content": reply[start:start + step]}}]}
            self.wfile.write(f"data: {json.dumps(chunk, ensure_ascii=False)}\n\n".encode("utf-8"))
            self.wfile.flush()
            time.sleep(0.03)
        self.wfile.write(b"data: [DONE]\n\n")
        self.wfile.flush()
        self.close_connection = True


class QuietServer(ThreadingHTTPServer):
    """标准库的 HTTPServer 启动时会反查本机的完整主机名（socket.getfqdn），
    在 macOS 上这一步可能去查询局域网，既慢，又会弹出“允许查找本地网络设备”的对话框。这里跳过它。"""

    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        self.server_name = "localhost"
        self.server_port = self.server_address[1]


class IPv6Server(QuietServer):
    address_family = socket.AF_INET6


if __name__ == "__main__":
    # “localhost”可能先解析成 IPv6 的 ::1，所以 IPv4 和 IPv6 的本机地址都监听。
    servers = [QuietServer(("127.0.0.1", 11434), Handler)]
    try:
        servers.append(IPv6Server(("::1", 11434), Handler))
    except OSError as error:
        print(f"没有监听 IPv6 本机地址：{error}", flush=True)
    for extra in servers[1:]:
        threading.Thread(target=extra.serve_forever, daemon=True).start()
    print("模拟模型服务已启动：http://localhost:11434/v1", flush=True)
    sys.stdout.flush()
    servers[0].serve_forever()

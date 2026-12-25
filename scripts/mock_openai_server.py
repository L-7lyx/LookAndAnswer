#!/usr/bin/env python3
"""极简的 OpenAI 兼容 mock 服务，只用于本地验证 LookAndAnswer 发出去的请求。

用法：
    python3 scripts/mock_openai_server.py 18765
    MOCK_OPENAI_URL=http://127.0.0.1:18765/v1 ./scripts/run_tests.sh

它会把“请求里有没有 image_url”“Authorization 头”“model”“路径”拼进回答正文，
方便测试断言；不保存任何请求内容。
"""
import json
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):  # noqa: N802 (http.server 的命名约定)
        length = int(self.headers.get("Content-Length", 0))
        raw = self.rfile.read(length)
        try:
            body = json.loads(raw)
        except Exception:
            body = {}

        has_image = False
        for message in body.get("messages", []):
            content = message.get("content")
            if isinstance(content, list):
                has_image = has_image or any(
                    isinstance(part, dict) and part.get("type") == "image_url"
                    for part in content
                )

        auth = self.headers.get("Authorization", "none")
        reply = (
            f"IMG={'yes' if has_image else 'no'} "
            f"AUTH={auth} "
            f"MODEL={body.get('model')} "
            f"PATH={self.path}"
        )
        payload = json.dumps(
            {"choices": [{"message": {"role": "assistant", "content": reply}}]}
        ).encode("utf-8")

        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 18765
    HTTPServer(("127.0.0.1", port), Handler).serve_forever()
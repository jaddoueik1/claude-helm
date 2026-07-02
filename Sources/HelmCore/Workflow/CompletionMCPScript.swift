import Foundation

/// The source of the `helm_complete` stdio MCP server (newline-delimited JSON-RPC),
/// generated as text so the app installer (`HookBridge`) and unit tests share one
/// definition. The tool now REQUIRES a `task_id` argument; the shim validates it
/// against the baked-in `HELM_TOKEN` and only POSTs the token to Helm's
/// `/internal/complete` endpoint on a match, so the model must explicitly and
/// correctly name the task it is completing.
public enum CompletionMCPScript {
    public static let python: String = """
        #!/usr/bin/env python3
        # Helm workflow completion MCP server (stdio, newline-delimited JSON-RPC).
        import sys, json, os, urllib.request
        TOKEN = os.environ.get("HELM_TOKEN", "")
        PORT = os.environ.get("HELM_PORT", "8765")
        PAIRING = os.environ.get("HELM_PAIRING", "")
        TOOL = {
            "name": "helm_complete",
            "description": "End the current Helm workflow step. Pass task_id exactly as given in your instructions.",
            "inputSchema": {
                "type": "object",
                "properties": {"task_id": {"type": "string", "description": "The task id given in your instructions."}},
                "required": ["task_id"],
                "additionalProperties": False,
            },
        }
        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\\n"); sys.stdout.flush()
        def ok(mid, res):
            send({"jsonrpc": "2.0", "id": mid, "result": res})
        def post_complete():
            try:
                body = json.dumps({"token": TOKEN}).encode()
                req = urllib.request.Request(
                    "http://127.0.0.1:" + PORT + "/internal/complete", data=body,
                    headers={"Content-Type": "application/json", "x-helm-token": PAIRING})
                urllib.request.urlopen(req, timeout=5)
                return True
            except Exception:
                return False
        def main():
            for line in sys.stdin:
                line = line.strip()
                if not line:
                    continue
                try:
                    msg = json.loads(line)
                except Exception:
                    continue
                method = msg.get("method"); mid = msg.get("id")
                if method == "initialize":
                    ok(mid, {"protocolVersion": msg.get("params", {}).get("protocolVersion", "2025-06-18"),
                             "capabilities": {"tools": {}},
                             "serverInfo": {"name": "helm", "version": "1.0.0"}})
                elif method == "tools/list":
                    ok(mid, {"tools": [TOOL]})
                elif method == "tools/call":
                    params = msg.get("params", {})
                    name = params.get("name")
                    if name == "helm_complete":
                        task_id = (params.get("arguments") or {}).get("task_id", "")
                        if task_id != TOKEN:
                            ok(mid, {"content": [{"type": "text",
                                "text": "task_id mismatch — call helm_complete with task_id='" + TOKEN + "'"}],
                                "isError": True})
                        else:
                            done = post_complete()
                            text = "recorded" if done else "could not reach Helm (it may not be running)"
                            ok(mid, {"content": [{"type": "text", "text": text}]})
                    else:
                        ok(mid, {"content": [{"type": "text", "text": "unknown tool"}], "isError": True})
                elif mid is not None:
                    send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": "method not found"}})
            return 0
        if __name__ == "__main__":
            sys.exit(main())
        """
}

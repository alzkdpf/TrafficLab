"""Verify the two local MCP transports without sending prompts or captured data."""
import asyncio
import json
import os
import signal
import sys


async def check(name, config, tool):
    process = await asyncio.create_subprocess_exec(
        config["command"], *config["args"],
        stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.DEVNULL, limit=4 * 1024 * 1024,
        start_new_session=True,
    )

    async def send(method, params=None, request_id=None):
        payload = {"jsonrpc": "2.0", "method": method, "params": params or {}}
        if request_id is not None:
            payload["id"] = request_id
        process.stdin.write(json.dumps(payload).encode() + b"\n")
        await process.stdin.drain()
        if request_id is None:
            return None
        while line := await process.stdout.readline():
            packet = json.loads(line)
            if packet.get("id") == request_id:
                if "error" in packet:
                    raise RuntimeError("MCP request failed")
                return packet.get("result", {})
        raise RuntimeError("MCP process closed before replying")

    async def exchange():
        await send("initialize", {
            "protocolVersion": "2025-06-18", "capabilities": {},
            "clientInfo": {"name": "TrafficLab connection check", "version": "1"},
        }, 1)
        await send("notifications/initialized")
        tools = await send("tools/list", request_id=2)
        if not any(item.get("name") == tool for item in tools.get("tools", [])):
            raise RuntimeError("Expected MCP tool is missing")
        result = await send("tools/call", {"name": tool, "arguments": {}}, 3)
        if result.get("isError") or not result.get("content"):
            raise RuntimeError("MCP tool did not respond successfully")

    try:
        await asyncio.wait_for(exchange(), timeout=75)
    except Exception as error:
        raise RuntimeError(f"{name}: {type(error).__name__}") from error
    finally:
        if process.returncode is None:
            try:
                os.killpg(process.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            try:
                await asyncio.wait_for(process.wait(), 2)
            except asyncio.TimeoutError:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                await process.wait()


async def main():
    with open(sys.argv[1], encoding="utf-8") as handle:
        servers = json.load(handle)["mcpServers"]
    results = await asyncio.gather(
        check("TrafficLab", servers["trafficlab"], "app_status"),
        check("Chrome DevTools", servers["trafficlab-chrome"], "list_pages"),
        return_exceptions=True,
    )
    failures = [str(result) for result in results if isinstance(result, Exception)]
    if failures:
        print(", ".join(failures))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(asyncio.run(main()))

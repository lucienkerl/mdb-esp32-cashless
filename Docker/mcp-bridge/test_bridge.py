"""Smoke test for the VMflow MCP bridge.

Builds the server from the real OpenAPI spec and lists the generated MCP tools
over the in-memory protocol, asserting the safety deny-list behaves correctly.
Also checks that a tray without a product (product_id null) passes the output
validation, using a mocked upstream API.

Run inside the image, e.g.:
    docker exec mcp-test python test_bridge.py
    docker exec -e MCP_READONLY=true mcp-test python test_bridge.py
"""

import asyncio
import os

import httpx
from fastmcp import Client

import server  # importing builds server.mcp from the env config


async def check_empty_tray() -> None:
    """A slot with no product assigned has product_id = null in the API response."""
    tray = {
        "id": "00000000-0000-0000-0000-000000000001",
        "machine_id": "00000000-0000-0000-0000-000000000002",
        "item_number": 1,
        "product_id": None,
        "capacity": 10,
        "current_stock": 0,
    }
    real_client = httpx.AsyncClient

    def mock_client(**kwargs):
        transport = httpx.MockTransport(lambda _request: httpx.Response(200, json=[tray]))
        return real_client(transport=transport, **kwargs)

    httpx.AsyncClient = mock_client
    try:
        mcp = server.build_server()
    finally:
        httpx.AsyncClient = real_client

    async with Client(mcp) as client:
        result = await client.call_tool("List_machine_traysslots", {})
    assert result.structured_content == {"result": [tray]}, result.structured_content


async def main() -> None:
    async with Client(server.mcp) as client:
        tools = await client.list_tools()

    names = [t.name.lower() for t in tools]
    print("TOOL_COUNT", len(tools))
    for t in tools:
        first_line = (t.description or "").splitlines()[0] if t.description else ""
        print("TOOL", t.name, "|", first_line[:60])

    readonly = os.environ.get("MCP_READONLY", "false").lower() in ("1", "true", "yes", "on")

    assert len(tools) > 0, "no tools generated from the spec"

    # Safety: the destructive device actions must never be exposed (check tool names,
    # not descriptions — read tools legitimately mention words like "created").
    assert not any("trigger" in n for n in names), "trigger-ota tool leaked into the tool list!"
    assert not any("configuration" in n for n in names), "send-config tool leaked into the tool list!"

    if readonly:
        # Only read (GET) tools survive; every write verb is gone.
        assert not any(n.startswith(("create", "update", "delete", "send")) for n in names), (
            "a write tool survived readonly mode: %s" % names
        )
    else:
        assert any(n.startswith("send") for n in names), "send-credit should be available in default mode"
        assert any("machine" in n and n.startswith("list") for n in names), "read tools should be available"

    await check_empty_tray()

    print("RESULT OK readonly=%s tools=%d" % (readonly, len(tools)))


if __name__ == "__main__":
    asyncio.run(main())

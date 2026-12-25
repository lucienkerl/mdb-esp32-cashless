"""Smoke test for the VMflow MCP bridge.

Builds the server from the real OpenAPI spec and lists the generated MCP tools
over the in-memory protocol, asserting the safety deny-list behaves correctly.
Also calls a few tools against a mocked upstream API, to check null values and the
query parameters and headers that are sent.

Run inside the image, e.g.:
    docker exec mcp-test python test_bridge.py
    docker exec -e MCP_READONLY=true mcp-test python test_bridge.py
"""

import asyncio
import os

import httpx
from fastmcp import Client

import server  # importing builds server.mcp from the env config


async def call_mocked(tool: str, arguments: dict, response: object) -> tuple[object, httpx.Request]:
    """Call a tool against a mocked upstream; return its result and the request sent."""
    sent: list[httpx.Request] = []

    def upstream(request: httpx.Request) -> httpx.Response:
        sent.append(request)
        return httpx.Response(200, json=response)

    real_client = httpx.AsyncClient
    httpx.AsyncClient = lambda **kwargs: real_client(transport=httpx.MockTransport(upstream), **kwargs)
    try:
        mcp = server.build_server()
    finally:
        httpx.AsyncClient = real_client

    async with Client(mcp) as client:
        result = await client.call_tool(tool, arguments)
    return result.structured_content, sent[0]


async def check_calls(readonly: bool) -> None:
    # A slot with no product assigned has product_id = null in the API response.
    tray = {
        "id": "00000000-0000-0000-0000-000000000001",
        "machine_id": "00000000-0000-0000-0000-000000000002",
        "item_number": 1,
        "product_id": None,
        "capacity": 10,
        "current_stock": 0,
    }
    result, request = await call_mocked("List_machine_traysslots", {}, [tray])
    assert result == {"result": [tray]}, result
    assert request.url.params["limit"] == "20", "reads must be capped by default"

    condition = "(product_id.is.null)"
    _, request = await call_mocked("List_machine_traysslots", {"and": condition, "limit": 5}, [])
    assert request.url.params["and"] == condition, request.url
    assert request.url.params["limit"] == "5", request.url

    if not readonly:
        _, request = await call_mocked("Create_a_product", {"name": "Test"}, [{"id": tray["id"]}])
        assert request.headers["Prefer"] == "return=representation"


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

    # Every list tool can be paged, sorted and filtered.
    for t in tools:
        if t.name.startswith("List"):
            missing = {"limit", "offset", "order", "select", "and"} - t.inputSchema["properties"].keys()
            assert not missing, "%s lacks %s" % (t.name, missing)

    await check_calls(readonly)

    print("RESULT OK readonly=%s tools=%d" % (readonly, len(tools)))


if __name__ == "__main__":
    asyncio.run(main())

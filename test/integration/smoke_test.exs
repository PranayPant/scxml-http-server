defmodule ScxmlHttpEngine.Integration.SmokeTest do
  @moduledoc """
  End-to-end smoke test that boots the **real** HTTP listener (Bandit) and
  drives the full lifecycle over an actual TCP socket — no `Plug.Test`
  short-circuit, no mocked `ScxmlEngine` facade.

            POST /statecharts          (register + start an instance)
          → POST /instances/:id/events ("next")
          → GET  /instances/:id        (snapshot; assert red → green)
          → DELETE /instances/:id      (stop + remove)

  Tagged `@tag :e2e`, so it is excluded from the default `mix test` (see the
  `test` alias in `mix.exs`) and run explicitly with `mix test --only e2e`.

  Relies on `port: 0` (OS-assigned ephemeral port) set in `config/test.exs`,
  discovered at runtime through ThousandIsland (Bandit's adapter).
  """

  use ExUnit.Case, async: false

  alias ScxmlHttpEngine.TestSupport

  @moduletag :e2e
  @moduletag timeout: 15_000

  setup_all do
    base_url = "http://127.0.0.1:#{assigned_port()}"
    instance_id = TestSupport.unique_id("e2e_traffic")
    %{base_url: base_url, instance_id: instance_id}
  end

  test "full lifecycle end-to-end over a real socket", %{
    base_url: base,
    instance_id: instance_id
  } do
    # 1. POST /statecharts — register + start an instance
    body = Jason.encode!(%{document: TestSupport.document(), instance_id: instance_id})
    {201, %{"execution_status" => "idle"} = created} = request(:post, base, "/statecharts", body)

    assert created["instance_id"] == instance_id
    assert created["configuration"] == ["red"]
    assert created["active_states"] == [%{"id" => "red", "status" => "running", "type" => "atomic"}]
    assert created["done"] == false

    # 2. POST /instances/:id/events — step "next" → red → green
    event_body = Jason.encode!(%{name: "next", data: %{}})
    {200, snapshot} = request(:post, base, "/instances/#{instance_id}/events", event_body)

    assert snapshot["configuration"] == ["green"]
    assert snapshot["execution_status"] == "running"
    assert snapshot["active_states"] == [%{"id" => "green", "status" => "running", "type" => "atomic"}]

    # 3. GET /instances/:id — snapshot reflects the settled state
    {200, snapshot} = request(:get, base, "/instances/#{instance_id}", nil)
    assert snapshot["configuration"] == ["green"]

    # 4. DELETE /instances/:id — stop + remove
    {200, %{"deleted" => true}} = request(:delete, base, "/instances/#{instance_id}", nil)

    # 5. Confirm it's gone
    {404, _} = request(:get, base, "/instances/#{instance_id}", nil)
  end

  # ---------------------------------------------------------------------------
  # HTTP helpers (real socket via :httpc)
  # ---------------------------------------------------------------------------

  defp request(method, base, path, body) do
    url = String.to_charlist(base <> path)

    # :httpc needs a 4-tuple {URL, Headers, ContentType, Body} for body-carrying
    # methods (POST/PUT), and a 2-tuple {URL, Headers} for header-only methods
    # (GET/DELETE) — passing a body to GET makes :httpc return :invalid_request.
    req =
      case method do
        :post -> {url, [], ~c"application/json", String.to_charlist(body || "")}
        _ -> {url, []}
      end

    {:ok, {{_http, status, _reason}, _resp_headers, resp_body}} =
      :httpc.request(method, req, [], body_format: :binary)

    payload =
      case resp_body do
        "" -> %{}
        json -> Jason.decode!(json)
      end

    {status, payload}
  end

  # ---------------------------------------------------------------------------
  # Discover the OS-assigned ephemeral port from the running Bandit listener
  # ---------------------------------------------------------------------------

  # The application is auto-started (test env) on `port: 0`; Bandit runs as a
  # ThousandIsland listener under `ScxmlHttpEngine.Supervisor`. Walk the
  # supervisor for the Bandit child and read the real `{ip, port}` it bound to
  # via `ThousandIsland.listener_info/1` → `{:ok, {ip, port}}`.
  defp assigned_port do
    bandit_pid =
      ScxmlHttpEngine.Supervisor
      |> Supervisor.which_children()
      |> Enum.find_value(fn
        {_id, pid, _type, _modules} when is_pid(pid) -> pid
        _ -> nil
      end)

    {:ok, {_ip, port}} = ThousandIsland.listener_info(bandit_pid)
    port
  end
end

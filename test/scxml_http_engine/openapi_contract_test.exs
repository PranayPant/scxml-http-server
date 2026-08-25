defmodule ScxmlHttpEngine.OpenApiContractTest do
  @moduledoc """
  Validates that the handlers' live responses conform to the OpenAPI schema
  contract declared in `ScxmlHttpEngine.OpenApi.Schemas` (`Snapshot`,
  `StateInfo`, `Error`, `DeletedResponse`).

  Without this, the published `openapi.json` can drift from what handlers
  actually emit — a contract break that only surfaces at release time. This
  test drives the router and asserts each response body against the *required
  fields and enums* of the schema it declares, so the spec and behavior stay
  in sync.

  (Explicit/structural assertions are used rather than the OpenApiSpex cast
  API because the installed OpenApiSpex version's `assert_schema` requires the
  full `%OpenApi.OpenApi{}` spec + title resolution; structural validation is
  deterministic and keeps this guard self-contained.)
  """

  use ExUnit.Case, async: false

  import Plug.Conn
  import Plug.Test

  alias ScxmlHttpEngine.Router
  alias ScxmlHttpEngine.TestSupport

  @snapshot_required ~w(instance_id configuration done execution_status active_states)
  @execution_statuses ~w(idle running completed error)
  @state_types ~w(atomic compound parallel final history)
  @state_statuses ~w(running completed error)

  setup do
    instance_id = TestSupport.unique_id("openapi")
    {:ok, instance_id: instance_id}
  end

  defp call(method, path, body) do
    conn =
      method
      |> conn(path, body)
      |> put_req_header("content-type", "application/json")

    Router.call(conn, [])
  end

  defp json_body(conn), do: Jason.decode!(conn.resp_body)

  # Register a fresh traffic-light instance and return its snapshot body.
  defp register_and_decode(instance_id) do
    body = Jason.encode!(%{document: TestSupport.document(), instance_id: instance_id})
    conn = call(:post, "/statecharts", body)
    assert conn.status == 201
    json_body(conn)
  end

  # Snapshot: must have all required keys, valid execution_status, and each
  # active_states entry must be a valid StateInfo.
  defp assert_snapshot_conforms!(payload) do
    assert payload |> Map.keys() |> Enum.sort() == Enum.sort(@snapshot_required ++ ["datamodel"])
    assert payload["execution_status"] in @execution_statuses
    assert is_boolean(payload["done"])
    assert is_list(payload["active_states"])

    Enum.each(payload["active_states"], fn state ->
      assert is_binary(state["id"])
      assert state["status"] in @state_statuses
      assert state["type"] in @state_types
    end)
  end

  defp assert_error_conforms!(payload) do
    assert Map.has_key?(payload, "error")
    assert is_binary(payload["error"])
  end

  defp assert_deleted_conforms!(payload) do
    assert payload == %{"deleted" => true}
  end

  test "POST /statecharts 201 body conforms to the Snapshot schema", %{instance_id: id} do
    assert_snapshot_conforms!(register_and_decode(id))
  end

  test "POST /instances/:id/events 200 body conforms to the Snapshot schema", %{instance_id: id} do
    register_and_decode(id)
    event_conn = call(:post, "/instances/#{id}/events", Jason.encode!(%{name: "next"}))
    assert event_conn.status == 200
    assert_snapshot_conforms!(json_body(event_conn))
  end

  test "GET /instances/:id 200 body conforms to the Snapshot schema", %{instance_id: id} do
    register_and_decode(id)
    get_conn = call(:get, "/instances/#{id}", "")
    assert get_conn.status == 200
    assert_snapshot_conforms!(json_body(get_conn))
  end

  test "DELETE /instances/:id 200 body conforms to the DeletedResponse schema", %{instance_id: id} do
    register_and_decode(id)
    del_conn = call(:delete, "/instances/#{id}", "")
    assert del_conn.status == 200
    assert_deleted_conforms!(json_body(del_conn))
  end

  test "error responses conform to the Error schema", %{instance_id: id} do
    bad = call(:post, "/statecharts", Jason.encode!(%{document: Jason.encode!(%{scxml: "garbage"})}))
    assert bad.status == 400
    assert_error_conforms!(json_body(bad))

    missing = call(:get, "/instances/#{id}", "")
    assert missing.status == 404
    assert_error_conforms!(json_body(missing))
  end

  test "each active_states entry conforms to the StateInfo schema", %{instance_id: id} do
    payload = register_and_decode(id)

    Enum.each(payload["active_states"], fn state ->
      assert is_binary(state["id"])
      assert state["status"] in @state_statuses
      assert state["type"] in @state_types
    end)
  end
end

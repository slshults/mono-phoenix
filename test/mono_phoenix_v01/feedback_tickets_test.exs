defmodule MonoPhoenixV01.FeedbackTicketsTest do
  # Tesla.Mock stands in for PostHog here (see test_helper.exs), so these
  # check the request we build, not that PostHog accepts it.
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias MonoPhoenixV01.FeedbackTickets

  defp mock(status, body \\ %{}) do
    test = self()

    Tesla.Mock.mock(fn env ->
      send(test, {:request, env})
      %Tesla.Env{status: status, body: body}
    end)
  end

  test "posts to the widget message endpoint with the token, Origin and a fresh session" do
    mock(200, %{"ticket_id" => "abc"})

    assert :ok = FeedbackTickets.create("it is wrong here", %{content_type: "Play Summary"}, nil)
    assert_received {:request, env}

    assert env.method == :post
    assert env.url == "https://us.i.posthog.com/api/conversations/v1/widget/message"
    assert Tesla.get_header(env, "x-conversations-token") =~ ~r/\A[\w-]{40,}\z/
    assert Tesla.get_header(env, "origin") == "https://www.shakespeare-monologues.org"

    body = Jason.decode!(env.body)
    assert body["message"] == "it is wrong here"
    assert body["traits"] == %{"content_type" => "Play Summary"}
    assert body["distinct_id"] =~ ~r/\Aai_feedback_dev_/
    assert {:ok, _} = Ecto.UUID.cast(body["widget_session_id"])
  end

  test "uses a new widget session for every ticket" do
    mock(200)

    :ok = FeedbackTickets.create("one two three", %{}, nil)
    :ok = FeedbackTickets.create("one two three", %{}, nil)
    assert_received {:request, first}
    assert_received {:request, second}

    refute Jason.decode!(first.body)["widget_session_id"] == Jason.decode!(second.body)["widget_session_id"]
  end

  test "returns an error and logs the status for a non-2xx response" do
    mock(403, %{"error" => "Origin not allowed"})

    log = capture_log(fn -> assert {:error, {:http_status, 403}} = FeedbackTickets.create("x y z", %{}) end)
    assert log =~ "HTTP 403"
    refute log =~ "x y z"
  end

  test "returns an error for a transport failure" do
    Tesla.Mock.mock(fn _env -> {:error, :timeout} end)

    log = capture_log(fn -> assert {:error, :timeout} = FeedbackTickets.create("x y z", %{}) end)
    assert log =~ "timeout"
  end

  describe "the ticket's distinct_id" do
    defp sent_distinct_id(secret) do
      :ok = FeedbackTickets.create("one two three", %{}, secret)
      assert_received {:request, env}
      body = Jason.decode!(env.body)
      refute Map.has_key?(body, "identity_hash")
      assert {:ok, _} = Ecto.UUID.cast(body["widget_session_id"])
      body["distinct_id"]
    end

    test "is derived from the secret, so it can't be guessed and merged" do
      mock(200)

      id = sent_distinct_id("test-secret")
      # Pinned: changing the tag would move every prod ticket to a new person.
      assert id == "ai_feedback_fff88cd83a59e01058e9427a6ceaae05"
      assert sent_distinct_id("test-secret") == id
      refute sent_distinct_id("other-secret") == id
      refute id =~ "@"
    end

    test "is random per ticket without a secret, so nothing public can be merged" do
      mock(200)

      first = sent_distinct_id(nil)
      assert first =~ ~r/\Aai_feedback_dev_/
      refute sent_distinct_id("") == first
    end
  end

  describe "person_uuid/2" do
    @uuid "3d359718-6f00-5ad8-a4f9-eaa49988e397"

    test "looks the person up by distinct_id with the personal API key" do
      mock(200, %{"results" => [%{"uuid" => @uuid}]})

      assert FeedbackTickets.person_uuid("patron@example.com", "phx_key") == @uuid
      assert_received {:request, env}
      assert env.method == :get
      assert env.url == "https://us.posthog.com/api/projects/55178/persons/"
      assert {"distinct_id", "patron@example.com"} in Enum.map(env.query, fn {k, v} -> {to_string(k), v} end)
      assert Tesla.get_header(env, "authorization") == "Bearer phx_key"
    end

    test "is nil without a key, and makes no request" do
      mock(200, %{"results" => [%{"uuid" => @uuid}]})

      assert FeedbackTickets.person_uuid("patron@example.com", nil) == nil
      assert FeedbackTickets.person_uuid("patron@example.com", "") == nil
      refute_received {:request, _}
    end

    test "is nil when no person matches or the uuid isn't one" do
      mock(200, %{"results" => []})
      assert FeedbackTickets.person_uuid("patron@example.com", "phx_key") == nil

      mock(200, %{"results" => [%{"uuid" => "not-a-uuid"}]})
      assert FeedbackTickets.person_uuid("patron@example.com", "phx_key") == nil
    end

    test "doesn't log a response body that failed to decode" do
      decode_error = %Jason.DecodeError{position: 0, data: ~s({"email": "patron@example.com")}
      Tesla.Mock.mock(fn _env -> {:error, {Tesla.Middleware.JSON, :decode, decode_error}} end)

      log = capture_log(fn -> assert FeedbackTickets.person_uuid("x", "phx_key") == nil end)
      assert log =~ "Tesla.Middleware.JSON decode failed"
      refute log =~ "patron@example.com"
    end

    test "logs a transport error's name and atom reason, never its message" do
      error = %Mint.HTTPError{reason: {:invalid_header_value, "authorization", "Bearer phx_secret\n"}, module: Mint.HTTP1}
      Tesla.Mock.mock(fn _env -> {:error, error} end)

      log = capture_log(fn -> assert FeedbackTickets.person_uuid("x", "phx_key") == nil end)
      assert log =~ "Mint.HTTPError"
      refute log =~ "phx_secret"

      Tesla.Mock.mock(fn _env -> {:error, %Mint.TransportError{reason: :timeout}} end)
      log = capture_log(fn -> FeedbackTickets.person_uuid("x", "phx_key") end)
      assert log =~ "Mint.TransportError :timeout"
    end

    test "is nil on an error, and doesn't log the email" do
      mock(401, %{"detail" => "bad key"})

      log = capture_log(fn -> assert FeedbackTickets.person_uuid("patron@example.com", "phx_key") == nil end)
      assert log =~ "HTTP 401"
      refute log =~ "patron@example.com"
    end
  end
end

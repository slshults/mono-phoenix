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

    assert :ok = FeedbackTickets.create("it is wrong here", %{content_type: "Play Summary"})
    assert_received {:request, env}

    assert env.method == :post
    assert env.url == "https://us.i.posthog.com/api/conversations/v1/widget/message"
    assert Tesla.get_header(env, "x-conversations-token") =~ ~r/\A[\w-]{40,}\z/
    assert Tesla.get_header(env, "origin") == "https://www.shakespeare-monologues.org"

    body = Jason.decode!(env.body)
    assert body["message"] == "it is wrong here"
    assert body["traits"] == %{"content_type" => "Play Summary"}
    assert body["distinct_id"] == "shakespeare_monologues_ai_feedback"
    assert {:ok, _} = Ecto.UUID.cast(body["widget_session_id"])
  end

  test "uses a new widget session for every ticket" do
    mock(200)

    :ok = FeedbackTickets.create("one two three", %{})
    :ok = FeedbackTickets.create("one two three", %{})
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
end

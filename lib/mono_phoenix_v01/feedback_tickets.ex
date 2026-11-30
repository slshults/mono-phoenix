defmodule MonoPhoenixV01.FeedbackTickets do
  @moduledoc """
  Files AI-content feedback as a ticket in PostHog Conversations (Support).

  PostHog has no server-side ticket-create API: plain create returns 405, and
  `compose` makes an *email* ticket that mails its first message to a
  customer. So this posts to the endpoint the support widget itself uses,
  `/api/conversations/v1/widget/message`, which creates a widget ticket. It
  is only documented through posthog-js, so it may change without notice.

  Each call makes a new ticket under a fresh `widget_session_id`. Nobody can
  read replies to it, which is fine for flagging content.
  """

  use Tesla, only: [:post]

  require Logger

  plug Tesla.Middleware.JSON

  adapter Tesla.Adapter.Mint, timeout: 10_000, transport_opts: [timeout: 5_000]

  # Public by design, like the project key in MonoPhoenixV01.PostHog: the
  # support widget sends it from every page that loads it.
  @widget_token "4vc46DNbTw_mgZZt_wu9uQfcS3K6h8G_5MNGz1rX3P8"

  # Not POSTHOG_HOST: that's for event capture and may point elsewhere. This
  # host was checked against the widget endpoint, token and Origin.
  @url "https://us.i.posthog.com/api/conversations/v1/widget/message"

  # The endpoint checks Origin against the project's `widget_domains`.
  @origin "https://www.shakespeare-monologues.org"

  # Dev and prod file into the same project, so mark tickets from dev.
  @name_prefix if Mix.env() == :prod, do: "", else: "[#{Mix.env()}] "

  # One fixed id for every ticket. PostHog captures ticket events under the
  # ticket's distinct_id and processes persons for them, so a fresh id per
  # ticket would create a new person each time.
  @distinct_id "shakespeare_monologues_ai_feedback"

  @doc """
  Creates a ticket. `traits` must be a flat map of string values (PostHog
  keeps up to 50 and cuts each to 500 characters). Returns `:ok`, or
  `{:error, reason}` after logging the failure.
  """
  @spec create(String.t(), %{optional(atom() | String.t()) => String.t()}) :: :ok | {:error, term()}
  def create(message, traits) do
    traits =
      if is_map_key(traits, :name), do: Map.update!(traits, :name, &(@name_prefix <> &1)), else: traits

    body = %{
      widget_session_id: Ecto.UUID.generate(),
      distinct_id: @distinct_id,
      message: message,
      traits: traits
    }

    headers = [{"x-conversations-token", @widget_token}, {"origin", @origin}]

    case post(@url, body, headers: headers) do
      {:ok, %Tesla.Env{status: status}} when status in 200..299 ->
        :ok

      # The error body names invalid fields; it doesn't echo the message.
      {:ok, %Tesla.Env{status: status, body: error_body}} ->
        Logger.error("PostHog ticket create failed: HTTP #{status} #{inspect(error_body, limit: 20, printable_limit: 200)}")
        {:error, {:http_status, status}}

      {:error, reason} ->
        Logger.error("PostHog ticket create failed: #{inspect(reason)}")
        {:error, reason}
    end
  end
end

defmodule MonoPhoenixV01.FeedbackTickets do
  @moduledoc """
  Files AI-content feedback as a ticket in PostHog Conversations (Support).

  PostHog has no server-side ticket-create API: plain create returns 405, and
  `compose` makes an *email* ticket that mails its first message to a
  customer. So this posts to the endpoint the support widget itself uses,
  `/api/conversations/v1/widget/message`, which creates a widget ticket. It
  is only documented through posthog-js, so it may change without notice.

  Each call makes a new ticket under a fresh `widget_session_id`. Nobody can
  read replies, which is fine for flagging content. The widget token is
  public, so anyone can file a lookalike ticket: nothing in a ticket is
  trusted as a command (see the runbook in CLAUDE.md for deletes). Never
  add an `email` trait, or set an email on the ticket's person: PostHog's
  restore-by-email flow would then hand these tickets to whoever claims it.

  Tickets aren't HMAC-signed. "Verified" would only mean "some verified
  identity", and every patron gets one for their own email from
  PostHogIdentityController, so it can't tell our tickets apart.
  """

  use Tesla, only: [:post, :get]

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

  @persons_url "https://us.posthog.com/api/projects/55178/persons/"

  @doc """
  Creates a ticket. `traits` must be a flat map of string values (PostHog
  keeps up to 50 and cuts each to 500 characters). `secret` derives the
  ticket's distinct_id (see distinct_id/1). Returns `:ok`, or
  `{:error, reason}` after logging the failure.
  """
  @spec create(String.t(), %{optional(atom() | String.t()) => String.t()}, String.t() | nil) ::
          :ok | {:error, term()}
  def create(message, traits, secret \\ System.get_env("POSTHOG_SECRET_API_KEY")) do
    traits =
      if is_map_key(traits, :name), do: Map.update!(traits, :name, &(@name_prefix <> &1)), else: traits

    body = %{
      widget_session_id: Ecto.UUID.generate(),
      distinct_id: distinct_id(secret),
      message: message,
      traits: traits
    }

    headers = [{"x-conversations-token", @widget_token}, {"origin", @origin}]

    case post(@url, body, headers: headers) do
      {:ok, %Tesla.Env{status: status}} when status in 200..299 ->
        :ok

      # Status only: the body might echo the message, which can hold the
      # patron's email, and a proxy error page could be anything.
      {:ok, %Tesla.Env{status: status}} ->
        Logger.error("PostHog ticket create failed: HTTP #{status}")
        {:error, {:http_status, status}}

      {:error, reason} ->
        Logger.error("PostHog ticket create failed: #{describe(reason)}")
        {:error, reason}
    end
  end

  # One id for every ticket. The widget endpoint makes no person for it
  # (checked 2026-12-01: no ai_feedback_ id has one), so the ticket's "View
  # person" button 404s; the patron link in the body is the way to the
  # patron's profile. The id must be unguessable. PostHog lets a viewer read and add to every
  # ticket whose distinct_id is on their own person, and anyone holding the
  # public project token can send an event that merges a known id into their
  # person. The tag also keeps this HMAC apart from the patron emails the
  # same secret signs, which always contain "@" and never a space. Without
  # the secret (dev only; runtime.exs requires it in prod) there's nothing to
  # derive from, so each dev ticket gets a random id, and a person of its own.
  defp distinct_id(secret) when secret in [nil, ""], do: "ai_feedback_dev_" <> Ecto.UUID.generate()

  defp distinct_id(secret) do
    hash = :crypto.mac(:hmac, :sha256, secret, "ai feedback distinct id v1") |> Base.encode16(case: :lower)
    "ai_feedback_" <> binary_part(hash, 0, 32)
  end

  # Exception messages, not inspect/1: an inspected decode error can carry
  # the response body, and a person lookup's body holds the patron's email.
  # Names and atom reasons only. Mint's exception messages can embed a
  # request header (the bearer key) or response bytes.
  defp describe(%{reason: reason} = error) when is_exception(error) and is_atom(reason),
    do: "#{inspect(error.__struct__)} #{inspect(reason)}"

  defp describe(error) when is_exception(error), do: inspect(error.__struct__)
  # Tesla middleware errors, e.g. {Tesla.Middleware.JSON, :decode, %Jason.DecodeError{}}.
  defp describe({mod, op, _detail}) when is_atom(mod) and is_atom(op), do: "#{inspect(mod)} #{op} failed"
  defp describe(reason) when is_atom(reason), do: inspect(reason)
  defp describe(_reason), do: "unexpected error"

  @doc """
  Looks up the PostHog person UUID for a distinct_id, for a link that
  doesn't carry the patron's email. Person UUIDs come from whichever id
  first created the person, so they can't be derived from the email.
  Returns nil when `api_key` (a personal API key with person:read) is
  unset, or the person isn't found, or the lookup fails.
  """
  @spec person_uuid(String.t(), String.t() | nil) :: String.t() | nil
  def person_uuid(distinct_id, api_key \\ System.get_env("POSTHOG_PERSONAL_API_KEY"))

  def person_uuid(_distinct_id, api_key) when api_key in [nil, ""], do: nil

  def person_uuid(distinct_id, api_key) do
    headers = [{"authorization", "Bearer " <> api_key}]

    case get(@persons_url, query: [distinct_id: distinct_id, limit: 1], headers: headers) do
      {:ok, %Tesla.Env{status: 200, body: %{"results" => [%{"uuid" => uuid} | _]}}} ->
        case Ecto.UUID.cast(uuid) do
          {:ok, uuid} -> uuid
          :error -> nil
        end

      {:ok, %Tesla.Env{status: 200}} ->
        nil

      # Never log the distinct_id: for a patron it's their email.
      {:ok, %Tesla.Env{status: status}} ->
        Logger.warning("PostHog person lookup failed: HTTP #{status}")
        nil

      {:error, reason} ->
        Logger.warning("PostHog person lookup failed: #{describe(reason)}")
        nil
    end
  end
end

defmodule MonoPhoenixV01Web.SummaryModalComponentTest do
  # Calls the component's callbacks directly with a bare socket. The failure
  # path can't be driven through a LiveView here without making real Anthropic
  # calls, and these callbacks are where the error UI and Retry live. The data
  # case is for submit_feedback, whose ticket builder looks the play up.
  use MonoPhoenixV01.MonologuesDataCase, async: true

  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias MonoPhoenixV01Web.SummaryModalComponent

  defp socket(assigns) do
    %Phoenix.LiveView.Socket{assigns: Map.put(assigns, :__changed__, %{})}
  end

  describe "update/2 with action \"error_occurred\"" do
    test "stops the spinner and shows the standard message instead of any raw error" do
      {:ok, socket} =
        SummaryModalComponent.update(
          %{action: "error_occurred", error: "API error 401: %{\"type\" => \"authentication_error\"}"},
          socket(%{loading: true, error: nil, canceled: false})
        )

      refute socket.assigns.loading
      assert socket.assigns.error =~ "Please try again"
      refute socket.assigns.error =~ "401"
    end

    test "is ignored once the reader has cancelled" do
      {:ok, socket} =
        SummaryModalComponent.update(
          %{action: "error_occurred"},
          socket(%{loading: false, error: nil, canceled: true})
        )

      assert socket.assigns.error == nil
    end
  end

  describe "update/2 with action \"show_paraphrasing\"" do
    test "keeps character, location and play_title for Retry, so its analytics aren't null" do
      {:ok, socket} =
        SummaryModalComponent.update(
          %{action: "show_paraphrasing", monologue_id: "89", monologue_text: "Think not I love him", character: "Phebe", location: "III v 111", play_title: "As You Like It"},
          socket(%{})
        )

      assert socket.assigns.generation_params ==
               %{monologue_id: "89", monologue_text: "Think not I love him", character: "Phebe", location: "III v 111", play_title: "As You Like It"}
    end

    test "leaves location and play_title nil for hosts that don't pass them" do
      {:ok, socket} =
        SummaryModalComponent.update(
          %{action: "show_paraphrasing", monologue_id: "89", monologue_text: "Think not I love him", character: "Phebe"},
          socket(%{})
        )

      assert socket.assigns.generation_params ==
               %{monologue_id: "89", monologue_text: "Think not I love him", character: "Phebe", location: nil, play_title: nil}
    end
  end

  describe "handle_event(\"retry_generation\", ...)" do
    test "asks the host LiveView (self()) to regenerate with the 5-tuple its handlers match" do
      params = %{monologue_id: "93", monologue_text: "Charles, I thank thee for thy love to me,"}

      {:noreply, socket} =
        SummaryModalComponent.handle_event(
          "retry_generation",
          %{},
          socket(%{
            id: "summary-modal",
            content_type: "Paraphrasing",
            generation_params: params,
            loading: false,
            error: "Sorry, this couldn't be generated right now. Please try again in a moment."
          })
        )

      assert socket.assigns.loading
      assert socket.assigns.error == nil
      assert_received {:generate_summary, "paraphrasing", ^params, "summary-modal", "retry:paraphrasing:" <> _}
    end

    test "ignores a second click while the first retry is still generating" do
      {:noreply, _socket} =
        SummaryModalComponent.handle_event(
          "retry_generation",
          %{},
          socket(%{
            id: "summary-modal",
            content_type: "Play Summary",
            generation_params: %{play_title: "Cymbeline"},
            loading: true,
            error: nil
          })
        )

      refute_received {:generate_summary, _, _, _, _}
    end

    test "ignores a retry from a modal that was never shown" do
      {:noreply, socket} =
        SummaryModalComponent.handle_event(
          "retry_generation",
          %{},
          socket(%{id: "summary-modal", content_type: "", generation_params: %{}, loading: false, error: nil})
        )

      refute socket.assigns.loading
      refute_received {:generate_summary, _, _, _, _}
    end
  end

  describe "handle_event(\"submit_feedback\", ...)" do
    # FeedbackTickets runs on Tesla.Mock in tests (see test_helper.exs). The
    # request goes out from start_async's task, which finds this test's mock
    # (and its DB sandbox) through $callers, so each request arrives here as
    # a message. The task's result message isn't routed back; the
    # handle_async clauses are tested on their own below.
    setup do
      test = self()

      Tesla.Mock.mock(fn
        %{method: :get} ->
          %Tesla.Env{status: 200, body: %{"results" => []}}

        env ->
          send(test, {:ticket_request, env})
          send(test, {:ticket_requested_from, self()})
          %Tesla.Env{status: 200, body: %{}}
      end)

      :ok
    end

    defp assert_ticket_filed do
      assert_receive {:ticket_request, env}
      Jason.decode!(env.body)
    end

    # Waits briefly, since a wrongly started task would post asynchronously.
    defp refute_ticket_filed, do: refute_receive({:ticket_request, _}, 100)

    # Connected (transport_pid set), so start_async really runs its task.
    defp shown_modal(overrides \\ %{}) do
      %{socket(
        Map.merge(
          %{
            id: "summary-modal",
            content_type: "Play Summary",
            generation_params: %{play_title: "Henry IV ii"},
            record_id: 842,
            loading: false,
            error: nil,
            validation_message: nil,
            sending_feedback: false,
            feedback_success: false,
            feedback_completed: false,
            feedback_wrong: false,
            show_feedback: true
          },
          overrides
        )
      )
      | transport_pid: self()}
    end

    defp submit(params, socket) do
      {:noreply, socket} = SummaryModalComponent.handle_event("submit_feedback", params, socket)
      socket
    end

    @complete %{"feedback" => ["dont_understand"], "details" => "the second paragraph contradicts itself"}

    test "files a ticket when an option is ticked and the problem is described" do
      socket = submit(@complete, shown_modal())

      assert socket.assigns.sending_feedback
      assert socket.assigns.validation_message == nil
      # Off the LiveView's process, so the HTTP client's messages can't reach it.
      assert_receive {:ticket_requested_from, pid}
      refute pid == self()

      %{"message" => message, "traits" => traits} = assert_ticket_filed()
      assert message =~
               ~r/\AVisitor's note: "the second paragraph contradicts itself"\n\nOptions ticked: dont_understand\nAI content feedback: Play Summary\n/
      assert message =~ "Record ID: 842"
      refute message =~ "DELETE"

      assert traits == %{
               # FeedbackTickets marks tickets from outside prod.
               "name" => "[test] AI feedback: Play Summary",
               "feedback_source" => "ai_content_feedback",
               "content_type" => "Play Summary",
               "record_id" => "842",
               "feedback_options" => "dont_understand",
               "play_title" => "Henry IV ii"
             }
    end

    test "flattens the visitor's note and escapes its markdown" do
      details = "see [this](https://evil.example)\n\n---\n`DELETE` # now&#10;&amp; www.x.y\u202Eok"
      submit(%{"feedback" => ["wrong"], "details" => details}, shown_modal())

      %{"message" => message} = assert_ticket_filed()
      [first | _] = String.split(message, "\n")

      assert first ==
               ~S|Visitor's note: "see \[this\]\(https://evil.example\) --- \`DELETE\` \# now\&\#10;\&amp; www.x.yok"|
    end

    test "a filed ticket thanks the reader and closes the form" do
      {:noreply, socket} =
        SummaryModalComponent.handle_async(:file_feedback, {:ok, :ok}, shown_modal(%{sending_feedback: true}))

      assert socket.assigns.feedback_success
      assert socket.assigns.feedback_completed
      refute socket.assigns.sending_feedback
      refute socket.assigns.show_feedback
    end

    test "a late result is ignored once the modal has moved on to other content" do
      {:ok, socket} =
        SummaryModalComponent.update(
          %{action: "show_play_summary", play_title: "Othello"},
          shown_modal(%{sending_feedback: true})
        )

      for result <- [{:ok, :ok}, {:ok, {:error, :timeout}}] do
        {:noreply, after_result} = SummaryModalComponent.handle_async(:file_feedback, result, socket)
        refute after_result.assigns.feedback_success
        refute after_result.assigns[:feedback_completed]
        assert after_result.assigns.validation_message == nil
      end
    end

    test "a failed or crashed ticket keeps the form open with a message" do
      for result <- [
            {:ok, {:error, {:http_status, 503}}},
            {:ok, {:error, {:crashed, "RuntimeError at Some.fun/1:3"}}},
            {:exit, :boom}
          ] do
        log =
          capture_log(fn ->
            {:noreply, socket} =
              SummaryModalComponent.handle_async(:file_feedback, result, shown_modal(%{sending_feedback: true}))

            refute socket.assigns.feedback_success
            refute socket.assigns.sending_feedback
            assert socket.assigns.validation_message =~ "could not be sent"
          end)

        # A caught crash was already logged in the task; only an exit logs here.
        if match?({:exit, _}, result), do: assert(log =~ "crashed"), else: refute(log =~ "crashed")
      end
    end

    test "a crash logs only the exception's name, not its arguments" do
      error = %FunctionClauseError{module: __MODULE__, function: :f, arity: 1, args: ["the visitor's note"]}

      log =
        capture_log(fn ->
          SummaryModalComponent.handle_async(:file_feedback, {:exit, {error, []}}, shown_modal(%{sending_feedback: true}))
        end)

      assert log =~ "crashed: FunctionClauseError"
      refute log =~ "the visitor's note"
    end

    test "drops a repeat submit once a ticket is filed or while one is being filed" do
      for overrides <- [%{feedback_completed: true}, %{sending_feedback: true}] do
        log = capture_log(fn -> submit(@complete, shown_modal(overrides)) end)
        assert log =~ "Ignored submit_feedback", "#{inspect(overrides)} should be dropped"
      end

      refute_ticket_filed()
    end

    test "drops a submit from a modal that was never shown" do
      log =
        capture_log(fn ->
          socket = submit(@complete, shown_modal(%{content_type: "", record_id: nil}))
          refute socket.assigns.sending_feedback
          assert socket.assigns.validation_message == nil
        end)

      assert log =~ "Ignored submit_feedback"
      refute_ticket_filed()
    end

    test "drops a submit while content is loading or failed, even with an old record id" do
      for overrides <- [%{loading: true}, %{error: "Sorry"}, %{record_id: nil}] do
        log = capture_log(fn -> refute submit(@complete, shown_modal(overrides)).assigns.sending_feedback end)
        assert log =~ "Ignored submit_feedback", "#{inspect(overrides)} should be dropped"
      end

      refute_ticket_filed()
    end

    test "sends paraphrase feedback with the monologue's details from the DB" do
      play = play_fixture(%{title: "Othello"})

      mono =
        monologue_fixture(%{play_id: play.id, character: "Iago", location: "1.3", first_line: "Thus do I ever"})

      modal = shown_modal(%{content_type: "Paraphrasing", generation_params: %{monologue_id: mono.id}})
      assert submit(@complete, modal).assigns.sending_feedback

      %{"message" => message, "traits" => traits} = assert_ticket_filed()
      assert message =~ ~s(Character: Iago, Location: 1.3, First Line: "Thus do I ever")
      assert message =~ "View page: https://shakespeare-monologues.org/play/#{play.id}"

      assert %{
               "monologue_id" => mono_id,
               "character" => "Iago",
               "location" => "1.3",
               "first_line" => "Thus do I ever",
               "play_url" => "https://shakespeare-monologues.org/play/" <> _
             } = traits

      assert mono_id == to_string(mono.id)
    end

    test "counts words split by Unicode whitespace the way the browser does" do
      assert submit(%{"feedback" => ["like_it"], "details" => "one\u00A0two\uFEFFthree"}, shown_modal()).assigns.sending_feedback
      assert_ticket_filed()
    end

    test "caps details at the textarea's 250 characters" do
      long = String.duplicate("word ", 100)
      assert submit(%{"feedback" => ["wrong"], "details" => long}, shown_modal()).assigns.sending_feedback

      %{"message" => message} = assert_ticket_filed()
      [_, sent] = Regex.run(~r/\AVisitor's note: "(.*)"\n/, message)
      assert String.length(sent) == 250
    end

    test "opening new content clears the previous record id" do
      {:ok, socket} =
        SummaryModalComponent.update(%{action: "show_play_summary", play_title: "Othello"}, shown_modal())

      assert socket.assigns.record_id == nil
    end

    test "asks for an option when none is ticked" do
      socket = submit(%{"details" => "this is all wrong"}, shown_modal())

      assert socket.assigns.validation_message =~ "tick at least one option"
      refute socket.assigns.sending_feedback
      refute_ticket_filed()
    end

    test "treats values the form doesn't render as no option" do
      socket = submit(%{"feedback" => ["", "bogus"], "details" => "this is all wrong"}, shown_modal())

      assert socket.assigns.validation_message =~ "tick at least one option"
      refute_ticket_filed()
    end

    test "asks how it's wrong when \"wrong\" is ticked with under three words" do
      for details <- [nil, "", "   ", "two words"] do
        params = %{"feedback" => ["like_it", "wrong"]}
        params = if details, do: Map.put(params, "details", details), else: params

        socket = submit(params, shown_modal())

        assert socket.assigns.validation_message =~ "how it's wrong",
               "wrong with #{inspect(details)} should be rejected"

        refute socket.assigns.sending_feedback
      end

      refute_ticket_filed()
    end

    test "files every other option without a description" do
      for option <- ~w(like_it dont_understand dont_like why_talking button_pusher) do
        socket = submit(%{"feedback" => [option]}, shown_modal())

        assert socket.assigns.sending_feedback, "#{option} should be accepted"
        refute socket.assigns.feedback_wrong
        assert %{"message" => "Options ticked: " <> _, "traits" => %{"feedback_options" => ^option}} =
                 assert_ticket_filed()
      end
    end

    test "never puts a command in the ticket, even for \"wrong\"" do
      submit(%{"feedback" => ["wrong"], "details" => "the dates are off"}, shown_modal())

      %{"message" => message} = assert_ticket_filed()
      refute message =~ "DELETE"
      refute message =~ "```"
    end

    test "still files the ticket when the patron can't be looked up" do
      # The accounts repo has no sandbox owner here, so Repo.get raises.
      # The lookup runs in the task, so wait for the ticket inside the capture.
      {message, log} =
        with_log(fn ->
          submit(@complete, shown_modal(%{user_id: 1}))
          assert_ticket_filed()["message"]
        end)

      refute message =~ "Patron"
      assert log =~ "couldn't look up patron 1: DBConnection.OwnershipError"
    end

    test "a crash while filing is caught in the task, so nothing logs the note" do
      test = self()

      Tesla.Mock.mock(fn _env ->
        send(test, {:task, self()})
        raise "boom with the visitor's secret note"
      end)

      log =
        capture_log(fn ->
          submit(%{"feedback" => ["like_it"], "details" => "the visitor's secret note"}, shown_modal())
          assert_receive {:task, task}
          ref = Process.monitor(task)
          # :noproc when the task finished before the monitor; both mean no crash.
          assert_receive {:DOWN, ^ref, :process, ^task, reason} when reason in [:normal, :noproc]
        end)

      refute log =~ "secret note"
      assert log =~ ~r/crashed: RuntimeError at .+\/\d+:\d+/

      assert_receive {:phoenix, :async_result, {:start, {_ref, _cid, :file_feedback, {:ok, {:error, {:crashed, label}}}}}}
      assert label =~ ~r/\ARuntimeError at .+\/\d+:\d+\z/
      refute label =~ "secret note"
    end

    test "a crash still logs after the reader has moved on" do
      log =
        capture_log(fn ->
          SummaryModalComponent.handle_async(:file_feedback, {:exit, :boom}, shown_modal(%{sending_feedback: false}))
        end)

      assert log =~ "crashed: :boom"
    end

    test "leaves the patron out when nobody is logged in" do
      submit(@complete, shown_modal())

      %{"message" => message} = assert_ticket_filed()
      refute message =~ "Patron"
    end

    defp patron_fixture do
      pid = Ecto.Adapters.SQL.Sandbox.start_owner!(MonoPhoenixV01.Accounts.Repo, shared: false)
      on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
      MonoPhoenixV01.AccountsFixtures.unconfirmed_user_fixture()
    end

    # Tests in one module run one at a time, and no other module reads this
    # variable, so setting it here doesn't race.
    defp with_personal_key do
      previous = System.get_env("POSTHOG_PERSONAL_API_KEY")
      System.put_env("POSTHOG_PERSONAL_API_KEY", "phx_test_key")

      on_exit(fn ->
        if previous,
          do: System.put_env("POSTHOG_PERSONAL_API_KEY", previous),
          else: System.delete_env("POSTHOG_PERSONAL_API_KEY")
      end)
    end

    test "names a logged-in patron by email when there's no key for the profile lookup" do
      user = patron_fixture()

      submit(@complete, shown_modal(%{user_id: user.id}))

      %{"message" => message} = assert_ticket_filed()

      # The whole tail, so the blank-line layout is pinned.
      assert String.ends_with?(
               message,
               "Record ID: 842\nPlay: Henry IV ii\n\nPatron: #{user.email} (user id #{user.id})\n"
             )
    end

    test "links a logged-in patron's PostHog profile instead of showing the email" do
      user = patron_fixture()
      with_personal_key()
      test = self()
      uuid = "0190a7b2-1c3d-7e4f-8a9b-0c1d2e3f4a5b"

      Tesla.Mock.mock(fn
        %{method: :get} = env ->
          send(test, {:person_lookup, env})
          %Tesla.Env{status: 200, body: %{"results" => [%{"uuid" => uuid}]}}

        env ->
          send(test, {:ticket_request, env})
          %Tesla.Env{status: 200, body: %{}}
      end)

      submit(@complete, shown_modal(%{user_id: user.id}))

      %{"message" => message} = assert_ticket_filed()
      assert_received {:person_lookup, %{query: query}}
      assert query[:distinct_id] == user.email

      assert String.ends_with?(
               message,
               "\n\nPatron: [PostHog profile](https://us.posthog.com/project/55178/persons/#{uuid}#activeTab=profile) (user id #{user.id})\n"
             )

      refute message =~ user.email
    end

    test "falls back to the email when the profile lookup crashes" do
      user = patron_fixture()
      with_personal_key()
      test = self()

      Tesla.Mock.mock(fn
        %{method: :get} ->
          raise "boom"

        env ->
          send(test, {:ticket_request, env})
          %Tesla.Env{status: 200, body: %{}}
      end)

      {message, log} =
        with_log(fn ->
          submit(@complete, shown_modal(%{user_id: user.id}))
          assert_ticket_filed()["message"]
        end)

      assert message =~ "Patron: #{user.email} (user id #{user.id})"
      assert log =~ "person lookup crashed: RuntimeError"
    end

    test "remembers that \"wrong\" was ticked, for the thanks" do
      socket = submit(%{"feedback" => ["wrong"], "details" => "the dates are off"}, shown_modal())

      assert socket.assigns.feedback_wrong
      assert_ticket_filed()
    end
  end

  describe "the thanks after a filed ticket" do
    defp render_thanks(feedback_wrong) do
      render_component(SummaryModalComponent,
        id: "summary-modal",
        show: true,
        loading: false,
        content: "A summary.",
        content_type: "Play Summary",
        record_id: 842,
        feedback_success: true,
        feedback_completed: true,
        feedback_wrong: feedback_wrong
      )
    end

    test "points a \"wrong\" report to FAQ#Q1" do
      html = render_thanks(true)
      assert html =~ "Thanks for letting us know"
      assert html =~ ~s(href="/faq#Q1")
    end

    test "is a plain thanks for every other option" do
      html = render_thanks(false)
      assert html =~ "Thanks!"
      refute html =~ "faq#Q1"
    end
  end
end

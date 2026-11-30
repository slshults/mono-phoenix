defmodule MonoPhoenixV01Web.SummaryModalComponentTest do
  # Calls the component's callbacks directly with a bare socket. The failure
  # path can't be driven through a LiveView here without making real Anthropic
  # calls, and these callbacks are where the error UI and Retry live. The data
  # case is for submit_feedback, whose email builder looks the play up.
  use MonoPhoenixV01.MonologuesDataCase, async: true

  import ExUnit.CaptureLog
  import Swoosh.TestAssertions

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
    defp shown_modal(overrides \\ %{}) do
      socket(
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
            show_feedback: true
          },
          overrides
        )
      )
    end

    defp submit(params, socket) do
      {:noreply, socket} = SummaryModalComponent.handle_event("submit_feedback", params, socket)
      socket
    end

    @complete %{"feedback" => ["dont_understand"], "details" => "the second paragraph contradicts itself"}

    test "sends the email when an option is ticked and the problem is described" do
      socket = submit(@complete, shown_modal())

      assert socket.assigns.feedback_success
      assert socket.assigns.validation_message == nil

      assert_email_sent(fn email ->
        assert email.subject == "AI Content Feedback: Play Summary"
        assert email.text_body =~ "Record ID: 842"
        assert email.text_body =~ "Feedback Options Selected: dont_understand"
        assert email.text_body =~ "Details: the second paragraph contradicts itself"
      end)
    end

    test "drops a submit from a modal that was never shown" do
      log =
        capture_log(fn ->
          socket = submit(@complete, shown_modal(%{content_type: "", record_id: nil}))
          refute socket.assigns.feedback_success
          assert socket.assigns.validation_message == nil
        end)

      assert log =~ "Ignored submit_feedback"
      assert_no_email_sent()
    end

    test "drops a submit while content is loading or failed, even with an old record id" do
      for overrides <- [%{loading: true}, %{error: "Sorry"}, %{record_id: nil}] do
        log = capture_log(fn -> refute submit(@complete, shown_modal(overrides)).assigns.feedback_success end)
        assert log =~ "Ignored submit_feedback", "#{inspect(overrides)} should be dropped"
      end

      assert_no_email_sent()
    end

    test "sends paraphrase feedback with the monologue's details from the DB" do
      play = play_fixture(%{title: "Othello"})

      mono =
        monologue_fixture(%{play_id: play.id, character: "Iago", location: "1.3", first_line: "Thus do I ever"})

      modal = shown_modal(%{content_type: "Paraphrasing", generation_params: %{monologue_id: mono.id}})
      assert submit(@complete, modal).assigns.feedback_success

      assert_email_sent(fn email ->
        assert email.text_body =~ ~s(Character: Iago, Location: 1.3, First Line: "Thus do I ever")
        assert email.text_body =~ "/play/#{play.id}"
        assert email.text_body =~ "Details: the second paragraph contradicts itself"
      end)
    end

    test "counts words split by Unicode whitespace the way the browser does" do
      assert submit(%{"feedback" => ["like_it"], "details" => "one\u00A0two\uFEFFthree"}, shown_modal()).assigns.feedback_success
      assert_email_sent()
    end

    test "caps details at the textarea's 250 characters" do
      long = String.duplicate("word ", 100)
      assert submit(%{"feedback" => ["wrong"], "details" => long}, shown_modal()).assigns.feedback_success

      assert_email_sent(fn email ->
        [_, sent] = Regex.run(~r/Details: (.*)/, email.text_body)
        assert String.length(sent) == 250
      end)
    end

    test "opening new content clears the previous record id" do
      {:ok, socket} =
        SummaryModalComponent.update(%{action: "show_play_summary", play_title: "Othello"}, shown_modal())

      assert socket.assigns.record_id == nil
    end

    test "asks for an option when none is ticked" do
      socket = submit(%{"details" => "this is all wrong"}, shown_modal())

      assert socket.assigns.validation_message =~ "tick at least one option"
      refute socket.assigns.feedback_success
      assert_no_email_sent()
    end

    test "treats values the form doesn't render as no option" do
      socket = submit(%{"feedback" => ["", "bogus"], "details" => "this is all wrong"}, shown_modal())

      assert socket.assigns.validation_message =~ "tick at least one option"
      assert_no_email_sent()
    end

    test "keeps the FAQ pointer when \"wrong\" is ticked with under three words" do
      socket = submit(%{"feedback" => ["wrong"], "details" => "bad"}, shown_modal())

      assert socket.assigns.validation_message =~ "how it's wrong"
      assert socket.assigns.validation_message =~ "faq#Q1"
      assert_no_email_sent()
    end

    test "requires a description for every option, not just \"wrong\"" do
      for option <- ~w(like_it dont_understand why_talking button_pusher),
          details <- [nil, "", "   ", "two words"] do
        params = %{"feedback" => [option]}
        params = if details, do: Map.put(params, "details", details), else: params

        socket = submit(params, shown_modal())

        assert socket.assigns.validation_message =~ "at least three words",
               "#{option} with #{inspect(details)} should be rejected"

        refute socket.assigns.feedback_success
      end

      assert_no_email_sent()
    end
  end
end

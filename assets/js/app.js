// We import the CSS which is extracted to its own file by esbuild.
// Remove this line if you add a your own CSS build pipeline (e.g postcss).
import "../css/app.css"
// Import the dark mode toggle script
import "./dark_mode"

// PostHog: the loader stub, the window.__initPostHog helper, and the
// initial gated init live in root.html.heex. This file handles the
// consent-Accept re-init, the identify bridge, and event capture.

// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html"
// Establish Phoenix Socket and LiveView configuration.
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import topbar from "../vendor/topbar"

let Hooks = {}

// Record a push that never reached the server.
//
// Deliberately NOT silent. Swallowing the rejection removes the noise but does
// not fix anything — LiveView drops the push either way — and the two call
// sites are not equal. `reset_feedback_success` only hides a "Thanks!" banner,
// but `modal_close_request` is the ACTUAL close mechanism (the component sets
// `show: false` server-side, in summary_modal_component.ex), so a dropped push
// leaves the summary modal open for that reader. Break the counts down by
// `pushed_event` in PostHog to tell the two apart.
function reportDroppedPush(event, reason, err) {
  console.debug("safePushEventTo: dropped '" + event + "' (" + reason + ")", err || "")

  if (typeof posthog !== 'undefined' && typeof posthog.capture === 'function') {
    posthog.capture('liveview_push_dropped', {
      pushed_event: event,
      reason: reason
    })
  }
}

// Push a hook event to a LiveComponent, tolerating a dead socket.
//
// `pushEventTo` fails with "unable to push hook event. LiveView not connected"
// when the socket is down at the moment we push — a transient race on network
// drops, socket timeouts, or while the page is unloading.
//
// As of phoenix_live_view 1.0.18 `pushEventTo` returns a Promise and REJECTS
// rather than throwing, so a synchronous try/catch never sees it and the
// rejection escapes as an unhandled error. Guard both paths: skip the push
// when the socket is known-disconnected, and attach a `.catch()` for any late
// rejection. (The early return is belt-and-braces — LiveView's own check is
// strictly broader, so it can never skip a push that would have been
// delivered — but it avoids constructing a Promise only to reject it.)
function safePushEventTo(hook, target, event, payload = {}) {
  if (window.liveSocket && !window.liveSocket.isConnected()) {
    reportDroppedPush(event, 'socket_not_connected')
    return
  }
  try {
    const result = hook.pushEventTo(target, event, payload)
    if (result && typeof result.catch === "function") {
      result.catch((err) => reportDroppedPush(event, 'push_rejected', err))
    }
  } catch (err) {
    reportDroppedPush(event, 'push_threw', err)
  }
}


// Modal Click Handler Hook
Hooks.ModalClickHandler = {
  mounted() {
    console.debug("ModalClickHandler mounted on element:", this.el)
    console.debug("Element ID:", this.el.id)
    console.debug("Element classes:", this.el.className)

    // Handle X button clicks with confirmation
    const closeButton = this.el.querySelector(".summary-modal-close")
    if (closeButton) {
      console.debug("Close button found and event listener attached")
      closeButton.addEventListener("click", (e) => {
        e.preventDefault()
        this.handleModalClose()
      })
    } else {
      console.debug("No close button found")
    }

    this.el.addEventListener("click", (e) => {
      // Debug ALL click events on the modal
      console.debug("Click event detected on modal:")
      console.debug("- Event target:", e.target)
      console.debug("- Target tagName:", e.target.tagName)
      console.debug("- Target classes:", e.target.className)
      console.debug("- Target === this.el:", e.target === this.el)
      console.debug("- this.el:", this.el)

      // Handle copy button clicks
      if (e.target.classList.contains("copy-to-clipboard-btn")) {
        console.debug("Copy button clicked")
        const contentDiv = this.el.querySelector(".summary-content")
        if (contentDiv) {
          // Get text content, preserve line breaks
          const text = contentDiv.innerText || contentDiv.textContent || ""
          navigator.clipboard.writeText(text).then(() => {
            // Visual feedback - briefly change the icon
            const originalText = e.target.textContent
            e.target.textContent = "✅"
            setTimeout(() => {
              e.target.textContent = originalText
            }, 1000)
          }).catch(err => {
            console.warn('Failed to copy text: ', err)
            // Fallback for older browsers
            this.fallbackCopyTextToClipboard(text, e.target)
          })
        }
        return
      }

      // Click-outside-to-close behavior - only when NOT loading
      if (e.target === this.el) {
        console.debug("=== CLICK-OUTSIDE DETECTED ===")

        // Check if we're currently loading (generating content)
        const loadingElement = this.el.querySelector(".summary-loading")
        const dataLoading = this.el.getAttribute("data-loading")

        console.debug("Loading state check:")
        console.debug("- .summary-loading element:", loadingElement)
        console.debug("- data-loading attribute:", dataLoading)
        console.debug("- Modal innerHTML preview:", this.el.innerHTML.substring(0, 200))

        if (loadingElement) {
          console.debug("❌ PREVENTING CLOSE - content is loading")
          return
        }

        if (dataLoading === "true") {
          console.debug("❌ PREVENTING CLOSE - data-loading is true")
          return
        }

        console.debug("✅ ALLOWING CLOSE - not loading")
        this.handleModalClose()
      } else {
        console.debug("Click was on child element, not closing modal")
      }
    })
  },

  handleModalClose() {
    console.debug("=== handleModalClose() called ===")
    console.debug("Pushing modal_close_request event to #" + this.el.id)

    // Push event directly to the LiveComponent using its ID.
    // Guarded: the user may click close after the socket has already
    // disconnected, and an unguarded push throws "LiveView not connected".
    safePushEventTo(this, "#" + this.el.id, "modal_close_request", {})
  },

  updated() {
    console.debug("=== Modal updated ===")
    console.debug("- data-loading:", this.el.getAttribute("data-loading"))
    console.debug("- display style:", this.el.style.display)
    console.debug("- .summary-loading present:", !!this.el.querySelector(".summary-loading"))
  },
  
  
  fallbackCopyTextToClipboard(text, button) {
    const textArea = document.createElement("textarea")
    textArea.value = text
    document.body.appendChild(textArea)
    textArea.focus()
    textArea.select()
    try {
      document.execCommand('copy')
      const originalText = button.textContent
      button.textContent = "✅"
      setTimeout(() => {
        button.textContent = originalText
      }, 1000)
    } catch (err) {
      console.warn('Fallback copy failed: ', err)
    }
    document.body.removeChild(textArea)
  }
}

// Password Toggle Hook — adds a show/hide eye icon to password inputs.
// Hook (not inline JS) so the toggle state survives LiveView re-renders
// during form validation. The input's `type` attribute is mutated on each
// click; updated() restores that mutation after morphdom resets it.
Hooks.PasswordToggle = {
  mounted() {
    this.shown = false;
    this.input = this.el.querySelector('input');
    this.button = this.el.querySelector('.password-toggle-btn');
    this.openIcon = this.el.querySelector('.eye-open');
    this.shutIcon = this.el.querySelector('.eye-shut');

    if (!this.input || !this.button) return;

    this.button.addEventListener('click', () => {
      this.shown = !this.shown;
      this.applyState();
    });
  },
  updated() {
    // After a LV re-render, the input's type may have been reset to
    // "password" by morphdom. Reapply whatever the user's current
    // visibility choice is so toggling isn't lost on every keystroke.
    if (this.input && this.shown !== undefined) {
      this.applyState();
    }
  },
  applyState() {
    if (this.input) this.input.type = this.shown ? 'text' : 'password';
    if (this.openIcon) this.openIcon.style.display = this.shown ? 'none' : 'inline-flex';
    if (this.shutIcon) this.shutIcon.style.display = this.shown ? 'inline-flex' : 'none';
    if (this.button) {
      this.button.setAttribute('title', this.shown ? 'Hide password' : 'Show password');
      this.button.setAttribute('aria-label', this.shown ? 'Hide password' : 'Show password');
    }
  }
}

// Maps each feedback checkbox value to an overall sentiment. Used to derive a
// non-null `feedback_type` on every ai_content_feedback capture so AI-quality
// metrics (e.g. negative share) are computable.
const FEEDBACK_SENTIMENT = {
  like_it: 'positive',
  dont_understand: 'negative',
  wrong: 'negative',
  dont_like: 'negative',
  why_talking: 'negative',
  button_pusher: 'neutral'
};

// Collapse the set of selected options into a single feedback_type.
// Negative + positive together -> 'mixed'; otherwise the lone sentiment.
function deriveFeedbackType(options) {
  let hasPositive = false;
  let hasNegative = false;
  options.forEach(opt => {
    const sentiment = FEEDBACK_SENTIMENT[opt];
    if (sentiment === 'positive') hasPositive = true;
    else if (sentiment === 'negative') hasNegative = true;
  });
  if (hasPositive && hasNegative) return 'mixed';
  if (hasPositive) return 'positive';
  if (hasNegative) return 'negative';
  return 'neutral';
}

// Feedback Form Hook
Hooks.FeedbackForm = {
  mounted() {
    // Elements this hook has already wired up. This used to be a data-* flag on
    // each element, but LiveView's DOM patch resets attributes to what the
    // server rendered, so the flag vanished on every re-render and updated()
    // added another listener: one thumbs click fired once per render so far.
    this.handled = new WeakSet();
    this.setupFeedbackInteractions();
    this.setupAutoHideSuccess();
  },

  updated() {
    // The fields are phx-update="ignore", so a re-render no longer clears them.
    // Clear them here whenever the overlay is closed (Cancel, or the thumbs
    // button toggling it shut), so reopening starts from a blank form.
    if (this.el.style.display === 'none') this.resetFields();
    this.setupFeedbackInteractions();
    this.setupAutoHideSuccess();
  },

  resetFields() {
    // form.reset() fires no input events, so re-sync the gate by hand.
    this.el.querySelector('form')?.reset();
    this.syncFeedbackGate();
  },

  // Send stays disabled until at least one option is ticked and the reader
  // has written at least three words; submit_feedback enforces
  // the same rules on the server. Re-run from updated() as well, because the
  // Send button sits outside the phx-update="ignore" fields and every
  // LiveView patch resets its disabled attribute to the server's value.
  syncFeedbackGate() {
    const ticked = this.el.querySelectorAll('input[name="feedback[]"]:checked').length;
    const details = this.el.querySelector('.feedback-details-field');
    const text = details?.querySelector('textarea')?.value.trim() || '';
    const words = text ? text.split(/\s+/).length : 0;

    if (details) details.style.display = ticked ? 'block' : 'none';

    const hint = ticked === 0
      ? 'Tick at least one option.'
      : (words < 3 ? 'Please tell me a little more, in at least three words.' : '');

    const hintEl = this.el.querySelector('.feedback-hint');
    if (hintEl) hintEl.textContent = hint;
    const send = this.el.querySelector('.feedback-send-btn[type="submit"]');
    // data-sending is the server's "Sending..." state, which must win.
    if (send) send.disabled = hint !== '' || send.hasAttribute('data-sending');
  },

  // One listener per element: keyed by element, not event type, so a second
  // call for the same element is ignored whatever its type. `handled` also
  // records the "Thanks!" element once it has been tracked.
  listenOnce(el, type, handler) {
    if (!el || this.handled.has(el)) return;
    this.handled.add(el);
    el.addEventListener(type, handler);
  },

  setupFeedbackInteractions() {
    // Fire on the initial thumbs click so we capture intent even when the user
    // never completes the form. The thumbs button lives in the modal footer,
    // a sibling of this hook's overlay element.
    const modal = this.el.closest('.summary-modal-overlay');
    this.listenOnce(modal?.querySelector('.feedback-thumbs-btn'), 'click', () => {
      this.trackPostHogFeedback([], 'opened');
    });

    // Capture the completed submission when the user clicks Send, using the
    // options checked at that moment. This does not wait for the server to
    // confirm the feedback email, so a positive rating is recorded even when
    // the email send fails. dont_like is handled above and never submits.
    this.listenOnce(this.el.querySelector('form'), 'submit', () => {
      const options = Array.from(
        this.el.querySelectorAll('input[name="feedback[]"]:checked')
      ).map(input => input.value);
      this.trackPostHogFeedback(options, 'submitted');
    });

    // One listener on the fields container covers every checkbox and the
    // textarea: `input` bubbles from both, and listenOnce allows only one
    // listener per element, so the checkboxes can't take their own.
    this.listenOnce(this.el.querySelector('[id$="-feedback-fields"]'), 'input', (e) => {
      const details = this.el.querySelector('.feedback-details-field');
      const wasHidden = details?.style.display === 'none';
      this.syncFeedbackGate();
      if (e.target.type === 'checkbox' && e.target.checked && wasHidden) {
        details.querySelector('textarea')?.focus();
      }
    });
    this.syncFeedbackGate();

    // "I don't like AI" — track and jump to FAQ#Q8 immediately, no Send required
    this.listenOnce(this.el.querySelector('input[value="dont_like"]'), 'change', (e) => {
      if (!e.target.checked) return;
      if (typeof posthog !== 'undefined') {
        this.trackPostHogFeedback(['dont_like'], 'submitted');
      }
      // Brief delay so PostHog's XHR has a chance to leave before nav cancels it
      setTimeout(() => { window.location.href = '/faq#Q8'; }, 150);
    });
  },

  setupAutoHideSuccess() {
    // Look only inside this hook's modal: `handled` is per hook, and a play page
    // also carries the search bar's modal, whose hook must not handle ours.
    const thanksDiv = this.el.closest('.summary-modal-overlay')?.querySelector('.feedback-thanks');
    if (thanksDiv && thanksDiv.textContent.trim() === 'Thanks!' && !this.handled.has(thanksDiv)) {
      // The submission is captured in the form submit listener, so the "Thanks!"
      // message only needs to schedule the auto-hide reset once.
      this.handled.add(thanksDiv);

      // Auto-hide after 3 seconds
      setTimeout(() => {
        // Reset the feedback success state
        const parentModal = this.el.closest('.summary-modal-overlay');
        if (parentModal) {
          // Fires 3s after success on a setTimeout, by which point the socket
          // may have dropped — guard so a dead socket fails silently.
          safePushEventTo(this, "#" + parentModal.id, "reset_feedback_success", {});
        }
      }, 3000);
    }
  },

  trackPostHogFeedback(feedbackOptions, stage) {
    if (typeof posthog === 'undefined' || typeof posthog.capture !== 'function') return;

    const options = Array.isArray(feedbackOptions)
      ? feedbackOptions
      : (feedbackOptions ? [feedbackOptions] : []);

    const modal = this.el.closest('.summary-modal-overlay');
    if (!modal) return;

    const titleText = modal.querySelector('.summary-modal-title')?.textContent?.trim() || '';
    const recordId = modal.dataset.recordId || 'Unknown';

    // Parse context from modal title string
    let content_type = titleText;
    let character_name = null;
    let play_title = null;
    let location = null;
    let monologue_id = null;

    if (titleText.startsWith('Modern Paraphrasing: ')) {
      content_type = 'Paraphrasing';
      character_name = titleText.replace('Modern Paraphrasing: ', '').trim();
      // The paraphrase title names no play, and the modal sits outside the
      // monologue table, so find the row it was opened from by monologue id.
      monologue_id = modal.dataset.monologueId || null;
      const icon = monologue_id &&
        document.querySelector(`.summary-icon[phx-value-monologue-id="${CSS.escape(monologue_id)}"]`);
      play_title = icon?.closest('tr')?.querySelector('.monologue-playname')?.textContent.trim() || null;
    } else if (titleText.startsWith('Play Summary: ')) {
      content_type = 'Play Summary';
      play_title = titleText.replace('Play Summary: ', '').trim();
    } else if (titleText.startsWith('Scene Summary: ')) {
      content_type = 'Scene Summary';
      const rest = titleText.replace('Scene Summary: ', '').trim();
      const dashIdx = rest.indexOf(' - ');
      if (dashIdx !== -1) {
        play_title = rest.substring(0, dashIdx);
        location = rest.substring(dashIdx + 3);
      } else {
        play_title = rest;
      }
    }

    const properties = {
      content_type: content_type,
      record_id: recordId,
      timestamp: new Date().toISOString()
    };

    if (character_name) properties.character_name = character_name;
    if (monologue_id) properties.monologue_id = monologue_id;
    if (play_title) properties.play_title = play_title;
    if (location) properties.location = location;

    // Distinguish thumbs-click intent ('opened') from a completed submission,
    // and always record a non-null feedback_type so positive/negative share is
    // computable. 'opened' captures carry no selected options yet.
    properties.feedback_stage = stage || 'submitted';
    if (stage === 'opened') {
      properties.feedback_type = 'opened';
    } else {
      properties.feedback_type = deriveFeedbackType(options);
      if (options.length) properties.feedback_options = options;
    }

    posthog.capture('ai_content_feedback', properties);
  },

  // No longer needed - PostHog tracking happens in trackPostHogFeedback()
}

let csrfToken = document.querySelector("meta[name='csrf-token']")?.getAttribute("content") || ""
if (!csrfToken) {
  console.warn("LiveSocket init: csrf-token meta tag missing or empty; connecting without a CSRF token")
}
let liveSocket = new LiveSocket("/live", Socket, {
  params: {_csrf_token: csrfToken},
  hooks: Hooks
})

// Capture searches for PostHog custom event
let searchTimeout;

// Attach event listener to the search input for PostHog custom event
document.addEventListener('input', function (event) {
  if (event.target.matches('.search-box-default')) {
    const searchQuery = event.target.value;
    
    // Clear the previous timeout
    clearTimeout(searchTimeout);
    
    // Set a new timeout to capture the event after 5 seconds of inactivity
    searchTimeout = setTimeout(function() {
      if (typeof posthog !== 'undefined' && typeof posthog.capture === 'function') {
        posthog.capture('used_search', { searched_for: searchQuery });
      }
    }, 5000);
  }
}, false);

// Attach event listener to the PDF links for PostHog custom event
document.addEventListener('click', function (event) {
  if (event.target.matches('.monologue-pdflink')) {
    const linkElement = event.target.closest('a');
    if (linkElement) {
      const pdf_url = linkElement.getAttribute('href');
      
      // Get monologue context from the row
      const monologueRow = linkElement.closest('tr');
      let monologue_id = null;
      let character_name = null;
      let play_title = null;
      
      if (monologueRow) {
        // Try to get monologue ID from nearby summary icon
        const summaryIcon = monologueRow.querySelector('.summary-icon[phx-value-monologue-id]');
        if (summaryIcon) {
          monologue_id = summaryIcon.getAttribute('phx-value-monologue-id');
          character_name = summaryIcon.getAttribute('phx-value-character');
          play_title = summaryIcon.getAttribute('phx-value-play-title');
        }
        
        // Fallback to extracting from text content
        if (!character_name) {
          const characterElement = monologueRow.querySelector('.monologue-character');
          character_name = characterElement ? characterElement.textContent.trim() : null;
        }
        
        if (!play_title) {
          const playElement = monologueRow.querySelector('.monologue-playname');
          play_title = playElement ? playElement.textContent.trim() : null;
        }
      }
      
      const location = monologueRow ? monologueRow.dataset.location : null;
      const first_line = monologueRow ? monologueRow.dataset.firstline : null;

      if (typeof posthog !== 'undefined' && typeof posthog.capture === 'function') {
        posthog.capture('pdf_clicked', {
          pdf_url: pdf_url,
          monologue_id: monologue_id,
          character_name: character_name,
          play_title: play_title,
          location: location,
          first_line: first_line
        });
      }
    }
  }
}, false);

// Attach event listener to monologue first line clicks for PostHog custom event
document.addEventListener('click', function (event) {
  if (event.target.matches('.monologue-firstline-table') || 
      event.target.closest('.monologue-firstline-table')) {
    const firstLineElement = event.target.closest('.monologue-firstline-table') || event.target;
    const targetId = firstLineElement.getAttribute('data-target');
    const collapseElement = targetId ? document.querySelector(targetId) : null;
    
    // Determine if this is expanding or collapsing.
    //
    // Do NOT read the collapse classes here. Bootstrap 3 mutates them
    // asymmetrically and asynchronously: hide() strips `in` synchronously,
    // while show() only adds it on transitionend (~350ms later). Bootstrap's
    // data-api handler is a parser-blocking <script> in <head> and app.js is
    // deferred, so Bootstrap always runs first and `in` is absent in BOTH
    // directions by the time we look — which is why testing for `in` (and,
    // before that, Bootstrap 4/5's `show`) counted every collapse as an
    // expand and doubled this event.
    //
    // aria-expanded is set synchronously in both show() and hide(), so it is
    // the one signal that survives the ordering. Compare to the string: the
    // attribute is absent in the server-rendered HTML and only exists once
    // Bootstrap has run.
    const isExpanding =
      collapseElement && collapseElement.getAttribute('aria-expanded') === 'true';
    
    if (isExpanding) {
      // Get monologue details from the row context
      const monologueRow = firstLineElement.closest('tr');
      let monologue_id = null;
      let character_name = null;
      let play_title = null;
      
      if (monologueRow) {
        // Extract character name from the character span
        const characterElement = monologueRow.querySelector('.monologue-character');
        character_name = characterElement ? characterElement.textContent.trim() : null;
        
        // Extract play title from the play name span
        const playElement = monologueRow.querySelector('.monologue-playname');
        play_title = playElement ? playElement.textContent.trim() : null;
        
        // Try to get monologue ID from nearby summary icon if present
        const summaryIcon = monologueRow.querySelector('.summary-icon[phx-value-monologue-id]');
        if (summaryIcon) {
          monologue_id = summaryIcon.getAttribute('phx-value-monologue-id');
        }
      }
      
      const location = monologueRow ? monologueRow.dataset.location : null;
      const first_line = monologueRow ? monologueRow.dataset.firstline : null;

      if (typeof posthog !== 'undefined' && typeof posthog.capture === 'function') {
        posthog.capture('monologue_expanded', {
          monologue_id: monologue_id,
          character_name: character_name,
          play_title: play_title,
          location: location,
          first_line: first_line
        });
      }
    }
  }
}, false);

// Attach event listener to summary/paraphrasing icon clicks for PostHog custom event
document.addEventListener('click', function (event) {
  if (event.target.matches('.summary-icon') || 
      event.target.closest('.summary-icon')) {
    const summaryIcon = event.target.closest('.summary-icon') || event.target;
    
    // Get details from the attributes
    const monologue_id = summaryIcon.getAttribute('phx-value-monologue-id');
    const character_name = summaryIcon.getAttribute('phx-value-character');
    const play_title = summaryIcon.getAttribute('phx-value-play-title');
    const location = summaryIcon.getAttribute('phx-value-location');
    
    // Determine request type using phx-click attribute (reliable, not DOM-structure dependent)
    const phxClick = summaryIcon.getAttribute('phx-click');

    // The /monologues/:id permalink page is a plain controller page, not a
    // LiveView: its .summary-icon spans use a bare onclick and capture their
    // own *_requested event inline. Without this guard every click there also
    // lands here, and because phxClick is null it falls through to the else
    // branch below — emitting a second, always-mislabelled
    // paraphrasing_requested with a null monologue_id, whatever was clicked.
    if (!phxClick) return;

    const monologueRow = summaryIcon.closest('tr');
    let event_name = 'paraphrasing_requested'; // default
    let properties = {
      timestamp: new Date().toISOString()
    };

    if (phxClick === 'show_play_summary') {
      event_name = 'play_summary_requested';
      properties.play_title = play_title;
    } else if (phxClick === 'show_scene_summary') {
      event_name = 'scene_summary_requested';
      properties.play_title = play_title;
      properties.location = location;
    } else {
      // show_paraphrasing
      event_name = 'paraphrasing_requested';
      properties.monologue_id = monologue_id;
      properties.character_name = character_name;

      // play_title not on paraphrasing icon attrs — get from DOM
      let resolved_play_title = play_title;
      if (!resolved_play_title && monologueRow) {
        const playEl = monologueRow.querySelector('.monologue-playname');
        resolved_play_title = playEl ? playEl.textContent.trim() : null;
      }
      properties.play_title = resolved_play_title;

      if (monologueRow) {
        properties.location = monologueRow.dataset.location || null;

        const firstLineElement = monologueRow.querySelector('.monologue-firstline-table');
        if (firstLineElement) {
          properties.first_line = firstLineElement.textContent.trim().replace('↴', '').trim();
        }
      }
    }

    if (typeof posthog !== 'undefined' && typeof posthog.capture === 'function') {
      posthog.capture(event_name, properties);
    }
  }
}, false);

// Attach event listener to play name link clicks for PostHog custom event
document.addEventListener('click', function (event) {
  if (event.target.matches('.monologue-playname a') || 
      event.target.closest('.monologue-playname')) {
    const playElement = event.target.closest('.monologue-playname') || event.target;
    const linkElement = playElement.querySelector('a') || event.target.closest('a');
    
    if (linkElement) {
      const href = linkElement.getAttribute('href');
      const play_title = linkElement.textContent.trim();
      
      // Extract play_id and section from the href
      let play_id = null;
      let section = 'general';
      
      if (href) {
        if (href.includes('/men/')) {
          section = 'men';
          play_id = href.split('/men/')[1];
        } else if (href.includes('/women/')) {
          section = 'women';
          play_id = href.split('/women/')[1];
        } else if (href.includes('/play/')) {
          section = 'general';
          play_id = href.split('/play/')[1];
        }
      }
      
      // Get context from the page
      let source_context = 'unknown';
      if (document.querySelector('.search-box-default')) {
        source_context = 'search_results';
      } else if (window.location.pathname.includes('/plays')) {
        source_context = 'plays_listing';
      }
      
      if (typeof posthog !== 'undefined' && typeof posthog.capture === 'function') {
        posthog.capture('play_selected', {
          play_id: play_id,
          play_title: play_title,
          section: section,
          source_context: source_context
        });
      }
    }
  }
}, false);

// Attach event listener to section navigation clicks for PostHog custom event
document.addEventListener('click', function (event) {
  const linkElement = event.target.closest('a');
  if (linkElement) {
    const href = linkElement.getAttribute('href');
    
    // Check if this is a section navigation link
    if (href === '/mens' || href === '/womens' || href === '/plays') {
      let section_selected = '';
      let current_section = 'unknown';
      
      // Determine which section was selected
      if (href === '/mens') {
        section_selected = 'men';
      } else if (href === '/womens') {
        section_selected = 'women';
      } else if (href === '/plays') {
        section_selected = 'all';
      }
      
      // Determine current section from URL
      const currentPath = window.location.pathname;
      if (currentPath.includes('/mens') || currentPath.includes('/men/')) {
        current_section = 'men';
      } else if (currentPath.includes('/womens') || currentPath.includes('/women/')) {
        current_section = 'women';
      } else if (currentPath.includes('/plays') || currentPath.includes('/play/')) {
        current_section = 'all';
      } else if (currentPath.includes('/search')) {
        // Check if it's a gendered search page
        if (currentPath.includes('men')) {
          current_section = 'men';
        } else if (currentPath.includes('women')) {
          current_section = 'women';
        } else {
          current_section = 'all';
        }
      }
      
      // Only track if they're actually switching sections
      if (section_selected !== current_section && typeof posthog !== 'undefined' && typeof posthog.capture === 'function') {
        posthog.capture('section_filtered', {
          section_selected: section_selected,
          previous_section: current_section,
          source_page: currentPath
        });
      }
    }
  }
}, false);

// Ko-fi Widget_2.js implementation with getHTML() method - DISABLED for custom implementation
/*
document.addEventListener('DOMContentLoaded', function() {
  // Load Ko-fi Widget_2.js script
  const kofiScript = document.createElement('script');
  kofiScript.src = 'https://storage.ko-fi.com/cdn/widget/Widget_2.js';
  kofiScript.onload = function() {
    initializeKofiButtons();
  };
  document.head.appendChild(kofiScript);
  
  // Ko-fi button click tracking for PostHog analytics
  document.addEventListener('click', function(event) {
    if (event.target.closest('.kofi-button, a[href*="ko-fi.com"]')) {
      posthog.capture('clicked_tipjar');
    }
  }, false);
});

function initializeKofiButtons() {
  // Initialize Ko-fi widget once with settings
  if (typeof kofiwidget2 !== 'undefined') {
    kofiwidget2.init('Tip Jar', '#E8E8C8', 'C0C71KLE85');
    
    // Insert Ko-fi buttons into multiple locations using getHTML()
    const locations = ['kofi-left-menu', 'kofi-center-footer', 'kofi-right-sidebar'];
    
    locations.forEach(function(containerId) {
      const container = document.getElementById(containerId);
      if (container) {
        container.innerHTML = kofiwidget2.getHTML();
        console.log('Ko-fi button inserted into:', containerId);
      } else {
        console.log('Ko-fi container not found:', containerId);
      }
    });
  } else {
    console.log('kofiwidget2 not available');
  }
}
*/

// Custom Ko-fi button click tracking for PostHog analytics - Direct Link Version
document.addEventListener('DOMContentLoaded', function() {
  // PostHog tracking for Ko-fi clicks (now direct links only)
  document.addEventListener('click', function(event) {
    if (event.target.closest('a[href*="ko-fi.com"]') || 
        event.target.closest('#kofi-left-direct-btn') ||
        event.target.closest('#kofi-footer-direct-btn') ||
        event.target.closest('#kofi-direct-btn')) {
      if (typeof posthog !== 'undefined' && typeof posthog.capture === 'function') {
        posthog.capture('clicked_tipjar');
      }
    }
  }, false);
});

// Also initialize Ko-fi buttons on LiveView navigation - DISABLED for custom implementation
/*
window.addEventListener("phx:page-loading-stop", () => {
  // Wait a bit for the DOM to be ready, then initialize Ko-fi buttons
  setTimeout(function() {
    if (typeof kofiwidget2 !== 'undefined') {
      initializeKofiButtons();
    }
  }, 100);
});
*/

// Handle PostHog events pushed from Elixir LiveView
window.addEventListener("phx:posthog_capture", (e) => {
  if (typeof posthog !== 'undefined' && typeof posthog.capture === 'function') {
    posthog.capture(e.detail.event, e.detail.properties);
  }
});

// Handle PostHog identify calls pushed from Elixir LiveView.
// Bridges the anonymous browser distinct_id onto the user's email
// (used as distinct_id site-wide so patrons are searchable by email
// in the PostHog UI). Server-side events captured with the same email
// then stitch onto the same person profile as the frontend events.
//
// Also kicks off the support-widget identity HMAC verification — only
// patrons reach this handler, so anonymous visitors stay anonymous and
// PostHog honors `person_profiles: 'identified_only'` for them.
window.addEventListener("phx:posthog_identify", (e) => {
  if (typeof posthog === 'undefined') return;
  if (typeof posthog.identify !== 'function') return;
  var distinctId = e.detail && e.detail.distinct_id;
  if (!distinctId) return;
  posthog.identify(String(distinctId), e.detail.props || {});
  pollAndVerifyPostHogIdentity();
});

// Verify a patron's identity to the PostHog support widget by asking the
// server to HMAC-sign their distinct_id. Only invoked from the
// `phx:posthog_identify` handler after `posthog.identify()` has bound the
// SDK to the patron's email — calling it for anonymous visitors would flip
// the SDK out of `person_profiles: 'identified_only'` mode and create a
// person profile for them. Gated on the real posthog SDK being loaded —
// `setIdentity` is only defined after array.js finishes loading, so
// checking for it is a reliable readiness signal.
function verifyPostHogIdentity() {
  if (typeof posthog === 'undefined') return;
  if (typeof posthog.setIdentity !== 'function') return;

  // No body: the endpoint signs the email on the caller's own session and
  // ignores anything sent to it. Sending a distinct_id is what made it an HMAC
  // oracle for any patron whose email you knew.
  fetch('/api/posthog/identity', {
    method: 'POST',
    headers: { 'Accept': 'application/json' },
    credentials: 'same-origin'
  })
    .then(function(r) { return r.ok ? r.json() : null; })
    .then(function(data) {
      // Use the id the server signed, so the two can never drift apart.
      if (!data || !data.hash || !data.distinct_id) return;
      posthog.setIdentity(data.distinct_id, data.hash);
    })
    .catch(function() { /* widget falls back to session-based access */ });
}

// Poll for the real posthog SDK to finish loading, then verify identity once.
// Invoked from the `phx:posthog_identify` handler after a patron's LiveView
// has pushed their identify event. Stops polling after the verification runs
// or after ~20s of waiting.
function pollAndVerifyPostHogIdentity() {
  var attempts = 0;
  function tick() {
    if (typeof posthog !== 'undefined' && typeof posthog.setIdentity === 'function') {
      verifyPostHogIdentity();
      return;
    }
    if (++attempts > 100) return;
    setTimeout(tick, 200);
  }
  tick();
}

// Click the PostHog widget's "Open chat" button to expand the panel
function clickOpenChat() {
  var container = document.getElementById('ph-conversations-widget-container');
  if (!container) return false;
  var btn = container.querySelector('button[aria-label="Open chat"]');
  if (btn) {
    btn.click();
    return true;
  }
  return false;
}

// Open support widget (called by FAQ page links and auto-open below)
window.openSupportWidget = function() {
  if (clickOpenChat()) return false; // panel opened, prevent link navigation
  // PostHog conversations widget unavailable (the visitor hasn't granted
  // analytics consent via the CMP, so PostHog never initialised). Offer the
  // cookie-chat modal, whose button reopens the consent message.
  var chatModal = document.getElementById('cookie-chat-modal');
  if (chatModal) {
    chatModal.style.display = 'block';
    return false;
  }
  // Fallback: let the href navigate (reloads page with ?contact=true)
  return true;
};

// Auto-open PostHog conversations widget when arriving from "Contact" footer link or redirect
document.addEventListener('DOMContentLoaded', function() {
  const urlParams = new URLSearchParams(window.location.search);
  if (urlParams.get('contact') === 'true') {
    const maxAttempts = 40;
    let attempts = 0;
    const tryOpen = setInterval(function() {
      attempts++;
      if (clickOpenChat()) {
        clearInterval(tryOpen);
        // Clean up the URL parameter
        const url = new URL(window.location);
        url.searchParams.delete('contact');
        window.history.replaceState({}, '', url);
      } else if (attempts >= maxAttempts) {
        clearInterval(tryOpen);
      }
    }, 250);
  }
});


// Trigger for PostHog surveys:

document.addEventListener('DOMContentLoaded', function () {
  setTimeout(function () {
    const surveyH1 = document.querySelector('.survey-h1');
    if (surveyH1) {
      surveyH1.classList.add('delayed-survey');
    }
  }, 120000); // 2 minutes
});


// Show progress bar on live navigation and form submits, if still loading after 500ms
topbar.config({barColors: {0: "#29d"}, shadowColor: "rgba(0, 0, 0, .3)"})
let topBarScheduled = undefined

window.addEventListener("phx:page-loading-start", () => {
  if(!topBarScheduled) {
    topBarScheduled = setTimeout(() => topbar.show(), 500)
  }
})

window.addEventListener("phx:page-loading-stop", () => {
  clearTimeout(topBarScheduled)
  topBarScheduled = undefined
  topbar.hide()
})

// Adblocker detection
document.addEventListener('DOMContentLoaded', function() {
  const overlay = document.getElementById('adblock-overlay');
  if (!overlay) return;
  // localStorage throws SecurityError in Firefox when storage is blocked;
  // treat that as "not dismissed" instead of breaking the handler.
  let dismissedAt = null;
  try {
    dismissedAt = localStorage.getItem('adblock_dismissed');
  } catch (e) {}
  if (dismissedAt && (Date.now() - parseInt(dismissedAt)) < 3 * 24 * 60 * 60 * 1000) return;

  // Deconflict overlapping ad/promo overlays: an adblock visitor can already
  // be looking at the paid-accounts promo (which itself offers an ad-free
  // option). Stacking the adblock modal on top of it produces a wall of
  // competing dialogs, so only ever show one of ours at a time — defer the
  // adblock modal while the promo is on screen.
  function promoVisible() {
    const promo = document.getElementById('paid-accounts-promo');
    return !!promo && promo.style.display !== 'none' && promo.offsetParent !== null;
  }

  function isOpen() {
    return overlay.style.display === 'flex';
  }

  function showAdblockModal(props) {
    if (promoVisible()) return;
    overlay.style.display = 'flex';
    if (typeof posthog !== 'undefined' && typeof posthog.capture === 'function') posthog.capture('adblock_modal_shown', props);
  }

  // Single dismissal path shared by every affordance (the "Got it" button, the
  // X, Escape, and click-outside) so the modal can never trap a visitor.
  function dismissAdblockModal() {
    if (!isOpen()) return;
    // Hide and persist first; the analytics call is best-effort and must never
    // be able to block dismissal. Under an ad blocker `posthog` can be present
    // but with `.capture` stripped — calling it then threw and left the modal
    // stuck open, so guard that the method is actually callable.
    // Guarded so a storage-blocked browser can still dismiss the modal —
    // an unguarded throw here would fire before the overlay is hidden.
    try {
      localStorage.setItem('adblock_dismissed', Date.now().toString());
    } catch (e) {}
    overlay.style.display = 'none';
    if (typeof posthog !== 'undefined' && typeof posthog.capture === 'function') posthog.capture('adblock_modal_dismissed');
  }

  // Cosmetic filtering — hiding bait elements — is extension-only behaviour.
  // A browser's built-in tracking protection (Firefox ETP blocks
  // googlesyndication.com, which is on the Disconnect advertising list it
  // ships with) blocks the network request but never touches the DOM. So a
  // still-visible probe alongside a blocked request points at browser- or
  // network-level blocking rather than an installed ad blocker.
  function isCosmeticFiltered() {
    const probe = document.getElementById('adblock-probe');
    return !probe ||
      probe.offsetHeight === 0 ||
      window.getComputedStyle(probe).display === 'none';
  }

  // The probe only means something when the page is on screen and the network
  // is behaving. Support ticket #11: a visitor was told they blocked ads while
  // AdSense served them interstitials in the same session — the probe had hung
  // for about a minute on a flaky mobile connection and we read the rejection
  // as an ad blocker.
  const PROBE_BUDGET_MS = 15000;

  function runAdblockProbe() {
    const startedAt = Date.now();

    const adProbe = fetch('https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js', {
      mode: 'no-cors',
      cache: 'no-store'
    })
      .then(function(r) { return r.type; })
      .catch(function() { return 'error'; });

    // A cross-origin fetch rejects identically whether it was blocked or the
    // connection simply failed, so pair the probe with a same-origin request
    // nothing would block.
    const control = fetch('/favicon.ico', { cache: 'no-store' })
      .then(function() { return true; })
      .catch(function() { return false; });

    Promise.all([adProbe, control]).then(function(results) {
      const adType = results[0];
      const controlReachable = results[1];
      const elapsed = Date.now() - startedAt;
      // Trust the network result only if the control succeeded and the probe
      // finished inside its budget; otherwise it describes the connection, not
      // ad blocking. Record the skip so a drop in modal volume stays readable.
      // The cosmetic check below is DOM-only and stands on its own either way.
      if (!controlReachable || elapsed > PROBE_BUDGET_MS) {
        if (typeof posthog !== 'undefined' && typeof posthog.capture === 'function') {
          posthog.capture('adblock_probe_skipped', {
            reason: controlReachable ? 'probe_timed_out' : 'control_unreachable',
            elapsed_ms: elapsed
          });
        }
      } else if (adType === 'basic') {
        // Genuine cross-origin no-cors fetch returns type 'opaque'.
        // Type 'basic' means UBO Lite intercepted and redirected to an empty response.
        showAdblockModal({ detection_method: 'redirected', cosmetic_filtering: isCosmeticFiltered(), control_reachable: true });
        return;
      } else if (adType === 'error') {
        // Hard network block (some adblockers do cause a network error)
        showAdblockModal({ detection_method: 'network_error', cosmetic_filtering: isCosmeticFiltered(), control_reachable: true });
        return;
      }
      // Fallback: CSS probe for cosmetic-blocking adblockers
      if (isCosmeticFiltered()) {
        showAdblockModal({ detection_method: 'cosmetic', cosmetic_filtering: true, control_reachable: controlReachable });
      }
    });
  }

  setTimeout(function() {
    if (document.visibilityState === 'visible') {
      runAdblockProbe();
      return;
    }
    // Prerendered and backgrounded documents report 'hidden' and still run
    // timers, so probing now would measure a page nobody is looking at. Chrome
    // prerenders omnibox and search results, which is most of our traffic —
    // wait for the page to come on screen rather than skipping the pageview.
    document.addEventListener('visibilitychange', function onVisible() {
      if (document.visibilityState !== 'visible') return;
      document.removeEventListener('visibilitychange', onVisible);
      runAdblockProbe();
    });
  }, 5000);

  // Null-guard each affordance independently so a missing element can never
  // abort wiring of the others (which would leave the modal with no way out).
  const adblockDismissBtn = document.getElementById('adblock-dismiss');
  if (adblockDismissBtn) adblockDismissBtn.addEventListener('click', dismissAdblockModal);
  const adblockCloseBtn = document.getElementById('adblock-close');
  if (adblockCloseBtn) adblockCloseBtn.addEventListener('click', dismissAdblockModal);

  // Click-outside: a click landing on the overlay backdrop (not the modal
  // card) closes it.
  overlay.addEventListener('click', function(e) {
    if (e.target === overlay) dismissAdblockModal();
  });

  const adblockKofiLink = document.querySelector('#adblock-modal a[href*="ko-fi.com"]');
  if (adblockKofiLink) {
    adblockKofiLink.addEventListener('click', function() {
      if (typeof posthog !== 'undefined' && typeof posthog.capture === 'function') posthog.capture('clicked_tipjar', { source: 'adblock_modal' });
    });
  }

  document.addEventListener('keydown', function(e) {
    if (!isOpen()) return;
    // Enter confirms ("Got it"); Escape dismisses. Both clear the modal.
    if (e.key === 'Enter' || e.key === 'Escape') {
      dismissAdblockModal();
    }
  });
});

// Cookie-gated chat icon (shown when PostHog conversations widget is unavailable)
document.addEventListener('DOMContentLoaded', function() {
  const chatIcon = document.getElementById('cookie-chat-icon');
  const chatModal = document.getElementById('cookie-chat-modal');
  if (!chatIcon || !chatModal) return;

  // The PostHog conversations widget only loads once analytics consent is
  // granted via the Funding Choices CMP. When PostHog hasn't initialised,
  // show this fallback icon so the visitor can still reach the consent
  // prompt. Re-check shortly after load to give PostHog time to start for
  // visitors who don't need a prompt (non-EEA/UK).
  function refreshChatIconVisibility() {
    var phReady = typeof posthog !== 'undefined' && posthog.__loaded;
    chatIcon.style.display = phReady ? 'none' : 'block';
  }
  refreshChatIconVisibility();
  setTimeout(refreshChatIconVisibility, 3000);

  chatIcon.addEventListener('click', function() {
    chatModal.style.display = chatModal.style.display === 'none' ? 'block' : 'none';
  });

  document.getElementById('cookie-chat-modal-close').addEventListener('click', function() {
    chatModal.style.display = 'none';
  });

  document.getElementById('cookie-chat-accept-from-modal').addEventListener('click', function() {
    chatModal.style.display = 'none';
    // Reopen the Funding Choices consent message so the visitor can grant
    // consent. Once they do, the TCF listener in root.html.heex initialises
    // PostHog and the conversations widget becomes available.
    if (window.googlefc && typeof window.googlefc.showRevocationMessage === 'function') {
      window.googlefc.showRevocationMessage();
    }
  });
});

// connect if there are any LiveViews on the page
liveSocket.connect()

// expose liveSocket on window for web console debug logs and latency simulation:
liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket

// Search (and every other interaction on this site) runs entirely over the
// LiveView websocket. Mobile browsers aggressively tear that socket down when
// the tab is backgrounded, the screen locks, or the network hands off between
// wifi and cellular. When that happens phx-change events are silently dropped
// and the search box looks broken. Force a prompt reconnect whenever the page
// comes back to the foreground or connectivity returns, instead of waiting for
// LiveView's reconnect backoff.
function ensureLiveConnected() {
  if (window.liveSocket && !window.liveSocket.isConnected()) {
    window.liveSocket.connect()
  }
}

document.addEventListener("visibilitychange", () => {
  if (document.visibilityState === "visible") ensureLiveConnected()
})
window.addEventListener("online", ensureLiveConnected)
window.addEventListener("pageshow", ensureLiveConnected)


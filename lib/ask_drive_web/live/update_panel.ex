defmodule AskDriveWeb.UpdatePanel do
  @moduledoc """
  The platform admin screen's 「アップデート」 tab (spec 12.8, F-1501–F-1506): the running and
  latest versions, starting an update (and what to do with a running batch), its progress and
  log, and the nightly check / automatic update settings. Events go to `AskDriveWeb.AdminLive`.
  """
  use AskDriveWeb, :html

  attr :status, :map, required: true
  attr :setting, :map, required: true
  attr :form, :any, required: true
  attr :latest, :any, default: nil
  attr :checking, :boolean, default: false
  attr :notify_test, :any, default: nil

  def update_tab(assigns) do
    assigns =
      assigns
      |> assign(:available, AskDrive.Updates.available_version(assigns.setting))
      # what an update goes to now: the latest or a stepping stone on the way (spec 12.10)
      |> assign(:next, AskDrive.Updates.next_version(assigns.setting))
      |> assign(:route, AskDrive.Updates.route(assigns.setting))
      |> assign(:blocked, AskDrive.Updates.blocked(assigns.setting))
      # RC versions (spec 12.9)
      |> assign(:running_rc?, AskDrive.Updates.rc?())
      |> assign(:rc, AskDrive.Updates.rc_version(assigns.setting))
      |> assign(:rc_blocked, AskDrive.Updates.rc_blocked(assigns.setting))
      |> assign(:rollback, AskDrive.Updates.rollback_target())
      |> assign(:redo, redo(assigns.setting))
      |> assign(:active?, assigns.status.phase in [:building, :waiting_batch, :restarting])
      |> assign(
        :last_log,
        if(assigns.status.phase == :idle, do: AskDrive.Updates.Server.last_log(), else: [])
      )

    ~H"""
    <div id="update-panel" class="space-y-6">
      <%!-- F-1510: on an RC --%>
      <div
        :if={@running_rc?}
        id="rc-running-note"
        class="p-4 rounded-2xl bg-amber-50 dark:bg-amber-950/40 border border-amber-200 dark:border-amber-900 text-sm text-amber-900 dark:text-amber-200 flex items-start gap-2"
      >
        <.icon name="hero-beaker" class="w-5 h-5 shrink-0" />
        <div class="space-y-0.5">
          <p class="font-semibold">
            {gettext("Running an RC version. It is not meant for production use.")}
          </p>
          <p :if={@rollback} class="text-xs">
            {gettext(
              "To go back: stable v%{version}, with the databases as they were at %{time} (the copy taken before the RC).",
              version: @rollback["version"],
              time: format_time(@rollback["taken_at"])
            )}
          </p>
          <p :if={!@rollback} class="text-xs">
            {gettext(
              "There is no pre-RC copy of the databases, so it can't go back to a stable version from this screen."
            )}
          </p>
        </div>
      </div>

      <%!-- F-1518: after going back to the copy before an update --%>
      <div
        :if={@redo}
        id="update-redo"
        class="p-5 rounded-2xl bg-white dark:bg-zinc-900 border border-amber-300 dark:border-amber-800 shadow-sm space-y-3 text-xs"
      >
        <div class="flex flex-wrap items-start justify-between gap-3">
          <h2 class="font-bold text-sm text-zinc-900 dark:text-zinc-100 flex items-center gap-2">
            <.icon name="hero-arrow-uturn-left" class="w-5 h-5 text-amber-600" />
            {gettext("The databases went back to the copy taken at %{time}",
              time: format_time(@redo["taken_at"])
            )}
          </h2>
          <button
            type="button"
            id="ack-update-redo-btn"
            phx-click="ack_update_redo"
            class="px-3 py-1.5 rounded-lg border border-zinc-200 dark:border-zinc-700 hover:bg-zinc-100 dark:hover:bg-zinc-800 transition"
          >
            {gettext("Mark as checked")}
          </button>
        </div>
        <div :if={@redo["reapplied"] != []} id="update-redo-reapplied">
          <p class="font-medium text-zinc-700 dark:text-zinc-300">
            {gettext("Security changes made since the copy, applied again:")}
          </p>
          <ul class="list-disc pl-5 text-zinc-600 dark:text-zinc-400">
            <li :for={line <- @redo["reapplied"]}>{line}</li>
          </ul>
        </div>
        <div :if={@redo["redo"] != []} id="update-redo-list">
          <p class="font-medium text-zinc-700 dark:text-zinc-300">{gettext("To redo:")}</p>
          <ul class="list-disc pl-5 text-zinc-600 dark:text-zinc-400">
            <li :for={line <- @redo["redo"]}>{line}</li>
          </ul>
        </div>
        <div
          :if={@redo["failed"] != []}
          id="update-redo-failed"
          class="text-red-700 dark:text-red-300"
        >
          <p class="font-medium">{gettext("Failed:")}</p>
          <ul class="list-disc pl-5">
            <li :for={line <- @redo["failed"]}>{line}</li>
          </ul>
        </div>
        <p :if={@redo["reapplied"] == [] and @redo["redo"] == [] and @redo["failed"] == []}>
          {gettext("Nothing made since the copy needs to be applied again or redone.")}
        </p>
      </div>
      <%!-- Versions --%>
      <div
        id="update-card"
        class="p-6 rounded-2xl bg-white dark:bg-zinc-900 border border-zinc-200/80 dark:border-zinc-800 shadow-sm space-y-4"
      >
        <div class="flex flex-wrap items-start justify-between gap-4">
          <div>
            <h2 class="font-bold text-base text-zinc-900 dark:text-zinc-100 flex items-center gap-2">
              <.icon name="hero-arrow-path-rounded-square" class="w-5 h-5 text-indigo-600" />
              {gettext("AskDrive updates")}
            </h2>
            <p class="text-xs text-zinc-500 mt-1 leading-relaxed max-w-2xl">
              {gettext(
                "A new version is built in the background while the server and batches keep running, then switched to with a short restart (about 30 seconds). During the restart, open screens show “Updating” and reload automatically when it is done."
              )}
            </p>
          </div>
          <button
            type="button"
            id="check-updates-btn"
            phx-click="check_updates"
            disabled={@checking}
            class="px-3.5 py-2 rounded-xl border border-zinc-200 dark:border-zinc-700 hover:bg-zinc-100 dark:hover:bg-zinc-800 text-xs font-medium flex items-center gap-1.5 transition disabled:opacity-50"
          >
            <.icon name="hero-arrow-path" class={["w-4 h-4", @checking && "animate-spin"]} />
            {if @checking, do: gettext("Checking…"), else: gettext("Check now")}
          </button>
        </div>

        <%!-- Progress: what the update is doing, and its terminal output (F-1502) --%>
        <div
          :if={@status.phase != :idle}
          id="update-progress"
          class="pt-4 border-t border-zinc-200/60 dark:border-zinc-800 space-y-3"
        >
          <div class="flex flex-wrap items-center justify-between gap-3">
            <div class="flex items-center gap-2">
              <span class={[
                "px-2 py-0.5 rounded-full text-[11px] font-semibold",
                phase_class(@status.phase)
              ]}>
                {phase_label(@status.phase)}
              </span>
              <span class="text-xs text-zinc-500">
                v{@status.from} → {if @status.to,
                  do: "v#{@status.to}",
                  else: gettext("latest version")}
                <span :if={@status.by}> · {@status.by}</span>
                <span :if={@status.started_at}>
                  · {gettext("started %{time}",
                    time: AskDrive.Clock.format(@status.started_at, "%H:%M")
                  )}
                </span>
              </span>
            </div>
            <div class="flex items-center gap-2">
              <button
                :if={@status.phase == :building}
                type="button"
                id="cancel-update-btn"
                phx-click="cancel_update"
                data-confirm={gettext("Cancel the build? (The running server is not affected.)")}
                class="px-3 py-1.5 rounded-lg border border-zinc-200 dark:border-zinc-700 hover:bg-zinc-100 dark:hover:bg-zinc-800 text-xs transition"
              >
                {gettext("Abort")}
              </button>
              <button
                :if={@status.phase == :waiting_batch}
                type="button"
                id="restart-now-btn"
                phx-click="restart_now"
                data-confirm={
                  gettext(
                    "Restart now without waiting for the batch? The file (or chunk) being processed will be redone."
                  )
                }
                class="px-3 py-1.5 rounded-lg bg-amber-600 hover:bg-amber-700 text-white text-xs font-medium transition"
              >
                {gettext("Restart now")}
              </button>
            </div>
          </div>
          <p
            id="update-message"
            class="text-sm text-zinc-800 dark:text-zinc-200 flex items-center gap-2"
          >
            <.icon :if={@active?} name="hero-arrow-path" class="w-4 h-4 animate-spin text-indigo-600" />
            {@status.message}
          </p>
          <pre
            :if={@status.log != []}
            id="update-log"
            phx-hook=".ScrollToEnd"
            class="p-3 rounded-lg bg-zinc-950 text-zinc-200 text-[11px] leading-relaxed max-h-80 overflow-y-auto whitespace-pre-wrap"
          >{Enum.join(@status.log, "\n")}</pre>
          <script :type={Phoenix.LiveView.ColocatedHook} name=".ScrollToEnd">
            export default {
              mounted() { this.el.scrollTop = this.el.scrollHeight },
              updated() { this.el.scrollTop = this.el.scrollHeight }
            }
          </script>
        </div>

        <dl class="grid grid-cols-1 sm:grid-cols-3 gap-3 text-xs">
          <div class="p-3 rounded-xl bg-zinc-50 dark:bg-zinc-950 border border-zinc-200/60 dark:border-zinc-800">
            <dt class="text-zinc-500">{gettext("Running version")}</dt>
            <dd
              id="update-current"
              class="mt-1 font-mono text-base font-semibold text-zinc-900 dark:text-zinc-100"
            >
              v{AskDrive.version()}
              <span
                :if={@running_rc?}
                class="ml-1 align-middle text-[10px] font-sans font-semibold px-1.5 py-0.5 rounded-full bg-amber-500 text-white"
              >
                {gettext("RC")}
              </span>
            </dd>
          </div>
          <div class={[
            "p-3 rounded-xl border",
            if(@available,
              do: "bg-indigo-50 dark:bg-indigo-950/40 border-indigo-200 dark:border-indigo-900",
              else: "bg-zinc-50 dark:bg-zinc-950 border-zinc-200/60 dark:border-zinc-800"
            )
          ]}>
            <dt class="text-zinc-500">{gettext("Latest")}</dt>
            <dd
              id="update-latest"
              class="mt-1 font-mono text-base font-semibold text-zinc-900 dark:text-zinc-100"
            >
              {if @setting.update_latest_version, do: "v#{@setting.update_latest_version}", else: "—"}
              <span
                :if={@available}
                class="ml-1 align-middle text-[10px] font-sans font-semibold px-1.5 py-0.5 rounded-full bg-indigo-600 text-white"
              >
                {gettext("New version available")}
              </span>
              <span
                :if={@setting.update_latest_version && !@available}
                class="ml-1 align-middle text-[10px] font-sans text-emerald-600 dark:text-emerald-400"
              >
                {gettext("Up to date")}
              </span>
            </dd>
          </div>
          <div class="p-3 rounded-xl bg-zinc-50 dark:bg-zinc-950 border border-zinc-200/60 dark:border-zinc-800">
            <dt class="text-zinc-500">{gettext("Last checked")}</dt>
            <dd class="mt-1 text-zinc-700 dark:text-zinc-300">
              {if @setting.update_checked_at,
                do: AskDrive.Clock.format(@setting.update_checked_at, "%Y-%m-%d %H:%M"),
                else: gettext("Not checked yet")}
            </dd>
          </div>
        </dl>

        <%= case @latest do %>
          <% {:error, message} -> %>
            <p id="update-check-error" class="text-xs text-red-600 dark:text-red-400">{message}</p>
          <% {:ok, latest} -> %>
            <details
              :if={latest.notes != ""}
              id="update-notes"
              class="text-xs"
              open={@available != nil}
            >
              <summary class="cursor-pointer text-zinc-600 dark:text-zinc-400 select-none">
                {gettext("Release notes for v%{version}", version: latest.version)}
                <a
                  :if={latest.url}
                  href={latest.url}
                  target="_blank"
                  rel="noopener noreferrer"
                  class="ml-1 underline text-indigo-600"
                >{gettext("View on GitHub")}</a>
              </summary>
              <pre class="mt-2 p-3 rounded-lg bg-zinc-50 dark:bg-zinc-950 text-[11px] text-zinc-700 dark:text-zinc-300 whitespace-pre-wrap max-h-60 overflow-y-auto">{latest.notes}</pre>
            </details>
          <% _ -> %>
        <% end %>

        <%!-- F-1522: the latest can't be reached in one step --%>
        <div
          :if={@next && @available && @next != @available}
          id="update-route"
          class="p-3 rounded-xl bg-amber-50 dark:bg-amber-950/40 border border-amber-200 dark:border-amber-900 text-xs text-amber-900 dark:text-amber-200 space-y-1"
        >
          <p class="font-medium flex items-center gap-1.5">
            <.icon name="hero-arrow-trending-up" class="w-4 h-4" />
            {gettext(
              "v%{latest} can't be updated to directly from v%{current}. Update to v%{next} first (the release notes give the reason).",
              latest: @available,
              current: AskDrive.version(),
              next: @next
            )}
          </p>
          <p id="update-route-steps" class="font-mono">
            {Enum.map_join(["v" <> AskDrive.version() | Enum.map(@route, &("v" <> &1))], " → ", & &1)}
          </p>
          <p class="text-amber-800/80 dark:text-amber-300/80">
            {gettext(
              "Once on v%{next}, the next step shows here. Nightly automatic updates take one step a night.",
              next: @next
            )}
          </p>
        </div>

        <p
          :if={@blocked}
          id="update-blocked"
          class="p-3 rounded-xl bg-red-50 dark:bg-red-950/40 border border-red-200 dark:border-red-900 text-xs text-red-800 dark:text-red-200 flex items-start gap-1.5"
        >
          <.icon name="hero-exclamation-triangle" class="w-4 h-4 shrink-0 mt-px" />
          <span>{@blocked}</span>
        </p>

        <p
          :if={@setting.update_last_result}
          id="update-last-result"
          class="text-xs text-zinc-600 dark:text-zinc-400 flex items-center gap-1.5"
        >
          <.icon name="hero-clock" class="w-3.5 h-3.5 text-zinc-400" />
          {gettext("Last update: %{result}", result: @setting.update_last_result)}
        </p>

        <%!-- the output of the last update, still readable after its restart --%>
        <details
          :if={@status.phase == :idle and @last_log != []}
          id="update-last-log"
          class="text-xs"
        >
          <summary class="cursor-pointer text-zinc-600 dark:text-zinc-400 hover:text-zinc-900 dark:hover:text-zinc-100 select-none">
            {gettext("Output of the last update")}
          </summary>
          <pre
            id="update-last-log-output"
            class="mt-2 p-3 rounded-lg bg-zinc-950 text-zinc-200 text-[11px] leading-relaxed max-h-80 overflow-y-auto whitespace-pre-wrap"
          >{Enum.join(@last_log, "\n")}</pre>
        </details>

        <%!-- Start --%>
        <form
          :if={!@active?}
          id="start-update-form"
          phx-submit="start_update"
          class="pt-4 border-t border-zinc-200/60 dark:border-zinc-800 flex flex-col sm:flex-row sm:items-start gap-4 sm:gap-6"
        >
          <div class="shrink-0 space-y-2 sm:max-w-[16rem]">
            <%!-- only when a newer version is out: nothing to do on the latest one --%>
            <button
              type="submit"
              id="start-update-btn"
              disabled={!@next}
              data-confirm={
                gettext(
                  "Update AskDrive to v%{version}? Once the build is done, it restarts for about 30 seconds.",
                  version: to_string(@next)
                )
              }
              class="w-full sm:w-auto justify-center px-5 py-2.5 rounded-xl bg-indigo-600 hover:bg-indigo-700 text-white font-medium text-xs shadow-sm flex items-center gap-1.5 transition disabled:opacity-40 disabled:cursor-not-allowed disabled:hover:bg-indigo-600"
            >
              <.icon name="hero-arrow-down-tray" class="w-4 h-4" />
              {if @next && @next != @available,
                do: gettext("Update to v%{version}", version: @next),
                else: gettext("Update now")}
            </button>
            <%!-- on the latest version the box above already says so --%>
            <span
              :if={!@next && !@blocked && !(@setting.update_latest_version && !@available)}
              id="start-update-hint"
              class="block text-xs text-zinc-500 leading-relaxed"
            >
              {gettext("Check for the latest version with “Check now” to be able to update.")}
            </span>
            <%!-- F-1513: gone back from this version --%>
            <span
              :if={@available && AskDrive.Updates.skipped?(@available, @setting)}
              id="update-skip-note"
              class="block text-xs text-amber-700 dark:text-amber-300 leading-relaxed"
            >
              {gettext(
                "Gone back from v%{version}: the nightly automatic update doesn't take it again (it resumes with a newer version). “Update now” still can.",
                version: @setting.update_skip_version
              )}
            </span>
          </div>
          <fieldset class="flex-1 min-w-0 space-y-1.5 text-xs text-zinc-700 dark:text-zinc-300">
            <legend class="font-medium text-zinc-800 dark:text-zinc-200 mb-1">
              {gettext("If the build finishes while a batch is running")}
            </legend>
            <label class="flex items-start gap-2 cursor-pointer">
              <input type="radio" name="wait" value="boundary" checked class="mt-0.5" />
              <span>
                <strong>{gettext("Pause at a break point, restart, and resume where it left off after the restart")}</strong>{gettext(
                  " (recommended; it stops once the file / chunk being processed is finished)"
                )}
              </span>
            </label>
            <label class="flex items-start gap-2 cursor-pointer">
              <input type="radio" name="wait" value="batch_end" class="mt-0.5" />
              <span>
                {gettext(
                  "Wait until the batch finishes, then restart (during the nightly batch this can take until morning)"
                )}
              </span>
            </label>
          </fieldset>
        </form>

        <%!-- RC versions, spec 12.9: part of the updates card --%>
        <div
          id="update-rc"
          class="pt-4 border-t border-zinc-200/60 dark:border-zinc-800 space-y-3"
        >
          <AskDriveWeb.FeatureToggle.toggle
            id="toggle-update-rc"
            feature="update_rc"
            on={@setting.update_rc_enabled == true}
            label={gettext("Receive RC version updates")}
            hint={
              gettext(
                "Only on a development server. When on, “Check now” also looks for RC versions (vX.Y.Z-rc.N), the versions tried before a stable release. Updating to an RC is always by hand (never at night); from an RC, a newer stable version is taken by hand or at night as usual."
              )
            }
            confirm_on={
              gettext(
                "RC versions are for development servers. Going back from an RC restores the databases to the copy taken before it, and what happened during the RC (index, sign-ins, questions, settings) is lost. Turn on?"
              )
            }
          />

          <%!-- only when an RC newer than the running version is out: on the latest RC there
               is nothing to show --%>
          <div
            :if={@setting.update_rc_enabled and (@rc || @rc_blocked)}
            id="update-rc-available"
            class="pt-3 border-t border-zinc-200/60 dark:border-zinc-800 space-y-2 text-xs"
          >
            <p class="text-zinc-600 dark:text-zinc-400">
              {gettext("Latest RC version")}:
              <span
                id="update-rc-latest"
                class="font-mono font-semibold text-zinc-900 dark:text-zinc-100"
              >
                {if @setting.update_rc_version, do: "v#{@setting.update_rc_version}", else: "—"}
              </span>
            </p>
            <p
              :if={@rc_blocked}
              id="update-rc-blocked"
              class="p-2.5 rounded-lg bg-red-50 dark:bg-red-950/40 text-red-800 dark:text-red-200"
            >
              {@rc_blocked}
            </p>
            <form :if={@rc} id="start-rc-update-form" phx-submit="start_rc_update">
              <input type="hidden" name="wait" value="boundary" />
              <button
                type="submit"
                id="start-rc-update-btn"
                data-confirm={
                  gettext(
                    "Update to RC v%{version}? RC versions are not for production. Just before the restart all databases are copied; going back to a stable version restores that copy and loses what happened during the RC.",
                    version: @rc
                  )
                }
                class="px-4 py-2 rounded-xl bg-amber-600 hover:bg-amber-700 text-white font-medium shadow-sm flex items-center gap-1.5 transition"
              >
                <.icon name="hero-beaker" class="w-4 h-4" /> {gettext("Update to RC v%{version}",
                  version: @rc
                )}
              </button>
            </form>
          </div>

          <%!-- F-1513: back to the version the copy before the update was taken on, for 7 days
               (as long as an RC runs) --%>
          <form
            :if={@rollback && !@active?}
            id="rollback-form"
            phx-submit="start_rollback"
            class="pt-3 border-t border-zinc-200/60 dark:border-zinc-800 flex flex-col sm:flex-row sm:items-center gap-3 text-xs"
          >
            <input type="hidden" name="wait" value="boundary" />
            <button
              type="submit"
              id="start-rollback-btn"
              data-confirm={
                gettext(
                  "Go back to v%{version} and restore the databases to %{time}? What happened since is lost (the current databases are kept aside for 7 days).",
                  version: @rollback["version"],
                  time: format_time(@rollback["taken_at"])
                )
              }
              class="shrink-0 whitespace-nowrap px-4 py-2 rounded-xl border border-amber-300 dark:border-amber-800 text-amber-800 dark:text-amber-200 hover:bg-amber-50 dark:hover:bg-amber-950/40 font-medium flex items-center gap-1.5 transition"
            >
              <.icon name="hero-arrow-uturn-left" class="w-4 h-4" /> {gettext(
                "Go back to v%{version}",
                version: @rollback["version"]
              )}
            </button>
            <p class="text-zinc-600 dark:text-zinc-400 leading-relaxed">
              {gettext(
                "Go back to v%{version}: the databases are restored to the copy taken at %{time}, just before updating from it. What happened since (index updates, sign-ins, questions, settings, desks created) is lost; the index catches up with the next nightly sync.",
                version: @rollback["version"],
                time: format_time(@rollback["taken_at"])
              )}
              <span :if={@rollback["until"]} id="rollback-until">
                {gettext(
                  "Possible until %{time}; then the copy is removed. The nightly automatic update doesn't take the version gone back from again.",
                  time: format_time(@rollback["until"])
                )}
              </span>
            </p>
          </form>
        </div>
      </div>

      <%!-- Settings --%>
      <div class="p-6 rounded-2xl bg-white dark:bg-zinc-900 border border-zinc-200/80 dark:border-zinc-800 shadow-sm space-y-4">
        <h2 class="font-bold text-base text-zinc-900 dark:text-zinc-100 flex items-center gap-2">
          <.icon name="hero-moon" class="w-5 h-5 text-indigo-600" /> {gettext("Nightly updates")}
        </h2>
        <div id="update-settings" class="space-y-2">
          <AskDriveWeb.FeatureToggle.toggle
            id="toggle-update-check"
            feature="update_check"
            on={@setting.update_check_enabled == true}
            label={gettext("Check for a new version every night")}
            hint={
              gettext(
                "At the start of the night window. When one is found, it is shown on this screen and in the admin screen header."
              )
            }
          />
          <AskDriveWeb.FeatureToggle.toggle
            id="toggle-update-auto-apply"
            feature="update_auto_apply"
            on={@setting.update_auto_apply == true}
            label={gettext("Update automatically when a new version is found")}
            hint={gettext("Runs before the nightly batch; the batch starts after the restart.")}
            confirm_on={
              gettext(
                "On a night when a new version is found, AskDrive will update and restart automatically. Continue?"
              )
            }
          />
          <p class="text-[11px] text-zinc-500 leading-relaxed">
            {gettext(
              "Even with automatic updates, if the build fails the running version keeps running. Switching over automatically by restarting requires AskDrive to be a resident service ("
            )}<code class="font-mono">./app.sh service install</code>{gettext(
              ") registered on the server."
            )}
          </p>
        </div>
      </div>

      <%!-- Notices to Google Chat (F-1507) --%>
      <div
        id="update-notify"
        class="p-6 rounded-2xl bg-white dark:bg-zinc-900 border border-zinc-200/80 dark:border-zinc-800 shadow-sm space-y-4"
      >
        <div>
          <h2 class="font-bold text-base text-zinc-900 dark:text-zinc-100 flex items-center gap-2">
            <.icon name="hero-bell-alert" class="w-5 h-5 text-indigo-600" /> {gettext(
              "Notifications (Google Chat)"
            )}
          </h2>
          <p class="text-xs text-zinc-500 mt-1 leading-relaxed max-w-2xl">
            {gettext(
              "Posts to a Google Chat space when an update starts and when the new version has started and is running normally (automatic and manual alike). If only the start notice arrives and no completion notice follows, AskDrive may have failed to start after the restart. A failed build, or starting on the old version, is also notified."
            )}
          </p>
        </div>
        <ol class="list-decimal pl-5 text-[11px] text-zinc-600 dark:text-zinc-400 space-y-0.5">
          <li>
            {gettext(
              "In Google Chat, open the space to notify, then space name → “Apps & integrations” → “Add webhooks”"
            )}
          </li>
          <li>{gettext("Enter a name (e.g. AskDrive), save, and copy the URL shown")}</li>
          <li>{gettext("Paste it below, save, and check that “Send test” arrives")}</li>
        </ol>
        <.form
          for={@form}
          id="notify-settings-form"
          phx-submit="save_notify_settings"
          class="space-y-3"
        >
          <.input
            field={@form[:google_chat_webhook_url]}
            type="password"
            value=""
            autocomplete="off"
            label={
              if AskDrive.Notify.GoogleChat.configured?(@setting),
                do: gettext("Webhook URL (set; enter only to change it)"),
                else: gettext("Webhook URL (not set)")
            }
            placeholder="https://chat.googleapis.com/v1/spaces/.../messages?key=...&token=..."
          />
          <div class="flex flex-wrap items-center justify-end gap-2">
            <button
              :if={AskDrive.Notify.GoogleChat.configured?(@setting)}
              type="button"
              id="clear-google-chat-btn"
              phx-click="clear_google_chat"
              data-confirm={
                gettext("Delete the Google Chat webhook URL? (Notifications will stop arriving.)")
              }
              class="px-3.5 py-2 rounded-xl border border-zinc-200 dark:border-zinc-700 hover:bg-red-50 hover:text-red-700 dark:hover:bg-red-950/40 text-xs transition"
            >
              {gettext("Delete")}
            </button>
            <button
              :if={AskDrive.Notify.GoogleChat.configured?(@setting)}
              type="button"
              id="test-google-chat-btn"
              phx-click="test_google_chat"
              phx-disable-with={gettext("Sending…")}
              class="px-3.5 py-2 rounded-xl border border-zinc-200 dark:border-zinc-700 hover:bg-zinc-100 dark:hover:bg-zinc-800 text-xs font-medium transition"
            >
              {gettext("Send test")}
            </button>
            <button
              type="submit"
              id="save-notify-settings-btn"
              class="px-5 py-2.5 rounded-xl bg-indigo-600 hover:bg-indigo-700 text-white font-medium text-xs shadow-sm transition"
            >
              {gettext("Save")}
            </button>
          </div>
        </.form>
        <%= case @notify_test do %>
          <% :ok -> %>
            <p id="google-chat-test-result" class="text-xs text-emerald-600 dark:text-emerald-400">
              {gettext("Test notice sent. Check that it arrived in the Google Chat space.")}
            </p>
          <% {:error, message} -> %>
            <p id="google-chat-test-result" class="text-xs text-red-600 dark:text-red-400">
              {message}
            </p>
          <% _ -> %>
        <% end %>
      </div>
    </div>
    """
  end

  defp redo(%{update_redo: json}) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, %{} = report} ->
        Map.merge(%{"reapplied" => [], "redo" => [], "failed" => []}, report)

      _ ->
        nil
    end
  end

  defp redo(_setting), do: nil

  defp format_time(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, dt, _} -> AskDrive.Clock.format(dt, "%Y-%m-%d %H:%M")
      _ -> iso
    end
  end

  defp format_time(_), do: "—"

  defp phase_label(:building), do: gettext("Building")
  defp phase_label(:waiting_batch), do: gettext("Waiting to restart")
  defp phase_label(:restarting), do: gettext("Restarting")
  defp phase_label(:built), do: gettext("Build done (restart manually)")
  defp phase_label(:failed), do: gettext("Failed / cancelled")
  defp phase_label(_), do: ""

  defp phase_class(:failed), do: "bg-red-50 text-red-700 dark:bg-red-950/50 dark:text-red-300"

  defp phase_class(:built),
    do: "bg-amber-50 text-amber-700 dark:bg-amber-950/50 dark:text-amber-300"

  defp phase_class(_),
    do: "bg-blue-50 text-blue-700 dark:bg-blue-950/50 dark:text-blue-300 animate-pulse"
end

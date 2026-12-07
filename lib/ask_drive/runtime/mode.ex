defmodule AskDrive.Runtime.Mode do
  @moduledoc """
  GenServer for managing system runtime phase modes and LLM model residency.

  Three phases:
  - `:daytime` (07:00 - 19:00 default): Embedding model kept resident (`keep_alive: -1`), text generation disabled.
  - `:standby` (19:00 - 00:00 default, and the night window while no batch runs): All models unloaded (`keep_alive: 0`), text generation disabled.
  - `:night_batch` (while a batch runs; the automatic one starts in the 00:00 - 07:00 window): Generation enabled, models swapped per pipeline phase with strict single-model residency.

  The whole mechanism exists to stop the generation and embedding models from competing for
  8GB of RAM. A provider running off-machine consumes none of it, so when generation is
  served by a remote API the phase no longer gates it (R-106), and residency control is
  skipped for a remote embedding provider too (R-107).
  """
  use GenServer
  require Logger

  alias AskDrive.LLM
  alias AskDrive.Settings

  @valid_modes [:daytime, :standby, :night_batch]
  @mode_key {__MODULE__, :mode}
  # loading or unloading a model on a slow machine can take a while
  @transition_timeout 120_000

  # --- Client API ---

  @doc """
  Starts the Runtime.Mode server.
  """
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Gets the current runtime mode (`:daytime`, `:standby`, or `:night_batch`).
  """
  def current_mode do
    case :persistent_term.get(@mode_key, nil) do
      nil -> GenServer.call(__MODULE__, :get_mode)
      mode -> mode
    end
  end

  @doc """
  Sets the runtime mode manually (e.g. for testing, manual batch trigger, or transition).
  """
  def set_mode(mode) when mode in @valid_modes do
    GenServer.call(__MODULE__, {:set_mode, mode}, @transition_timeout)
  end

  @doc """
  Checks if text generation by LLM is permitted in the current mode.
  Returns `:ok` or `{:error, :generation_disabled}`.
  """
  def check_generation_allowed do
    # The caller's app settings (read here, in the caller's process): one app may generate
    # on a cloud API in the daytime while another is local (spec 6.11)
    setting = Settings.get_setting()

    allowed? =
      current_mode() == :night_batch or
        (setting && setting.daytime_llm_enabled) or
        not LLM.local_generation?(setting)

    if allowed?, do: :ok, else: {:error, :generation_disabled}
  end

  @doc """
  Forces re-evaluation of current mode based on system time and configured business hours.
  """
  def sync_with_clock do
    GenServer.call(__MODULE__, :sync_with_clock, @transition_timeout)
  end

  @doc """
  A batch starts in the calling process: with `night?` (a full batch) the mode becomes
  `:night_batch`. Several desks' batches can run at once (their generation on cloud APIs,
  F-841); the mode is left only when the last of them ends (`end_batch/0`) or its process
  dies.
  """
  def begin_batch(night?) do
    GenServer.call(__MODULE__, {:begin_batch, self(), night?}, @transition_timeout)
  end

  @doc """
  Leaves the batch: once no other batch runs, switches to whatever mode the clock calls for.
  `sync_with_clock/0` deliberately never leaves `:night_batch` (so a clock tick can't pull
  the rug out from under a running batch), which is why the batch itself must call this when
  it finishes.
  """
  def end_batch do
    GenServer.call(__MODULE__, {:end_batch, self()}, @transition_timeout)
  end

  # --- GenServer Callbacks ---

  @impl true
  def init(_opts) do
    # Calculate mode based on current time
    initial_mode = resting_mode(calculate_current_mode())
    Logger.info("AskDrive.Runtime.Mode initialized with mode: #{initial_mode}")

    # Transition into initial mode
    apply_mode_transition(nil, initial_mode)

    # Schedule clock check every 1 minute
    schedule_clock_tick()

    {:ok, %{mode: initial_mode, batches: %{}}}
  end

  @impl true
  def handle_call(:get_mode, _from, state) do
    {:reply, state.mode, state}
  end

  @impl true
  def handle_call({:set_mode, new_mode}, _from, state) do
    if state.mode != new_mode do
      Logger.info("Runtime mode transitioning from #{state.mode} to #{new_mode}")
      apply_mode_transition(state.mode, new_mode)
    end

    {:reply, :ok, %{state | mode: new_mode}}
  end

  @impl true
  def handle_call({:begin_batch, pid, night?}, _from, state) do
    state = %{state | batches: Map.put(state.batches, Process.monitor(pid), pid)}

    if night? and state.mode != :night_batch do
      Logger.info("Runtime mode transitioning from #{state.mode} to night_batch")
      apply_mode_transition(state.mode, :night_batch)
      {:reply, :ok, %{state | mode: :night_batch}}
    else
      {:reply, :ok, state}
    end
  end

  def handle_call({:end_batch, pid}, _from, state) do
    {mine, others} = Map.split_with(state.batches, fn {_ref, p} -> p == pid end)
    Enum.each(Map.keys(mine), &Process.demonitor(&1, [:flush]))
    state = %{state | batches: others}

    # another desk's batch still runs (F-841): it keeps the mode
    if others != %{} do
      {:reply, state.mode, state}
    else
      target = resting_mode(calculate_current_mode())

      if target != state.mode do
        Logger.info("Batch finished; runtime mode transitioning from #{state.mode} to #{target}")
        apply_mode_transition(state.mode, target)
      end

      {:reply, target, %{state | mode: target}}
    end
  end

  @impl true
  def handle_call(:sync_with_clock, _from, state) do
    new_state = follow_clock(state, "Clock sync")
    {:reply, new_state.mode, new_state}
  end

  # a batch's process died without end_batch/0: the next clock tick sees it no longer runs
  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    {:noreply, %{state | batches: Map.delete(state.batches, ref)}}
  end

  def handle_info(:clock_tick, state) do
    # tonight's update check first (F-1504): an automatic update then runs before the batch
    if Application.get_env(:ask_drive, :auto_update_check, true),
      do: AskDrive.Updates.maybe_nightly()

    # the Let's Encrypt certificate, once a night when it is due for renewal (F-1011)
    if Application.get_env(:ask_drive, :auto_acme_renewal, true),
      do: AskDrive.ACME.Renewal.maybe_nightly()

    # the directory's users for completing e-mail fields, once a night (F-1313)
    if Application.get_env(:ask_drive, :auto_ldap_directory, true),
      do: AskDrive.Ldap.Directory.maybe_refresh()

    maybe_start_nightly_batch()
    new_state = follow_clock(state, "Clock tick")
    schedule_clock_tick()
    {:noreply, new_state}
  rescue
    # A database that can't be read for a moment (locked, or between tests' sandboxes) must
    # not take this process down — a few such crashes in a row stop the whole application.
    # The next tick, a minute later, tries again.
    e ->
      Logger.warning("Clock tick skipped: #{Exception.message(e)}")
      schedule_clock_tick()
      {:noreply, state}
  end

  # `:night_batch` belongs to a running batch: the scheduler enters it and leaves it via
  # end_batch/0, and the clock never touches it while a batch runs. Outside a batch the
  # night window rests in `:standby`. (The clock used to switch into `:night_batch` itself
  # and then refused to ever leave it, so the mode stuck there until a restart.)
  defp follow_clock(state, reason) do
    # a batch still in it (begin_batch/1), or one recorded as running
    if state.mode == :night_batch and
         (state.batches != %{} or AskDrive.Batch.Scheduler.running_anywhere?()) do
      state
    else
      target = resting_mode(calculate_current_mode())

      if target != state.mode do
        Logger.info("#{reason}: runtime mode transitioning from #{state.mode} to #{target}")
        apply_mode_transition(state.mode, target)
      end

      %{state | mode: target}
    end
  end

  defp resting_mode(:night_batch), do: :standby
  defp resting_mode(mode), do: mode

  # The nightly batch (spec 6.3) had no trigger at all: nothing ever called run_batch/1
  # except the admin button. Start it from the clock once per night window. "Once" is read
  # from batch_runs, so a restart inside the window doesn't start a second one.
  # Every app gets its nightly run, one after another in a single task: there is one local
  # model, and run_batch refuses to start while any app's batch is running (spec 6.11).
  # The desks import first, then share the time left for generation (F-355).
  defp maybe_start_nightly_batch do
    if Application.get_env(:ask_drive, :auto_nightly_batch, true) and
         not AskDrive.Batch.Scheduler.running_anywhere?() do
      # a desk whose database isn't running is left out (it would raise here, and no
      # desk would get its night)
      due =
        Enum.filter(AskDrive.Apps.list(), fn app ->
          AskDrive.Apps.available?(app) and AskDrive.Apps.with_app(app, &nightly_due?/0)
        end)

      if due != [] do
        Logger.info(
          "Night window reached: nightly batch for #{Enum.map_join(due, ", ", & &1.slug)}"
        )

        Task.start(fn -> AskDrive.Batch.Night.run(due) end)
      end
    end
  rescue
    e -> Logger.error("Could not start the nightly batch: #{Exception.message(e)}")
  end

  @doc """
  Whether the current app's nightly batch should start now: inside the night window,
  nothing running anywhere, and no automatic batch of this app has run in this window yet (one aborted by a restart doesn't count, and
  neither does a manual run: running a batch by hand in the evening must not cancel the
  night's automatic one, as happened on 2026-09-28).
  """
  def nightly_due?(now \\ AskDrive.Clock.local_now()) do
    # an update under way first: the batch starts after its restart (F-1504)
    Settings.get_setting!().auto_batch_enabled != false and
      calculate_current_mode(now) == :night_batch and
      not AskDrive.Updates.busy?() and
      not AskDrive.Batch.Scheduler.running_anywhere?() and
      not AskDrive.Batch.Scheduler.ran_since?(night_window_start_utc(now))
  end

  @doc """
  Start of the current (or most recent) night window, in UTC: today's `batch_start_hour`
  in local time, or yesterday's if that is still in the future.
  """
  def night_window_start_utc(now \\ AskDrive.Clock.local_now()) do
    setting = Settings.platform_setting()
    start_h = (setting && setting.batch_start_hour) || 0
    today_start = NaiveDateTime.new!(NaiveDateTime.to_date(now), Time.new!(start_h, 0, 0))

    start =
      if NaiveDateTime.compare(now, today_start) == :lt,
        do: NaiveDateTime.add(today_start, -86_400),
        else: today_start

    AskDrive.Clock.local_to_utc(start)
  end

  # --- Internal Helpers ---

  defp schedule_clock_tick do
    Process.send_after(self(), :clock_tick, 60_000)
  end

  def calculate_current_mode(now \\ AskDrive.Clock.local_now()) do
    # Local wall-clock hour: batch hours are office hours, not UTC (see AskDrive.Clock)
    hour = now.hour
    # The nightly window is platform-wide (spec 6.11)
    setting = Settings.platform_setting()

    # Same defaults as the settings schema (00:00-07:00)
    batch_start = (setting && setting.batch_start_hour) || 0
    batch_end = (setting && setting.batch_end_hour) || 7

    cond do
      # Night batch window (e.g. 00:00 to 07:00)
      in_hour_range?(hour, batch_start, batch_end) ->
        :night_batch

      # Daytime business hours (e.g. 07:00 to 19:00)
      in_hour_range?(hour, 7, 19) ->
        :daytime

      # Standby window (e.g. 19:00 to 00:00)
      true ->
        :standby
    end
  end

  defp in_hour_range?(hour, start_h, end_h) do
    if start_h <= end_h do
      hour >= start_h and hour < end_h
    else
      # Spans midnight (e.g. 21 to 7)
      hour >= start_h or hour < end_h
    end
  end

  # Every change of mode goes through here. The mode is published for readers first, so
  # `current_mode/0` and `check_generation_allowed/0` (every admin screen's refresh, every
  # generation) never wait on this server, which may be busy loading or unloading a model
  # for a while.
  defp apply_mode_transition(old_mode, new_mode) do
    :persistent_term.put(@mode_key, new_mode)
    do_mode_transition(old_mode, new_mode)
  end

  # every desk's models, not only the first desk's: each desk may use its own (spec 6.11)
  defp desk_settings do
    AskDrive.Apps.each(fn _app -> Settings.get_setting() end)
    |> Enum.map(fn {_app, setting} -> setting end)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(&{&1.batch_model, &1.embed_model, &1.ollama_host})
  rescue
    _ -> List.wrap(Settings.get_setting())
  end

  defp do_mode_transition(_old_mode, :daytime) do
    Enum.each(desk_settings(), &enter_daytime/1)
    :ok
  end

  defp do_mode_transition(_old_mode, :standby) do
    Enum.each(desk_settings(), &enter_standby/1)
    :ok
  end

  defp do_mode_transition(_old_mode, :night_batch) do
    # Handled phase-by-phase in AskDrive.Batch.Scheduler
    :ok
  end

  defp enter_daytime(setting) do
    if setting do
      # 1. Unload generation model to guarantee RAM headroom (R-103). A no-op for remote
      #    providers, which hold no local memory (R-106).
      LLM.unload_model(setting.batch_model, setting: setting)

      # 2. Pre-warm and keep the embedding model resident so the first question of the day
      #    does not pay the load time (R-104). Also a no-op for remote providers (R-107).
      # in the desk's context: its usage is logged in its own database
      Task.start(
        AskDrive.Apps.bind(fn ->
          try do
            LLM.prewarm_embedding(setting.embed_model, setting: setting)
          rescue
            _ -> :ok
          end
        end)
      )
    end

    :ok
  end

  defp enter_standby(setting) do
    if setting do
      # Unload both generation and embedding models
      LLM.unload_model(setting.batch_model, setting: setting)

      LLM.unload_model(setting.embed_model,
        setting: setting,
        provider: LLM.embedding_provider(setting)
      )
    end

    :ok
  end
end

defmodule AskDrive.HealthCheck do
  @moduledoc """
  GenServer that performs system startup health checks:
  - SQLite sqlite-vec extension
  - Reachability of the configured generation and embedding providers
  - External CLI tools (pdftotext, pandoc)
  """
  use GenServer
  use Gettext, backend: AskDriveWeb.Gettext
  require Logger

  alias AskDrive.LLM
  alias AskDrive.LLM.HTTP

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @table :ask_drive_health_check
  @default_ttl_ms 20_000

  @doc """
  Runs health checks and returns a summary map.

  Called on every chat screen's mount and every admin screen's 5-second refresh, so with
  several desks and people at once it mustn't make them wait on each other: the checks run
  in the caller's process (not queued in this server), and a recent result for the same desk
  and language is reused. Once it is older than the cache time it is still returned at once
  while a fresh one is made in the background; only the very first call waits for the probes.
  """
  def check do
    app = AskDrive.Apps.current()
    locale = Gettext.get_locale(AskDriveWeb.Gettext)
    # the desk's settings as of their last change: saving them (another provider, a new API
    # key) shows its health at once instead of the cached one
    key = {app && app.slug, locale, settings_version()}
    now = System.monotonic_time(:millisecond)

    case cached(key) do
      {at, results} ->
        if now - at > ttl_ms(), do: GenServer.cast(__MODULE__, {:refresh, key, app, locale})
        results

      nil ->
        results = run_checks(app, locale)
        store(key, results)
        results
    end
  catch
    :exit, _reason -> unavailable_results()
  end

  defp settings_version do
    case load_setting() do
      %{updated_at: at} -> at
      _ -> nil
    end
  end

  defp ttl_ms, do: Application.get_env(:ask_drive, :health_check_ttl_ms, @default_ttl_ms)

  defp cached(key) do
    if ttl_ms() > 0 do
      case :ets.lookup(@table, key) do
        [{^key, at, results}] -> {at, results}
        [] -> nil
      end
    end
  rescue
    # the table isn't there (this server isn't running)
    ArgumentError -> nil
  end

  defp store({slug, locale, _version} = key, results) do
    # a result made for settings since changed is never asked for again
    :ets.match_delete(@table, {{slug, locale, :_}, :_, :_})
    :ets.insert(@table, {key, System.monotonic_time(:millisecond), results})
  rescue
    ArgumentError -> :ok
  end

  defp run_checks(app, locale) do
    Gettext.with_locale(AskDriveWeb.Gettext, locale, fn ->
      if app, do: AskDrive.Apps.with_app(app, &perform_checks/0), else: perform_checks()
    end)
  end

  defp unavailable_results do
    timeout = gettext("The health check timed out")

    %{
      sqlite_vec: {:error, timeout},
      llm_generation: {:error, timeout},
      llm_embedding: {:error, timeout},
      generation_provider: "ollama",
      embedding_provider: "ollama",
      pdftotext: {:error, "unknown"},
      pandoc: {:error, "unknown"}
    }
  end

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    # Run initial check asynchronously after boot
    send(self(), :run_startup_check)
    {:ok, %{status: :initializing, results: %{}, refreshing: MapSet.new()}}
  end

  @impl true
  def handle_info(:run_startup_check, state) do
    abort_interrupted_batches()
    # first-access setup: print the setup code if it's still needed (spec 6.12)
    AskDrive.Setup.prepare()
    results = perform_checks()
    log_results(results)
    {:noreply, %{state | status: :ready, results: results}}
  end

  def handle_info({:refreshed, key}, state),
    do: {:noreply, %{state | refreshing: MapSet.delete(state.refreshing, key)}}

  # one background refresh per desk and language at a time, each in its own process so a
  # desk whose provider is slow to answer doesn't hold up the others
  @impl true
  def handle_cast({:refresh, key, app, locale}, state) do
    if MapSet.member?(state.refreshing, key) do
      {:noreply, state}
    else
      server = self()

      Task.start(fn ->
        try do
          store(key, run_checks(app, locale))
        after
          send(server, {:refreshed, key})
        end
      end)

      {:noreply, %{state | refreshing: MapSet.put(state.refreshing, key)}}
    end
  end

  defp perform_checks do
    setting = load_setting()

    %{
      sqlite_vec: check_sqlite_vec(),
      llm_generation: check_provider(:generation, setting),
      llm_embedding: check_provider(:embedding, setting),
      generation_provider: LLM.generation_provider(setting),
      embedding_provider: LLM.embedding_provider(setting),
      # an API key not registered yet is a step still to do (F-343), not a failure
      generation_key_missing: missing_key?(:generation, setting),
      embedding_key_missing: missing_key?(:embedding, setting),
      pdftotext: check_cli("pdftotext", ["-v"]),
      pandoc: check_cli("pandoc", ["-v"]),
      # found, not started: LibreOffice takes a while to start just to print its version
      libreoffice: check_libreoffice()
    }
  end

  defp load_setting do
    AskDrive.Settings.get_setting()
  rescue
    _ -> nil
  end

  defp check_sqlite_vec do
    case AskDrive.Repo.query("SELECT vec_version();") do
      {:ok, %{rows: [[version]]}} ->
        {:ok, version}

      error ->
        {:error, inspect(error)}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp missing_key?(role, setting),
    do: setting != nil and LLM.missing_api_key(role, setting) != nil

  defp check_provider(role, setting) do
    if missing_key?(role, setting) do
      {:error,
       gettext("API key not set (register it in the desk's admin screen, under Settings)")}
    else
      check_provider_health(role, setting)
    end
  end

  defp check_provider_health(role, setting) do
    case LLM.health(role, setting) do
      {:ok, info} -> {:ok, info}
      {:error, reason} -> {:error, HTTP.describe(reason)}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp check_libreoffice do
    case AskDrive.Runtime.Tools.libreoffice_path() do
      nil -> {:error, "LibreOffice (soffice) not found in PATH"}
      path -> {:ok, path}
    end
  end

  defp check_cli(cmd, args) do
    case System.find_executable(cmd) do
      nil ->
        {:error, "#{cmd} not found in PATH"}

      path ->
        case System.cmd(path, args, stderr_to_stdout: true) do
          {output, 0} ->
            first_line = output |> String.split("\n", trim: true) |> List.first() || "available"
            {:ok, first_line}

          {output, _code} ->
            # Some tools return non-zero on -v (like poppler pdftotext exiting with 99 on pdftotext -v)
            first_line = output |> String.split("\n", trim: true) |> List.first() || "available"
            {:ok, first_line}
        end
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp log_results(results) do
    Logger.info("=== AskDrive 起動時ヘルスチェック ===")

    case results.sqlite_vec do
      {:ok, ver} -> Logger.info("  [✓] sqlite-vec: #{ver}")
      {:error, err} -> Logger.warning("  [✗] sqlite-vec: #{err}")
    end

    log_provider(
      "回答生成",
      results.generation_provider,
      results.llm_generation,
      results.generation_key_missing
    )

    log_provider(
      "埋め込み",
      results.embedding_provider,
      results.llm_embedding,
      results.embedding_key_missing
    )

    case results.pdftotext do
      {:ok, ver} -> Logger.info("  [✓] pdftotext: #{ver}")
      {:error, err} -> Logger.warning("  [✗] pdftotext: #{err}")
    end

    case results.pandoc do
      {:ok, ver} -> Logger.info("  [✓] pandoc: #{ver}")
      {:error, err} -> Logger.warning("  [✗] pandoc: #{err}")
    end

    case results.libreoffice do
      {:ok, path} -> Logger.info("  [✓] LibreOffice: #{path}")
      {:error, err} -> Logger.info("  [-] LibreOffice: #{err} (.doc / .xls / .ppt are skipped)")
    end

    # Say which auth mode is live, so "is the flag in .env.prod actually reaching the
    # process?" can be answered from the log instead of by trial and error in a browser.
    if AskDriveWeb.UserAuth.auth_disabled?() do
      Logger.warning("  [!] 認証: 無効 (ASK_DRIVE_DISABLE_AUTH) — /admin を含め誰でも管理者として操作できます")
    else
      Logger.info("  [✓] 認証: 有効 (管理画面はログイン + 本人確認が必要)")
    end
  end

  defp log_provider(role, provider, result, key_missing?) do
    label = "#{role} (#{LLM.label(provider)})"

    case result do
      {:ok, info} -> Logger.info("  [✓] #{label}: #{info}")
      {:error, err} when key_missing? -> Logger.warning("  [!] #{label}: #{err}")
      {:error, err} -> Logger.warning("  [✗] #{label}: #{err}")
    end
  end

  # A batch runs inside the app process, so one still "running" at boot was cut off by a
  # restart (or crash) and will never finish. Say so instead of showing it as running forever.
  defp abort_interrupted_batches do
    import Ecto.Query

    # every app's database: a restart interrupts whichever app's batch was running
    count =
      AskDrive.Apps.each(fn _app ->
        {n, _} =
          AskDrive.Repo.update_all(
            # also one waiting for its turn to generate (F-355): that night is gone
            from(b in AskDrive.Batch.BatchRun, where: b.status in ["running", "waiting"]),
            set: [
              status: "aborted",
              finished_at: DateTime.utc_now() |> DateTime.truncate(:second),
              error: "アプリの再起動によりバッチが中断されました"
            ]
          )

        n
      end)
      |> Enum.map(fn {_app, n} -> n end)
      |> Enum.sum()

    if count > 0, do: Logger.warning("  [!] 中断されたバッチ #{count} 件を aborted に更新しました")
  rescue
    e -> Logger.warning("Could not mark interrupted batches as aborted: #{Exception.message(e)}")
  end
end

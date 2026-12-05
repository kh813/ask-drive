defmodule AskDrive.Updates.Snapshot do
  @moduledoc """
  The copy before an update (spec F-1512): every database (the platform's and each desk's),
  copied with `VACUUM INTO` just before a stable version restarts into another version (a
  newer stable one or an RC), with a manifest — the version to go back to, when, the desks and
  their files, and the migrations' fingerprints (F-1514). It is what "go back" restores
  (F-1513) and what a stable version reached from an RC checks the databases against (F-1515).

  One copy only (`priv/backups/pre_update/`): the next update from a stable version replaces
  it. Going from an RC (to the next RC or to a stable version) keeps it: it is the copy taken
  before the first RC. On a stable version it is kept for 7 days after the update, then
  removed (`expire/1`); on an RC it is kept as long as the RC runs.
  """
  require Logger

  alias AskDrive.{Apps, Backup, Repo}
  alias AskDrive.Updates.Digests

  @manifest "manifest.json"
  # days a copy is kept after the update to a stable version (F-1512)
  @keep_days 7

  @doc "Days the copy is kept on a stable version."
  def keep_days, do: @keep_days

  @doc "Where the copy is kept."
  def dir do
    Application.get_env(:ask_drive, :update_copy_dir) ||
      Path.join(Backup.default_backup_dir(), "pre_update")
  end

  # up to v0.2.26 only an RC took a copy, kept in pre_rc/
  defp legacy_dir do
    if Application.get_env(:ask_drive, :update_copy_dir),
      do: nil,
      else: Path.join(Backup.default_backup_dir(), "pre_rc")
  end

  @doc """
  At boot, before anything reads it: a copy left in `pre_rc/` by v0.2.26 or older (an RC
  taken from it) moves to `dir/0`. Safe to run any number of times; keep it until
  `min_upgrade_from` is past v0.2.26.
  """
  def adopt_legacy do
    legacy = legacy_dir()

    cond do
      is_nil(legacy) or not File.dir?(legacy) ->
        :ok

      File.exists?(dir()) ->
        File.rm_rf(legacy)
        :ok

      true ->
        File.mkdir_p!(Path.dirname(dir()))
        File.rename!(legacy, dir())
        Logger.info("Updates: the pre-RC copy moved to #{dir()}")
        :ok
    end
  rescue
    e -> Logger.error("Updates: could not move the pre-RC copy: #{Exception.message(e)}")
  end

  @doc "The copy's manifest, or nil when there is no (complete) copy."
  def manifest(dir \\ dir()) do
    with {:ok, json} <- File.read(Path.join(dir, @manifest)),
         {:ok, %{"version" => _} = manifest} <- Jason.decode(json) do
      manifest
    else
      _ -> nil
    end
  end

  @doc """
  Takes the copy before updating from stable `version`: `{:ok, manifest}` or
  `{:error, message}` (not enough disk space, or a copy failed — then the update doesn't go
  ahead). The copy left from an earlier update is replaced.
  """
  def take(version, dir \\ dir()) do
    tmp = dir <> ".tmp"
    File.rm_rf!(tmp)
    File.mkdir_p!(tmp)

    with :ok <- check_space(tmp),
         {:ok, platform} <- copy_platform(tmp),
         {:ok, apps} <- copy_apps(tmp) do
      manifest = %{
        "version" => version,
        "taken_at" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601(),
        "platform" => platform,
        "apps" => apps,
        "digests" => Map.new(Digests.files(), fn {v, d} -> {to_string(v), d} end)
      }

      File.write!(Path.join(tmp, @manifest), Jason.encode_to_iodata!(manifest, pretty: true))
      File.rm_rf!(dir)
      File.rename!(tmp, dir)
      if legacy = legacy_dir(), do: File.rm_rf(legacy)
      Logger.info("Updates: copy of v#{version} taken (#{length(apps) + 1} databases)")
      {:ok, manifest}
    else
      {:error, message} ->
        File.rm_rf(tmp)
        {:error, message}
    end
  rescue
    e ->
      File.rm_rf(dir <> ".tmp")
      {:error, "アップデートの前の DB のコピーを取れませんでした（#{Exception.message(e)}）"}
  end

  @doc "Removes the copy."
  def delete(dir \\ dir()) do
    if File.exists?(dir), do: Logger.info("Updates: the copy before the update removed")
    File.rm_rf!(dir)
    :ok
  end

  @doc """
  After the update to a stable version: notes when it came (the #{@keep_days} days are counted
  from then). Once only: a later boot doesn't move it.
  """
  def mark_stable(now \\ DateTime.utc_now(), dir \\ dir()) do
    case manifest(dir) do
      %{"stable_since" => _} ->
        :ok

      %{} = manifest ->
        stamp = now |> DateTime.truncate(:second) |> DateTime.to_iso8601()
        write_manifest(dir, Map.put(manifest, "stable_since", stamp))

      nil ->
        :ok
    end
  end

  @doc """
  Until when `manifest` can be gone back to: #{@keep_days} days after the update to a stable
  version (or after the copy, when that isn't noted), or nil on an RC (kept while it runs).
  """
  def expires_at(manifest, running \\ AskDrive.Updates.current_version()) do
    if AskDrive.Updates.rc?(running) do
      nil
    else
      case DateTime.from_iso8601(manifest["stable_since"] || manifest["taken_at"] || "") do
        {:ok, at, _} -> DateTime.add(at, @keep_days * 86_400)
        _ -> DateTime.utc_now()
      end
    end
  end

  @doc """
  Removes the copy once its #{@keep_days} days are over, and the databases moved aside by
  a "go back" (`quarantine_dir`) after as long. Called every minute by the clock.
  """
  def expire(
        now \\ DateTime.utc_now(),
        dir \\ dir(),
        quarantine_dir \\ nil,
        running \\ AskDrive.Updates.current_version()
      ) do
    with %{} = manifest <- manifest(dir),
         %DateTime{} = until <- expires_at(manifest, running),
         :lt <- DateTime.compare(until, now) do
      Logger.info("Updates: the copy of v#{manifest["version"]} is #{@keep_days} days old")
      delete(dir)
    end

    expire_quarantine(now, quarantine_dir || AskDrive.Updates.DbGuard.quarantine_dir())
    :ok
  rescue
    e -> Logger.error("Updates: could not remove an old copy: #{Exception.message(e)}")
  end

  defp expire_quarantine(now, root) do
    cutoff = DateTime.to_unix(now) - @keep_days * 86_400

    for sub <- Path.wildcard(Path.join(root, "*")),
        {:ok, %{mtime: mtime}} <- [File.stat(sub, time: :posix)],
        mtime < cutoff do
      Logger.info("Updates: removing #{sub} (#{@keep_days} days old)")
      File.rm_rf(sub)
    end
  end

  defp write_manifest(dir, manifest) do
    File.write!(Path.join(dir, @manifest), Jason.encode_to_iodata!(manifest, pretty: true))
  end

  defp copy_platform(tmp) do
    Apps.platform(fn ->
      case Backup.backup_current_db(Path.join(tmp, "platform.db")) do
        {:ok, _} -> {:ok, "platform.db"}
        {:error, reason} -> {:error, "全体の DB をコピーできませんでした（#{inspect(reason)}）"}
      end
    end)
  end

  # the default desk lives in the platform database
  defp copy_apps(tmp) do
    Apps.list()
    |> Enum.reject(&(&1.primary or is_nil(&1.db_path)))
    |> Enum.map(fn app -> {app, Apps.with_app(app, fn -> copy_app(app, tmp) end)} end)
    |> Enum.reduce_while({:ok, []}, fn
      {_app, {:ok, entry}}, {:ok, acc} -> {:cont, {:ok, [entry | acc]}}
      {_app, {:error, _} = error}, _ -> {:halt, error}
    end)
    |> case do
      {:ok, entries} -> {:ok, Enum.reverse(entries)}
      error -> error
    end
  end

  defp copy_app(app, tmp) do
    file = "app_#{app.slug}.db"

    case Backup.backup_current_db(Path.join(tmp, file)) do
      {:ok, _} -> {:ok, %{"slug" => app.slug, "path" => app.db_path, "file" => file}}
      {:error, reason} -> {:error, "窓口 #{app.slug} の DB をコピーできませんでした（#{inspect(reason)}）"}
    end
  end

  # every database and its WAL, with a margin, must fit (spec F-1512)
  defp check_space(tmp) do
    needed = round(Enum.sum(Enum.map(db_paths(), &size/1)) * 1.1)

    case free_bytes(tmp) do
      nil ->
        :ok

      free when free >= needed ->
        :ok

      free ->
        {:error, "空き容量が足りないため、アップデートの前の DB のコピーを取れません（必要 #{mb(needed)} MB、空き #{mb(free)} MB）"}
    end
  end

  defp db_paths do
    platform = Apps.platform(fn -> Repo.config()[:database] end)
    [platform | for(app <- Apps.list(), not app.primary, app.db_path, do: app.db_path)]
  end

  defp size(path) do
    Enum.sum(
      for p <- [path, path <> "-wal"] do
        case File.stat(p) do
          {:ok, %{size: s}} -> s
          _ -> 0
        end
      end
    )
  end

  @doc false
  def free_bytes(dir) do
    case Application.get_env(:ask_drive, :update_free_bytes) do
      fun when is_function(fun, 1) ->
        fun.(dir)

      nil ->
        with {out, 0} <- System.cmd("df", ["-Pk", dir], stderr_to_stdout: true),
             [_header, line | _] <- String.split(out, "\n", trim: true),
             [_fs, _blocks, _used, avail | _] <- String.split(line),
             {kb, _} <- Integer.parse(avail) do
          kb * 1024
        else
          _ -> nil
        end
    end
  rescue
    _ -> nil
  end

  defp mb(bytes), do: div(bytes, 1024 * 1024)
end

defmodule AskDrive.Updates.Snapshot do
  @moduledoc """
  The pre-RC copy (spec F-1512): every database (the platform's and each desk's), copied with
  `VACUUM INTO` just before a stable version restarts into an RC version, with a manifest —
  the stable version to go back to, when, the desks and their files, and the migrations'
  fingerprints (F-1514).

  It lives apart from the daily backups (`priv/backups/pre_rc/`, not removed after 7 days).
  Going from one RC to the next keeps the first copy; it is removed when a stable version
  updates to another stable version (by then the RC is left behind for good).
  """
  require Logger

  alias AskDrive.{Apps, Backup, Repo}
  alias AskDrive.Updates.Digests

  @manifest "manifest.json"

  @doc "Where the copy is kept."
  def dir do
    Application.get_env(:ask_drive, :pre_rc_dir) ||
      Path.join(Backup.default_backup_dir(), "pre_rc")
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
  Takes the copy for going from stable `version` to an RC: `{:ok, manifest}` or
  `{:error, message}` (not enough disk space, or a copy failed — then the RC isn't installed).
  A copy left from an earlier RC is replaced.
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
      Logger.info("Updates: pre-RC copy of v#{version} taken (#{length(apps) + 1} databases)")
      {:ok, manifest}
    else
      {:error, message} ->
        File.rm_rf(tmp)
        {:error, message}
    end
  rescue
    e ->
      File.rm_rf(dir <> ".tmp")
      {:error, "RC 前のコピーを取れませんでした（#{Exception.message(e)}）"}
  end

  @doc "Removes the copy."
  def delete(dir \\ dir()) do
    if File.exists?(dir), do: Logger.info("Updates: pre-RC copy removed")
    File.rm_rf!(dir)
    :ok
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
        {:error, "空き容量が足りないため RC 前のコピーを取れません（必要 #{mb(needed)} MB、空き #{mb(free)} MB）"}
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

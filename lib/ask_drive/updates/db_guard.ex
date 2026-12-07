defmodule AskDrive.Updates.DbGuard do
  @moduledoc """
  Runs at boot, before any repo starts or migrates (spec 12.9), when the server comes back
  from an RC version:

    * **Going back to the version before an update** (F-1513): the server wrote
      `db_restore.json` before restarting into the older version. Every database is swapped for
      the copy taken before the update (`AskDrive.Updates.Snapshot`), and the databases gone
      back from are moved aside for inspection (removed after 7 days).
    * **Moving on to a newer stable version** (F-1515): `update_pending.json` says the update
      came from an RC. Each database is tried on a copy first — the migrations' fingerprints
      (F-1514; a migration only the RC had, or one rewritten since), then this version's
      migrations, the resulting schema against a fresh database's, `PRAGMA integrity_check` and
      `foreign_key_check`. If any database fails, all of them are swapped for the pre-RC copy
      (the platform's and the desks' stay at the same point in time), and the copies are tried
      again. Should that fail too, the databases are left as they are and the result says so
      (stopping the server would leave nothing to look at it from, and launchd would only
      start it again).

  The swap happens while nothing has the files open. What happened is written to
  `db_guard.json`, which `AskDrive.Updates.Server` reports after the boot (F-1506, F-1507) and
  acts on: the security changes made during the RC are applied again (F-1518).
  """
  require Logger

  alias AskDrive.Updates.{Digests, Plan, Snapshot, TempRepo}

  @restore "db_restore.json"
  @result "db_guard.json"

  @doc "The boot step: never fails the boot."
  def run(opts \\ []) do
    Snapshot.adopt_legacy()
    ctx = context(opts)

    cond do
      File.exists?(Path.join(ctx.state_dir, @restore)) ->
        File.rm(Path.join(ctx.state_dir, @restore))
        Logger.warning("Updates: going back to the copy of the databases before the update")
        write_result(ctx, restore(ctx, "rollback"))

      from_rc?(ctx) ->
        write_result(ctx, check(ctx))

      true ->
        :ok
    end
  rescue
    e ->
      Logger.error("Updates: the database check at boot failed: #{Exception.message(e)}")

      write_result(context(opts), %{
        "kind" => "error",
        "ok" => false,
        "problems" => [Exception.message(e)]
      })
  end

  @doc "Asks the next boot to swap the databases for the pre-RC copy (F-1513)."
  def request_restore(by, state_dir \\ state_dir()) do
    File.mkdir_p!(state_dir)

    File.write!(
      Path.join(state_dir, @restore),
      Jason.encode!(%{"by" => by, "at" => DateTime.utc_now() |> DateTime.to_iso8601()})
    )
  end

  @doc "Cancels `request_restore/2` (the update didn't go ahead)."
  def cancel_restore(state_dir \\ state_dir()), do: File.rm(Path.join(state_dir, @restore))

  @doc "What the last boot's check did (and forgets it), or nil."
  def take_result(state_dir \\ state_dir()) do
    path = Path.join(state_dir, @result)

    with {:ok, json} <- File.read(path),
         {:ok, result} <- Jason.decode(json) do
      File.rm(path)
      result
    else
      _ -> nil
    end
  end

  defp state_dir, do: Path.dirname(AskDrive.Updates.Server.marker_path())

  defp context(opts) do
    %{
      state_dir: opts[:state_dir] || state_dir(),
      platform: opts[:platform] || Application.get_env(:ask_drive, AskDrive.Repo)[:database],
      snapshot_dir: opts[:snapshot_dir] || Snapshot.dir(),
      quarantine_dir: opts[:quarantine_dir] || quarantine_dir(),
      running: opts[:running] || AskDrive.version()
    }
  end

  @doc "Where the databases gone back from are moved aside."
  def quarantine_dir, do: Path.join(AskDrive.Backup.default_backup_dir(), "rc_quarantine")

  # the update that restarted this server came from an RC, and this is a newer stable version
  defp from_rc?(ctx) do
    with {:ok, json} <- File.read(Path.join(ctx.state_dir, "update_pending.json")),
         {:ok, %{"from" => from}} when is_binary(from) <- Jason.decode(json) do
      rc?(from) and not rc?(ctx.running) and Plan.compare(ctx.running, from) == :gt
    else
      _ -> false
    end
  end

  defp rc?(v), do: match?({:ok, %{pre: [_ | _]}}, Version.parse(v))

  # --- Moving on from an RC (F-1515) ---------------------------------------------------------

  @doc false
  def check(ctx) do
    case verify(ctx) do
      [] ->
        Logger.info("Updates: the databases from the RC match this version")
        %{"kind" => "checked", "ok" => true, "restored" => false}

      problems ->
        Logger.warning("Updates: the databases from the RC don't match: #{inspect(problems)}")
        result = restore(ctx, "mismatch")

        if result["restored"] do
          case verify(ctx) do
            [] ->
              Map.put(result, "problems", problems)

            again ->
              Logger.error("Updates: the pre-RC copy doesn't match either: #{inspect(again)}")
              Map.merge(result, %{"ok" => false, "problems" => problems ++ again})
          end
        else
          Map.merge(result, %{"ok" => false, "problems" => problems ++ (result["problems"] || [])})
        end
    end
  end

  @doc false
  # every database, tried on a copy: [] when all match this version
  def verify(ctx) do
    tmp = Path.join(System.tmp_dir!(), "askdrive_dbguard_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)

    try do
      fresh = Path.join(tmp, "fresh.db")

      expected =
        TempRepo.with_repo(fresh, fn ->
          TempRepo.migrate()
          TempRepo.schema()
        end)

      ctx
      |> databases()
      |> Enum.with_index()
      |> Enum.flat_map(fn {{label, path}, i} ->
        copy = Path.join(tmp, "#{i}.db")
        TempRepo.with_repo(path, fn -> TempRepo.vacuum_into(copy) end, journal: :wal)

        TempRepo.with_repo(copy, fn -> verify_copy(expected) end)
        |> Enum.map(&"#{label}: #{&1}")
      end)
    after
      File.rm_rf(tmp)
    end
  end

  defp verify_copy(expected) do
    case Digests.mismatches() do
      [] ->
        TempRepo.migrate()

        schema = if TempRepo.schema() == expected, do: [], else: ["スキーマが一致しません"]

        integrity =
          case AskDrive.Repo.query!("PRAGMA integrity_check").rows do
            [["ok"]] ->
              []

            rows ->
              ["integrity_check: #{rows |> List.flatten() |> Enum.take(3) |> Enum.join("; ")}"]
          end

        fk =
          case AskDrive.Repo.query!("PRAGMA foreign_key_check").rows do
            [] -> []
            rows -> ["foreign_key_check: #{length(rows)} 件"]
          end

        schema ++ integrity ++ fk

      mismatches ->
        Enum.map(mismatches, fn
          {:unknown, v} -> "このバージョンにないマイグレーション #{v} が当たっています（RC 版だけのもの）"
          {:changed, v} -> "マイグレーション #{v} の内容が、当てたあとに書き換えられています"
        end)
    end
  end

  # [{label, path}]: the platform database and each desk's, as the platform database lists them
  defp databases(ctx) do
    desks =
      TempRepo.with_repo(
        ctx.platform,
        fn ->
          AskDrive.Repo.query!(
            ~s(SELECT slug, db_path FROM apps WHERE "primary" = 0 AND db_path IS NOT NULL ORDER BY slug)
          ).rows
        end,
        journal: :wal
      )

    [{"全体", ctx.platform} | for([slug, path] <- desks, do: {"窓口 #{slug}", path})]
  rescue
    # no apps table: only the platform database
    _ -> [{"全体", ctx.platform}]
  end

  # --- The swap ------------------------------------------------------------------------------

  @staged ".restoring"

  @doc false
  def restore(ctx, kind) do
    case Snapshot.manifest(ctx.snapshot_dir) do
      nil ->
        Logger.error("Updates: no copy to go back to")

        %{
          "kind" => kind,
          "ok" => false,
          "restored" => false,
          "problems" => ["アップデートの前の DB のコピーがないため、DB を戻せませんでした"]
        }

      manifest ->
        copies =
          [{Path.join(ctx.snapshot_dir, manifest["platform"]), ctx.platform}] ++
            for %{"file" => file, "path" => path} <- manifest["apps"] || [],
                do: {Path.join(ctx.snapshot_dir, file), path}

        # Every copy is put next to its place first; the databases in use are only moved
        # aside once all of them are there. A copy that can't be made (a full disk) then
        # leaves everything as it was, instead of a server starting on missing databases
        # (which it would take for a fresh install).
        case stage(copies) do
          :ok ->
            swap(ctx, kind, manifest, copies)

          {:error, message} ->
            Logger.error("Updates: could not put the copy in place: #{message}")

            %{
              "kind" => kind,
              "ok" => false,
              "restored" => false,
              "problems" => ["DB のコピーを戻せませんでした（#{message}）。DB は変えていません"]
            }
        end
    end
  end

  defp stage(copies) do
    Enum.each(copies, fn {source, dest} ->
      File.mkdir_p!(Path.dirname(dest))
      File.cp!(source, dest <> @staged)
    end)
  rescue
    e ->
      for {_source, dest} <- copies, do: File.rm(dest <> @staged)
      {:error, Exception.message(e)}
  end

  defp swap(ctx, kind, manifest, copies) do
    current = databases(ctx)
    stamp = Calendar.strftime(DateTime.utc_now(), "%Y%m%d_%H%M%S")
    quarantine = Path.join(ctx.quarantine_dir, stamp)
    File.mkdir_p!(quarantine)

    for {label, path} <- current do
      name = if label == "全体", do: "platform.db", else: "app_#{desk_slug(label)}.db"
      move_db(path, Path.join(quarantine, name))
    end

    # renames in the same folder: they don't need room on the disk
    for {_source, dest} <- copies, do: put_staged(dest)

    swapped(kind, manifest, current, quarantine)
  end

  defp swapped(kind, manifest, current, quarantine) do
    kept = MapSet.new(manifest["apps"] || [], & &1["slug"])

    dropped =
      for {label, _} <- current,
          label != "全体",
          slug = desk_slug(label),
          not MapSet.member?(kept, slug),
          do: slug

    Logger.warning(
      "Updates: databases swapped for the copy of v#{manifest["version"]} (#{manifest["taken_at"]}); the ones gone back from are in #{quarantine}"
    )

    %{
      "kind" => kind,
      "ok" => true,
      "restored" => true,
      "version" => manifest["version"],
      "taken_at" => manifest["taken_at"],
      "quarantine" => quarantine,
      "dropped_apps" => dropped
    }
  end

  defp desk_slug("窓口 " <> slug), do: slug

  defp move_db(path, dest) do
    for suffix <- ["", "-wal", "-shm"], File.exists?(path <> suffix) do
      case File.rename(path <> suffix, dest <> suffix) do
        :ok ->
          :ok

        {:error, _} ->
          File.cp!(path <> suffix, dest <> suffix)
          File.rm!(path <> suffix)
      end
    end
  end

  defp put_staged(dest) do
    for suffix <- ["-wal", "-shm"], do: File.rm(dest <> suffix)
    File.rename!(dest <> @staged, dest)
  end

  defp write_result(ctx, result) do
    File.mkdir_p!(ctx.state_dir)
    File.write!(Path.join(ctx.state_dir, @result), Jason.encode!(result))
    :ok
  end
end

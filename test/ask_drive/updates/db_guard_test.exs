defmodule AskDrive.Updates.DbGuardTest do
  @moduledoc """
  Coming back from an RC (spec F-1512–F-1515), on databases of their own in a temporary
  directory: the fingerprints, the check before the boot and the swap for the pre-RC copy.
  """
  use ExUnit.Case, async: false

  alias AskDrive.Repo
  alias AskDrive.Updates.{DbGuard, Digests, TempRepo}

  setup do
    dir =
      Path.join(System.tmp_dir!(), "askdrive_dbguard_test_#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    platform = Path.join(dir, "data/platform.db")
    desk = Path.join(dir, "data/desk_hr.db")
    File.mkdir_p!(Path.dirname(platform))

    # an installation: the platform database lists one desk with a database of its own
    TempRepo.with_repo(platform, fn ->
      TempRepo.migrate()
      Digests.record()
      add_desk("hr", desk)
      mark("platform", "before the RC")
    end)

    TempRepo.with_repo(desk, fn ->
      TempRepo.migrate()
      Digests.record()
      mark("desk", "before the RC")
    end)

    # the pre-RC copy (as AskDrive.Updates.Snapshot.take/1 leaves it)
    snapshot = Path.join(dir, "pre_rc")
    File.mkdir_p!(snapshot)
    File.cp!(platform, Path.join(snapshot, "platform.db"))
    File.cp!(desk, Path.join(snapshot, "app_hr.db"))

    File.write!(
      Path.join(snapshot, "manifest.json"),
      Jason.encode!(%{
        "version" => "1.0.0",
        "taken_at" => "2026-12-01T01:32:00Z",
        "platform" => "platform.db",
        "apps" => [%{"slug" => "hr", "path" => desk, "file" => "app_hr.db"}]
      })
    )

    # then the RC changed things
    TempRepo.with_repo(platform, fn -> mark("platform", "during the RC") end)
    TempRepo.with_repo(desk, fn -> mark("desk", "during the RC") end)

    opts = [
      state_dir: Path.join(dir, "log"),
      platform: platform,
      snapshot_dir: snapshot,
      quarantine_dir: Path.join(dir, "quarantine"),
      running: "1.1.0"
    ]

    %{dir: dir, platform: platform, desk: desk, opts: opts}
  end

  defp add_desk(slug, path) do
    now = "2026-12-01T00:00:00"

    Repo.query!(
      ~s{INSERT INTO apps (slug, name, db_path, "primary", position, inserted_at, updated_at) VALUES (?, ?, ?, 0, 1, ?, ?)},
      [slug, slug, path, now, now]
    )
  end

  # a value to tell which point in time a database is at
  defp mark(_db, value) do
    Repo.query!("DELETE FROM settings")

    Repo.query!(
      "INSERT INTO settings (maintenance_message, inserted_at, updated_at) VALUES (?, datetime(), datetime())",
      [value]
    )
  end

  defp marked(path) do
    TempRepo.with_repo(
      path,
      fn -> Repo.query!("SELECT maintenance_message FROM settings").rows end,
      journal: :wal
    )
  end

  defp came_from(opts, from) do
    File.mkdir_p!(opts[:state_dir])

    File.write!(
      Path.join(opts[:state_dir], "update_pending.json"),
      Jason.encode!(%{"from" => from})
    )
  end

  test "fingerprints: recorded once; an RC's own migration or a rewritten one shows", %{
    platform: platform
  } do
    TempRepo.with_repo(platform, fn ->
      assert Digests.mismatches() == []

      [[v]] = Repo.query!("SELECT max(version) FROM schema_migrations").rows
      Repo.query!("UPDATE schema_migration_digests SET digest = 'x' WHERE version = ?", [v])

      Repo.query!(
        "INSERT INTO schema_migrations (version, inserted_at) VALUES (99999999999999, datetime())"
      )

      assert Digests.mismatches() == [{:changed, v}, {:unknown, 99_999_999_999_999}]

      # recording again leaves what was recorded
      Digests.record()

      assert [["x"]] =
               Repo.query!("SELECT digest FROM schema_migration_digests WHERE version = ?", [v]).rows
    end)
  end

  test "an older database without fingerprints gets this version's files' (decided 2026-12-04)",
       %{platform: platform} do
    TempRepo.with_repo(platform, fn ->
      Repo.query!("DELETE FROM schema_migration_digests")
      Digests.record()
      [[n]] = Repo.query!("SELECT count(*) FROM schema_migration_digests").rows
      [[m]] = Repo.query!("SELECT count(*) FROM schema_migrations").rows
      assert n == m
    end)
  end

  test "RC → newer stable, databases that match: kept as they are (F-1515)",
       %{opts: opts} = ctx do
    came_from(opts, "1.1.0-rc.2")
    assert :ok = DbGuard.run(opts)

    assert %{"kind" => "checked", "ok" => true, "restored" => false} =
             DbGuard.take_result(opts[:state_dir])

    assert marked(ctx.platform) == [["during the RC"]]
    assert marked(ctx.desk) == [["during the RC"]]
  end

  test "RC → newer stable, a migration only the RC had: every database goes back (F-1515)",
       %{opts: opts} = ctx do
    TempRepo.with_repo(ctx.desk, fn ->
      Repo.query!(
        "INSERT INTO schema_migrations (version, inserted_at) VALUES (99999999999999, datetime())"
      )
    end)

    came_from(opts, "1.1.0-rc.2")
    assert :ok = DbGuard.run(opts)

    result = DbGuard.take_result(opts[:state_dir])

    assert %{"kind" => "mismatch", "ok" => true, "restored" => true, "version" => "1.0.0"} =
             result

    assert Enum.any?(result["problems"], &(&1 =~ "窓口 hr" and &1 =~ "99999999999999"))

    # the platform's too: both at the same point in time
    assert marked(ctx.platform) == [["before the RC"]]
    assert marked(ctx.desk) == [["before the RC"]]
    # the RC's databases are kept aside
    assert File.exists?(Path.join(result["quarantine"], "platform.db"))
    assert File.exists?(Path.join(result["quarantine"], "app_hr.db"))
  end

  test "back to the older stable version: always the copy; a desk created during the RC is set aside (F-1513)",
       %{opts: opts} = ctx do
    created = Path.join(Path.dirname(ctx.platform), "desk_new.db")
    TempRepo.with_repo(created, fn -> TempRepo.migrate() end)
    TempRepo.with_repo(ctx.platform, fn -> add_desk("new", created) end)

    DbGuard.request_restore("admin@example.com", opts[:state_dir])
    assert :ok = DbGuard.run(Keyword.put(opts, :running, "1.0.0"))

    result = DbGuard.take_result(opts[:state_dir])
    assert %{"kind" => "rollback", "restored" => true, "dropped_apps" => ["new"]} = result
    assert marked(ctx.platform) == [["before the RC"]]
    assert marked(ctx.desk) == [["before the RC"]]
    refute File.exists?(created)
    assert File.exists?(Path.join(result["quarantine"], "app_new.db"))
    # asked once only
    refute File.exists?(Path.join(opts[:state_dir], "db_restore.json"))
  end

  test "nothing to do: no RC behind, or an update between stable versions", %{opts: opts} = ctx do
    assert :ok = DbGuard.run(opts)
    assert DbGuard.take_result(opts[:state_dir]) == nil

    came_from(opts, "1.0.0")
    assert :ok = DbGuard.run(opts)
    assert DbGuard.take_result(opts[:state_dir]) == nil
    assert marked(ctx.platform) == [["during the RC"]]
  end

  test "no pre-RC copy: the databases stay and the result says so", %{opts: opts} = ctx do
    File.rm_rf!(opts[:snapshot_dir])
    DbGuard.request_restore("admin@example.com", opts[:state_dir])
    assert :ok = DbGuard.run(Keyword.put(opts, :running, "1.0.0"))

    assert %{"ok" => false, "restored" => false, "problems" => [_]} =
             DbGuard.take_result(opts[:state_dir])

    assert marked(ctx.platform) == [["during the RC"]]
  end

  test "a copy that can't be put in place (a full disk) leaves every database as it was",
       %{opts: opts} = ctx do
    # the desk's copy is missing: copying it fails after the platform's was made
    File.rm!(Path.join(opts[:snapshot_dir], "app_hr.db"))
    DbGuard.request_restore("admin@example.com", opts[:state_dir])
    assert :ok = DbGuard.run(Keyword.put(opts, :running, "1.0.0"))

    assert %{"ok" => false, "restored" => false, "problems" => [_]} =
             DbGuard.take_result(opts[:state_dir])

    assert marked(ctx.platform) == [["during the RC"]]
    assert marked(ctx.desk) == [["during the RC"]]
    refute File.exists?(ctx.platform <> ".restoring")
  end
end

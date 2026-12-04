defmodule AskDrive.UpgradePathTest do
  @moduledoc """
  The upgrade test of spec 12.10: the database of each earlier release kept in
  `test/fixtures/upgrade/` (an installation's, `mix ask_drive.upgrade_fixture vX.Y.Z`) takes
  the current migrations and ends up like a fresh database — the previous stable version's
  and the lowest version that can be updated from (`min_upgrade_from`).
  """
  use ExUnit.Case, async: false

  alias Mix.Tasks.AskDrive.UpgradeFixture
  alias AskDrive.Repo

  @fixtures Path.wildcard(Path.expand("../fixtures/upgrade/*.db", __DIR__))

  setup do
    dir = Path.join(System.tmp_dir!(), "askdrive_upgrade_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  test "there is a database of the previous release to upgrade" do
    assert length(fixtures()) >= 1
  end

  for fixture <- @fixtures do
    @fixture fixture
    test "#{Path.basename(fixture, ".db")}'s database upgrades like a fresh one", %{dir: dir} do
      old = Path.join(dir, "old.db")
      File.cp!(@fixture, old)
      fresh = Path.join(dir, "fresh.db")

      upgraded = UpgradeFixture.with_repo(old, &migrate_and_snapshot/0)
      new = UpgradeFixture.with_repo(fresh, &migrate_and_snapshot/0)

      assert upgraded.versions == new.versions
      assert upgraded.schema == new.schema
      # and it is usable: the settings row an installation starts with can be written
      assert upgraded.settings_writable
    end
  end

  defp fixtures, do: Path.wildcard(Path.expand("../fixtures/upgrade/*.db", __DIR__))

  defp migrate_and_snapshot do
    UpgradeFixture.migrate()

    %{rows: schema} =
      Repo.query!(
        "SELECT type, name, tbl_name, sql FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY type, name"
      )

    %{rows: versions} = Repo.query!("SELECT version FROM schema_migrations ORDER BY version")
    Repo.query!("INSERT INTO settings (inserted_at, updated_at) VALUES (datetime(), datetime())")
    %{rows: [[n]]} = Repo.query!("SELECT count(*) FROM settings")

    %{schema: schema, versions: versions, settings_writable: n == 1}
  end
end

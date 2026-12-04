defmodule AskDrive.Updates.PrepareTest do
  @moduledoc """
  Just before the restart (spec 12.9): a backup for every update, the pre-RC copy, the swap
  asked of the next boot, the copy removed between stable versions; and what is reported after.
  """
  use AskDrive.DataCase, async: false

  alias AskDrive.Updates.{Server, Snapshot}

  setup do
    dir = Path.join(System.tmp_dir!(), "askdrive_prepare_#{System.unique_integer([:positive])}")
    backups = Path.join(dir, "backups")
    System.put_env("ASK_DRIVE_BACKUP_DIR", backups)
    Application.put_env(:ask_drive, :update_prepare, true)
    Application.put_env(:ask_drive, :pre_rc_dir, Path.join(dir, "pre_rc"))
    File.rm_rf!(Path.dirname(Server.marker_path()))

    on_exit(fn ->
      System.delete_env("ASK_DRIVE_BACKUP_DIR")
      Application.put_env(:ask_drive, :update_prepare, false)

      Application.put_env(
        :ask_drive,
        :pre_rc_dir,
        Path.join(System.tmp_dir!(), "askdrive_test_pre_rc")
      )

      Application.delete_env(:ask_drive, :update_free_bytes)
      File.rm_rf!(Path.dirname(Server.marker_path()))
      File.rm_rf!(dir)
    end)

    %{backups: backups}
  end

  defp restore_asked?,
    do: File.exists?(Path.join(Path.dirname(Server.marker_path()), "db_restore.json"))

  test "stable → RC: a backup and the pre-RC copy; RC → RC keeps the first copy", %{
    backups: backups
  } do
    assert :ok = Server.prepare(:rc, "1.0.0", "admin@example.com")
    assert [_ | _] = Path.wildcard(Path.join(backups, "platform_*.db"))
    assert %{"version" => "1.0.0", "platform" => "platform.db"} = manifest = Snapshot.manifest()
    assert File.exists?(Path.join(Snapshot.dir(), "platform.db"))

    assert :ok = Server.prepare(:rc, "1.1.0-rc.1", "admin@example.com")
    assert Snapshot.manifest() == manifest
  end

  test "not enough disk space: no RC (the update stops)" do
    Application.put_env(:ask_drive, :update_free_bytes, fn _dir -> 0 end)
    assert {:error, message} = Server.prepare(:rc, "1.0.0", "admin@example.com")
    assert message =~ "空き容量"
    assert Snapshot.manifest() == nil
  end

  test "back to a stable version asks the next boot to swap; not without a copy" do
    assert {:error, _} = Server.prepare(:rollback, "1.1.0-rc.1", "admin@example.com")
    refute restore_asked?()

    :ok = Server.prepare(:rc, "1.0.0", "admin@example.com")
    assert :ok = Server.prepare(:rollback, "1.1.0-rc.1", "admin@example.com")
    assert restore_asked?()
  end

  test "RC → stable keeps the copy (checked against at boot); stable → stable removes it" do
    :ok = Server.prepare(:rc, "1.0.0", "admin@example.com")
    assert :ok = Server.prepare(:stable, "1.1.0-rc.1", "admin@example.com")
    assert Snapshot.manifest()

    assert :ok = Server.prepare(:stable, "1.1.0", "admin@example.com")
    assert Snapshot.manifest() == nil
  end

  test "what the result says after the restart (F-1517)" do
    by = %{"by" => "admin@example.com"}

    assert Server.boot_result(
             Map.merge(by, %{"from" => "1.0.0", "to" => "1.1.0-rc.1"}),
             "1.1.0-rc.1"
           ) =~
             "RC 版 v1.1.0-rc.1 にアップデートしました"

    restored = %{"restored" => true, "ok" => true, "taken_at" => "2026-12-01T01:32:00Z"}

    assert Server.boot_result(
             Map.merge(by, %{"kind" => "rollback", "from" => "1.1.0-rc.1", "guard" => restored}),
             "1.0.0"
           ) =~ "安定版 v1.0.0 に戻しました"

    moved =
      Server.boot_result(
        Map.merge(by, %{"from" => "1.1.0-rc.2", "guard" => %{"kind" => "checked", "ok" => true}}),
        "1.1.0"
      )

    assert moved =~ "RC 版 v1.1.0-rc.2 から安定版 v1.1.0 に移りました"
    assert moved =~ "そのまま"

    swapped =
      Server.boot_result(Map.merge(by, %{"from" => "1.1.0-rc.2", "guard" => restored}), "1.1.0")

    assert swapped =~ "RC 版にする前"
  end

  test "going back to a stable version turns RC versions off; moving on keeps them (F-1513)" do
    rollback = %{"kind" => "rollback", "from" => "1.1.0-rc.1"}

    assert Server.rc_off(rollback, "1.0.0") == %{
             update_rc_enabled: false,
             update_rc_version: nil,
             update_rc_blocked: nil
           }

    assert Server.boot_result(Map.put(rollback, "guard", %{"restored" => false}), "1.0.0") =~
             "「RC 版のアップデートを受け取る」はオフにしました"

    # the rollback didn't take: still on the RC
    assert Server.rc_off(rollback, "1.1.0-rc.1") == %{}
    # on to a newer stable version, or another RC
    assert Server.rc_off(%{"from" => "1.1.0-rc.2"}, "1.1.0") == %{}
    assert Server.rc_off(%{"from" => "1.1.0-rc.1"}, "1.1.0-rc.2") == %{}
  end
end

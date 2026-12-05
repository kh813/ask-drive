defmodule AskDrive.Updates.PrepareTest do
  @moduledoc """
  Just before the restart (spec 12.9): the copy before an update from a stable version (one
  only), kept from an RC with a backup beside it, the swap asked of the next boot; its days
  (F-1512); and what is reported after.
  """
  use AskDrive.DataCase, async: false

  alias AskDrive.Updates.{Server, Snapshot}

  setup do
    dir = Path.join(System.tmp_dir!(), "askdrive_prepare_#{System.unique_integer([:positive])}")
    backups = Path.join(dir, "backups")
    System.put_env("ASK_DRIVE_BACKUP_DIR", backups)
    Application.put_env(:ask_drive, :update_prepare, true)
    Application.put_env(:ask_drive, :update_copy_dir, Path.join(dir, "pre_rc"))
    File.rm_rf!(Path.dirname(Server.marker_path()))

    on_exit(fn ->
      System.delete_env("ASK_DRIVE_BACKUP_DIR")
      Application.put_env(:ask_drive, :update_prepare, false)

      Application.put_env(
        :ask_drive,
        :update_copy_dir,
        Path.join(System.tmp_dir!(), "askdrive_test_update_copy")
      )

      Application.delete_env(:ask_drive, :update_free_bytes)
      File.rm_rf!(Path.dirname(Server.marker_path()))
      File.rm_rf!(dir)
    end)

    %{backups: backups}
  end

  defp restore_asked?,
    do: File.exists?(Path.join(Path.dirname(Server.marker_path()), "db_restore.json"))

  test "stable → RC: the copy (no second backup); RC → RC keeps the first copy, with a backup",
       %{backups: backups} do
    assert :ok = Server.prepare(:rc, "1.0.0", "admin@example.com")
    assert Path.wildcard(Path.join(backups, "platform_*.db")) == []
    assert %{"version" => "1.0.0", "platform" => "platform.db"} = manifest = Snapshot.manifest()
    assert File.exists?(Path.join(Snapshot.dir(), "platform.db"))

    assert :ok = Server.prepare(:rc, "1.1.0-rc.1", "admin@example.com")
    assert Snapshot.manifest() == manifest
    assert [_ | _] = Path.wildcard(Path.join(backups, "platform_*.db"))
  end

  test "stable → stable: the copy, replacing the last one (one copy only)" do
    assert :ok = Server.prepare(:stable, "1.0.0", "admin@example.com")
    assert %{"version" => "1.0.0"} = Snapshot.manifest()

    assert :ok = Server.prepare(:stable, "1.1.0", "admin@example.com")
    assert %{"version" => "1.1.0"} = Snapshot.manifest()
    assert File.ls!(Path.dirname(Snapshot.dir())) |> Enum.count(&(&1 =~ "pre_rc")) == 1
  end

  test "its days: 7 after the update to a stable version, none while an RC runs" do
    :ok = Server.prepare(:stable, "1.0.0", "admin@example.com")
    now = ~U[2026-12-10 00:00:00Z]
    :ok = Snapshot.mark_stable(now)
    manifest = Snapshot.manifest()
    assert manifest["stable_since"] == "2026-12-10T00:00:00Z"
    assert Snapshot.expires_at(manifest, "1.1.0") == ~U[2026-12-17 00:00:00Z]
    assert Snapshot.expires_at(manifest, "1.1.0-rc.1") == nil

    # noted once
    :ok = Snapshot.mark_stable(~U[2026-12-12 00:00:00Z])
    assert Snapshot.manifest()["stable_since"] == "2026-12-10T00:00:00Z"

    quarantine = Path.join(System.tmp_dir!(), "askdrive_q_#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(quarantine) end)
    File.mkdir_p!(quarantine)

    :ok = Snapshot.expire(~U[2026-12-16 23:00:00Z], Snapshot.dir(), quarantine, "1.1.0")
    assert Snapshot.manifest()
    :ok = Snapshot.expire(~U[2026-12-17 00:00:01Z], Snapshot.dir(), quarantine, "1.1.0-rc.1")
    assert Snapshot.manifest()
    :ok = Snapshot.expire(~U[2026-12-17 00:00:01Z], Snapshot.dir(), quarantine, "1.1.0")
    assert Snapshot.manifest() == nil

    # what was moved aside goes after as long (dated by the file system: now)
    File.mkdir_p!(Path.join(quarantine, "20261201_000000"))
    :ok = Snapshot.expire(DateTime.utc_now(), Snapshot.dir(), quarantine, "1.1.0")
    assert File.ls!(quarantine) == ["20261201_000000"]

    :ok =
      Snapshot.expire(
        DateTime.add(DateTime.utc_now(), 8 * 86_400),
        Snapshot.dir(),
        quarantine,
        "1.1.0"
      )

    assert File.ls!(quarantine) == []
  end

  test "not enough disk space: no RC (the update stops)" do
    Application.put_env(:ask_drive, :update_free_bytes, fn _dir -> 0 end)
    assert {:error, message} = Server.prepare(:rc, "1.0.0", "admin@example.com")
    assert message =~ "空き容量"
    assert Snapshot.manifest() == nil
  end

  test "a pre-RC copy left by v0.2.26 or older moves to where the copy is kept now", %{
    backups: backups
  } do
    Application.delete_env(:ask_drive, :update_copy_dir)
    legacy = Path.join(backups, "pre_rc")
    File.mkdir_p!(legacy)
    File.write!(Path.join(legacy, "manifest.json"), ~s({"version":"1.0.0"}))

    :ok = Snapshot.adopt_legacy()
    assert Snapshot.dir() == Path.join(backups, "pre_update")
    assert %{"version" => "1.0.0"} = Snapshot.manifest()
    refute File.exists?(legacy)
    # again: nothing to do
    :ok = Snapshot.adopt_legacy()
    assert %{"version" => "1.0.0"} = Snapshot.manifest()
  end

  test "what can be gone back to: an older version, within its days (none on an RC)" do
    :ok = Server.prepare(:stable, "1.0.0", "admin@example.com")
    :ok = Snapshot.mark_stable(~U[2026-12-10 00:00:00Z])
    alias AskDrive.Updates

    assert %{"version" => "1.0.0", "until" => "2026-12-17T00:00:00Z"} =
             Updates.rollback_target(~U[2026-12-16 00:00:00Z], "1.1.0")

    assert Updates.rollback_target(~U[2026-12-18 00:00:00Z], "1.1.0") == nil
    assert %{"until" => nil} = Updates.rollback_target(~U[2026-12-18 00:00:00Z], "1.1.0-rc.1")
    # not to the running version, nor a newer one
    assert Updates.rollback_target(~U[2026-12-16 00:00:00Z], "1.0.0") == nil
  end

  test "going back asks the next boot to swap; not without a copy" do
    assert {:error, _} = Server.prepare(:rollback, "1.1.0-rc.1", "admin@example.com")
    refute restore_asked?()

    :ok = Server.prepare(:rc, "1.0.0", "admin@example.com")
    assert :ok = Server.prepare(:rollback, "1.1.0-rc.1", "admin@example.com")
    assert restore_asked?()
  end

  test "RC → stable keeps the copy before the RC (checked against at boot)" do
    :ok = Server.prepare(:rc, "1.0.0", "admin@example.com")
    assert :ok = Server.prepare(:stable, "1.1.0-rc.1", "admin@example.com")
    assert %{"version" => "1.0.0"} = Snapshot.manifest()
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

    assert swapped =~ "アップデートする前（"

    back =
      Server.boot_result(
        Map.merge(by, %{"kind" => "rollback", "from" => "1.1.0", "guard" => restored}),
        "1.0.0"
      )

    assert back =~ "v1.1.0 から v1.0.0 に戻しました"
    assert back =~ "夜間の自動アップデートでは v1.1.0 に上げません"
    refute back =~ "RC 版"
  end

  test "going back: the version gone back from is skipped at night; from an RC, RC versions are turned off (F-1513)" do
    rollback = %{"kind" => "rollback", "from" => "1.1.0-rc.1"}

    assert Server.after_rollback(rollback, "1.0.0") == %{
             update_rc_enabled: false,
             update_rc_version: nil,
             update_rc_blocked: nil,
             update_skip_version: "1.1.0-rc.1"
           }

    # from a stable version: RC versions left as they are
    assert Server.after_rollback(%{"kind" => "rollback", "from" => "1.1.0"}, "1.0.0") == %{
             update_skip_version: "1.1.0"
           }

    assert Server.boot_result(Map.put(rollback, "guard", %{"restored" => false}), "1.0.0") =~
             "「RC 版のアップデートを受け取る」はオフにしました"

    # the rollback didn't take: still on the RC
    assert Server.after_rollback(rollback, "1.1.0-rc.1") == %{}
    # on to a newer stable version, or another RC
    assert Server.after_rollback(%{"from" => "1.1.0-rc.2"}, "1.1.0") == %{}
    assert Server.after_rollback(%{"from" => "1.1.0-rc.1"}, "1.1.0-rc.2") == %{}
  end
end

defmodule AskDrive.Updates.ReapplyTest do
  @moduledoc """
  After going back to the copy before an update (spec F-1518): security changes made since are
  applied again, the rest listed to redo.
  """
  use AskDrive.DataCase, async: false

  alias AskDrive.{Repo, Settings}
  alias AskDrive.Updates.{Reapply, TempRepo}

  @taken_at "2026-12-01T01:00:00Z"
  @before "2026-11-30T00:00:00"
  @during "2026-12-02T00:00:00"

  setup do
    dir = Path.join(System.tmp_dir!(), "askdrive_reapply_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  defp seed(rc?) do
    Repo.query!(
      "INSERT INTO client_cert_groups (id, name, inserted_at, updated_at) VALUES (1, 'staff', ?, ?)",
      [@before, @before]
    )

    cert = fn serial, label, revoked_at, at ->
      Repo.query!(
        "INSERT INTO client_certs (group_id, serial, label, revoked_at, inserted_at, updated_at) VALUES (1, ?, ?, ?, ?, ?)",
        [serial, label, revoked_at, at, at]
      )
    end

    user = fn email, status, eligible ->
      Repo.query!(
        "INSERT INTO users (email, status, admin_eligible, inserted_at, updated_at) VALUES (?, ?, ?, ?, ?)",
        [email, status, eligible, @before, @before]
      )

      Repo.query!("SELECT id FROM users WHERE email = ?", [email]).rows |> hd() |> hd()
    end

    desk_admin = fn user_id, slug ->
      Repo.query!(
        "INSERT INTO app_admins (user_id, app_slug, inserted_at, updated_at) VALUES (?, ?, ?, ?)",
        [user_id, slug, @before, @before]
      )
    end

    if rc? do
      # during the RC: A revoked, B deleted, C issued; bob disabled, carol's rights taken
      # away, dave deleted
      cert.("A", "laptop A", @during, @before)
      cert.("C", "laptop C", nil, @during)
      user.("alice@example.com", "active", 1)
      user.("bob@example.com", "disabled", 0)
      user.("carol@example.com", "active", 0)

      alice =
        Repo.query!("SELECT id FROM users WHERE email = 'alice@example.com'").rows |> hd() |> hd()

      desk_admin.(alice, "hr")
    else
      cert.("A", "laptop A", nil, @before)
      cert.("B", "laptop B", nil, @before)
      alice = user.("alice@example.com", "active", 1)
      user.("bob@example.com", "active", 0)
      carol = user.("carol@example.com", "active", 1)
      user.("dave@example.com", "active", 0)
      desk_admin.(alice, "hr")
      desk_admin.(carol, "hr")
    end
  end

  test "revocations, disabled people and rights taken away are applied again; the rest listed",
       %{dir: dir} do
    # the restored platform database (the test's) and the RC's, moved aside
    seed(false)
    insert_settings([])

    rc = Path.join(dir, "platform.db")

    TempRepo.with_repo(rc, fn ->
      TempRepo.migrate()
      seed(true)

      # an administrator's change
      insert_settings(allowed_domain: "example.com")
    end)

    report =
      Reapply.run(%{
        "quarantine" => dir,
        "taken_at" => @taken_at,
        "version" => "1.0.0",
        "dropped_apps" => ["new-desk"]
      })

    revoked =
      Repo.query!("SELECT serial FROM client_certs WHERE revoked_at IS NOT NULL ORDER BY serial").rows

    assert revoked == [["A"], ["B"]]

    users =
      Repo.query!("SELECT email, status, admin_eligible FROM users ORDER BY email").rows

    assert users == [
             ["alice@example.com", "active", 1],
             ["bob@example.com", "disabled", 0],
             ["carol@example.com", "active", 0],
             ["dave@example.com", "disabled", 0]
           ]

    admins =
      Repo.query!(
        "SELECT u.email FROM app_admins a JOIN users u ON u.id = a.user_id ORDER BY u.email"
      ).rows

    assert admins == [["alice@example.com"]]

    assert length(report["reapplied"]) == 6
    redo = Enum.join(report["redo"], "\n")
    assert redo =~ "laptop C"
    assert redo =~ "new-desk"
    assert redo =~ "全体の設定"
    assert report["failed"] == []

    # kept for the update tab until checked
    assert Settings.platform_setting!().update_redo =~ "laptop C"
  end

  test "settings the server wrote by itself (update checks) are not a change to redo", %{dir: dir} do
    insert_settings([])

    TempRepo.with_repo(Path.join(dir, "platform.db"), fn ->
      TempRepo.migrate()

      insert_settings(
        update_checked_at: @during,
        update_latest_version: "1.1.0",
        update_last_result: "v1.0.0 から v1.1.0 にアップデートしました"
      )
    end)

    report = Reapply.run(%{"quarantine" => dir, "taken_at" => @taken_at, "version" => "1.0.0"})
    refute Enum.join(report["redo"], "\n") =~ "設定"
  end

  defp insert_settings(values) do
    values = [inserted_at: @before, updated_at: @during] ++ values
    columns = Enum.map_join(values, ", ", fn {k, _} -> to_string(k) end)
    marks = Enum.map_join(values, ", ", fn _ -> "?" end)

    Repo.query!(
      "INSERT INTO settings (#{columns}) VALUES (#{marks})",
      Enum.map(values, fn {_, v} -> v end)
    )
  end

  test "a missing RC database is reported, not raised", %{dir: dir} do
    report = Reapply.run(%{"quarantine" => dir, "taken_at" => @taken_at})
    assert [message] = report["failed"]
    assert message =~ "見つかりません"
  end
end

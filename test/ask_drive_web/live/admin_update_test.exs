defmodule AskDriveWeb.AdminUpdateTest do
  use AskDriveWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias AskDrive.Updates.Server

  setup %{conn: conn} do
    test = self()
    File.rm_rf!(Path.dirname(Server.marker_path()))
    Application.put_env(:ask_drive, :update_build_command, {"/bin/sh", ["-c", "echo building"]})
    Application.put_env(:ask_drive, :update_service_check, fn -> true end)
    Application.put_env(:ask_drive, :update_restart_fun, fn -> send(test, :restarted) end)
    Application.put_env(:ask_drive, :update_halt_ms, 0)

    on_exit(fn ->
      for key <- [
            :update_build_command,
            :update_service_check,
            :update_restart_fun,
            :update_halt_ms
          ],
          do: Application.delete_env(:ask_drive, key)

      File.rm_rf!(Path.dirname(Server.marker_path()))
      :ok = Supervisor.terminate_child(AskDrive.Supervisor, Server)
      {:ok, _} = Supervisor.restart_child(AskDrive.Supervisor, Server)
    end)

    admin = user_fixture(admin_eligible: true)
    %{conn: log_in_admin(conn, admin), admin: admin}
  end

  test "the platform admin's update tab: versions, nightly settings, starting an update (F-1501)",
       %{
         conn: conn,
         admin: admin
       } do
    {:ok, _} =
      AskDrive.Settings.update_setting(AskDrive.Settings.platform_setting!(), %{})

    AskDrive.Updates.save_platform(%{
      update_latest_version: "99.0.0",
      update_next_version: "99.0.0",
      update_route: "99.0.0"
    })

    {:ok, view, _html} = live(conn, "/admin?tab=update")
    assert has_element?(view, "#update-panel")
    assert has_element?(view, "#update-latest", "v99.0.0")
    assert has_element?(view, "#update-available-badge", "v99.0.0")

    # switches apply at once (F-206)
    view |> element("#toggle-update-check") |> render_click()
    view |> element("#toggle-update-auto-apply") |> render_click()

    setting = AskDrive.Settings.platform_setting!()
    refute setting.update_check_enabled
    assert setting.update_auto_apply

    view |> form("#start-update-form", %{"wait" => "boundary"}) |> render_submit()
    assert_receive :restarted, 5_000
    # the progress and the build's output, inside the update card
    assert has_element?(view, "#update-card #update-progress")
    assert has_element?(view, "#update-card #update-log", "building")
    assert AskDrive.Updates.status().by == admin.email
  end

  test "after the restart, the last update's output stays readable on the card", %{conn: conn} do
    log = Path.join(Path.dirname(Server.marker_path()), "update.log")
    File.mkdir_p!(Path.dirname(log))

    File.write!(log, """
    === 2026-12-01 01:00 アップデート開始（前回）===
    old output
    === 2026-12-07 15:00 アップデート開始（admin@example.com）===
    building
    === ビルド完了 ===
    """)

    {:ok, view, _html} = live(conn, "/admin?tab=update")
    assert has_element?(view, "#update-card #update-last-log-output", "building")
    refute has_element?(view, "#update-last-log-output", "old output")
  end

  test "on the latest version (or before any check) 今すぐアップデート can't be pressed", %{conn: conn} do
    AskDrive.Updates.save_platform(%{update_latest_version: nil})
    {:ok, view, _html} = live(conn, "/admin?tab=update")
    assert has_element?(view, "#start-update-btn[disabled]", "今すぐアップデート")
    assert has_element?(view, "#start-update-hint", "今すぐ確認")

    AskDrive.Updates.save_platform(%{update_latest_version: AskDrive.version()})
    {:ok, view, _html} = live(conn, "/admin?tab=update")
    assert has_element?(view, "#start-update-btn[disabled]")
    # the version box says it is the latest; no second note by the button
    assert has_element?(view, "#update-latest", "最新です")
    refute has_element?(view, "#start-update-hint")

    # and the server refuses it too
    view |> form("#start-update-form", %{"wait" => "boundary"}) |> render_submit()
    assert AskDrive.Updates.status().phase == :idle
    refute_received :restarted

    # found by an older version's check (no route kept): check again first
    AskDrive.Updates.save_platform(%{update_latest_version: "99.0.0"})
    {:ok, view, _html} = live(conn, "/admin?tab=update")
    assert has_element?(view, "#start-update-btn[disabled]")
    assert has_element?(view, "#start-update-hint", "今すぐ確認")

    AskDrive.Updates.save_platform(%{update_next_version: "99.0.0", update_route: "99.0.0"})
    {:ok, view, _html} = live(conn, "/admin?tab=update")
    refute has_element?(view, "#start-update-btn[disabled]")
    refute has_element?(view, "#start-update-hint")
    refute has_element?(view, "#update-route")
  end

  test "past a lower bound: the route, and the button updates to the stepping stone (F-1522)",
       %{conn: conn} do
    AskDrive.Updates.save_platform(%{
      update_latest_version: "99.0.0",
      update_next_version: "98.0.0",
      update_route: "98.0.0,99.0.0",
      update_blocked: nil
    })

    {:ok, view, _html} = live(conn, "/admin?tab=update")
    assert has_element?(view, "#update-route", "v98.0.0")
    assert has_element?(view, "#update-route-steps", "v#{AskDrive.version()} → v98.0.0 → v99.0.0")
    assert has_element?(view, "#start-update-btn", "v98.0.0")
    refute has_element?(view, "#start-update-btn[disabled]")

    view |> form("#start-update-form", %{"wait" => "boundary"}) |> render_submit()
    assert_receive :restarted, 5_000
    status = AskDrive.Updates.status()
    assert status.to == "98.0.0"
  end

  test "blocked (no route, unreadable release.json, old Elixir / Erlang): the reason, no button",
       %{conn: conn} do
    AskDrive.Updates.save_platform(%{
      update_latest_version: "99.0.0",
      update_next_version: "99.0.0",
      update_route: "99.0.0",
      update_blocked: "v99.0.0 needs Erlang/OTP 999 or later"
    })

    {:ok, view, _html} = live(conn, "/admin?tab=update")
    assert has_element?(view, "#update-blocked", "OTP 999")
    assert has_element?(view, "#start-update-btn[disabled]")
    refute has_element?(view, "#start-update-hint")

    view |> form("#start-update-form", %{"wait" => "boundary"}) |> render_submit()
    assert AskDrive.Updates.status().phase == :idle
    refute_received :restarted
  end

  describe "RC versions (spec 12.9)" do
    setup do
      dir = AskDrive.Updates.Snapshot.dir()
      on_exit(fn -> File.rm_rf!(dir) end)
      %{pre_rc: dir}
    end

    test "the switch asks first; with it on, the RC found can be updated to (F-1509, F-1511)",
         %{conn: conn} do
      {:ok, view, _html} = live(conn, "/admin?tab=update")
      assert has_element?(view, "#toggle-update-rc")
      refute has_element?(view, "#start-rc-update-btn")
      refute has_element?(view, "#rollback-form")

      view |> element("#toggle-update-rc") |> render_click()
      assert AskDrive.Settings.platform_setting!().update_rc_enabled

      AskDrive.Updates.save_platform(%{update_rc_version: "99.1.0-rc.1", update_rc_blocked: nil})
      {:ok, view, _html} = live(conn, "/admin?tab=update")
      assert has_element?(view, "#update-rc-latest", "v99.1.0-rc.1")
      assert has_element?(view, "#start-rc-update-btn", "v99.1.0-rc.1")

      # running the latest RC already: nothing to show under the switch
      AskDrive.Updates.save_platform(%{update_rc_version: AskDrive.version()})
      {:ok, latest, _html} = live(conn, "/admin?tab=update")
      refute has_element?(latest, "#update-rc-available")
      AskDrive.Updates.save_platform(%{update_rc_version: "99.1.0-rc.1"})

      view |> form("#start-rc-update-form") |> render_submit()
      assert_receive :restarted, 5_000
      assert AskDrive.Updates.status().to == "99.1.0-rc.1"
    end

    test "a blocked RC can't be updated to, and the server refuses it too", %{conn: conn} do
      AskDrive.Updates.save_platform(%{
        update_rc_enabled: true,
        update_rc_version: "99.1.0-rc.1",
        update_rc_blocked: "RC v99.1.0-rc.1 can't be updated to directly"
      })

      {:ok, view, _html} = live(conn, "/admin?tab=update")
      assert has_element?(view, "#update-rc-blocked")
      refute has_element?(view, "#start-rc-update-btn")

      render_submit(view, "start_rc_update", %{"wait" => "boundary"})
      assert AskDrive.Updates.status().phase == :idle
    end

    test "with the copy before an update of an older version: going back to it, for 7 days (F-1512, F-1513)",
         %{conn: conn, pre_rc: dir} do
      File.mkdir_p!(dir)

      manifest = fn days_ago ->
        since = DateTime.add(DateTime.utc_now(), -days_ago * 86_400) |> DateTime.to_iso8601()

        File.write!(
          Path.join(dir, "manifest.json"),
          Jason.encode!(%{
            "version" => "0.0.1",
            "taken_at" => "2026-12-01T01:32:00Z",
            "stable_since" => since
          })
        )
      end

      # its 7 days are over (on an RC build of AskDrive, the copy is kept: no days)
      manifest.(8)
      {:ok, view, _html} = live(conn, "/admin?tab=update")

      if AskDrive.Updates.rc?() do
        assert has_element?(view, "#rollback-form")
        refute has_element?(view, "#rollback-until")
      else
        refute has_element?(view, "#rollback-form")
      end

      manifest.(1)
      {:ok, view, _html} = live(conn, "/admin?tab=update")
      assert has_element?(view, "#start-rollback-btn", "v0.0.1")
      assert has_element?(view, "#rollback-until") == not AskDrive.Updates.rc?()

      view |> form("#rollback-form") |> render_submit()
      assert_receive :restarted, 5_000
      assert AskDrive.Updates.status().to == "0.0.1"
    end

    test "gone back from a version: the nightly update leaves it, “Update now” still can (F-1513)",
         %{conn: conn} do
      AskDrive.Updates.save_platform(%{
        update_skip_version: "99.0.0",
        update_latest_version: "99.0.0",
        update_next_version: "99.0.0",
        update_blocked: nil
      })

      {:ok, view, _html} = live(conn, "/admin?tab=update")
      assert has_element?(view, "#update-skip-note", "v99.0.0")
      assert has_element?(view, "#start-update-btn:not([disabled])")

      # a newer version: no note
      AskDrive.Updates.save_platform(%{
        update_latest_version: "99.0.1",
        update_next_version: "99.0.1"
      })

      {:ok, view, _html} = live(conn, "/admin?tab=update")
      refute has_element?(view, "#update-skip-note")
    end

    test "after going back: what was applied again and what to redo, until checked (F-1518)",
         %{conn: conn} do
      AskDrive.Updates.save_platform(%{
        update_redo:
          Jason.encode!(%{
            "taken_at" => "2026-12-01T01:32:00Z",
            "reapplied" => ["証明書「laptop A」を失効させ直しました"],
            "redo" => ["RC 版の間に発行した証明書「laptop C」は使えなくなりました。再発行してください"],
            "failed" => []
          })
      })

      {:ok, view, _html} = live(conn, "/admin?tab=update")
      assert has_element?(view, "#update-redo-reapplied", "laptop A")
      assert has_element?(view, "#update-redo-list", "laptop C")

      view |> element("#ack-update-redo-btn") |> render_click()
      refute has_element?(view, "#update-redo")
      assert AskDrive.Settings.platform_setting!().update_redo == nil
    end
  end

  test "Google Chat notices: save the webhook, send a test, delete it (F-1507)", %{conn: conn} do
    test = self()

    Application.put_env(:ask_drive, :notify_req_options,
      plug: fn conn ->
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test, {:google_chat, Jason.decode!(body)})
        Req.Test.json(conn, %{})
      end
    )

    on_exit(fn -> Application.delete_env(:ask_drive, :notify_req_options) end)

    {:ok, view, _html} = live(conn, "/admin?tab=update")
    assert has_element?(view, "#update-notify")
    refute has_element?(view, "#test-google-chat-btn")

    view
    |> form("#notify-settings-form", %{
      "setting" => %{"google_chat_webhook_url" => "https://example.com/x"}
    })
    |> render_submit()

    refute AskDrive.Notify.GoogleChat.configured?()

    url = "https://chat.googleapis.com/v1/spaces/AAAA/messages?key=k&token=t"

    view
    |> form("#notify-settings-form", %{"setting" => %{"google_chat_webhook_url" => url}})
    |> render_submit()

    assert AskDrive.Settings.platform_setting!().google_chat_webhook_url == url
    # never shown back
    refute render(view) =~ "token=t"

    view |> element("#test-google-chat-btn") |> render_click()
    assert_received {:google_chat, %{"text" => "✅ AskDrive からのテスト通知です" <> _}}
    assert has_element?(view, "#google-chat-test-result", "送信しました")

    view |> element("#clear-google-chat-btn") |> render_click()
    refute AskDrive.Notify.GoogleChat.configured?()
    refute has_element?(view, "#test-google-chat-btn")
  end

  test "only the platform screen has the update tab, not a desk's", %{conn: conn, admin: admin} do
    {:ok, view, _html} = live(conn, "/admin")
    assert has_element?(view, "#tab-update")

    {:ok, view, _html} = live(log_in_app_admin(conn, admin), "/it-support/admin")
    refute has_element?(view, "#tab-update")
    refute has_element?(view, "#update-available-badge")
  end

  test "every open page is told to show 'updating' before the restart (F-1505)", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/it-support")

    Phoenix.PubSub.broadcast(
      AskDrive.PubSub,
      "system",
      {:system_updating, %{from: "1.0.0", to: "1.1.0"}}
    )

    assert_push_event(view, "askdrive:updating", %{title: _, message: message})
    assert message =~ "v1.1.0"
  end
end

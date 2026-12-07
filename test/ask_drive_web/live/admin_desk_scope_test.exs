defmodule AskDriveWeb.AdminDeskScopeTest do
  @moduledoc """
  A desk admin's screen (`/:app/admin`) takes the desk's own events only (spec 6.11, 9.6):
  what acts on the whole installation is refused there even when pushed by hand over the
  socket, not only hidden.
  """
  use AskDriveWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  alias AskDrive.{Accounts, Apps}

  setup do
    {:ok, _} = Apps.create(%{slug: "hr", name: "人事部窓口"})
    desk_admin = user_fixture(email: "hr_admin@example.com", admin_eligible: false)
    conn = build_conn() |> log_in_user(desk_admin) |> log_in_app_admin(desk_admin, "hr")
    %{conn: conn, desk_admin: desk_admin}
  end

  test "every event a desk's tabs send is one the desk screen takes", %{conn: conn} do
    sent =
      for tab <- ~w(overview questions documents usage metrics settings),
          {:ok, _view, html} = live(conn, "/hr/admin?tab=#{tab}"),
          [_, event] <- Regex.scan(~r/phx-(?:click|submit|change)="([a-z_]+)"/, html),
          uniq: true,
          do: event

    assert sent != []
    assert sent -- AskDriveWeb.AdminLive.desk_events() == []
  end

  test "platform events pushed on a desk's screen change nothing", %{
    conn: conn,
    desk_admin: desk_admin
  } do
    {:ok, view, _html} = live(conn, "/hr/admin")
    other = Apps.get_by_slug!("it-support")

    render_hook(view, "grant_admin_emails", %{"emails" => desk_admin.email})
    refute Accounts.get_user(desk_admin.id).admin_eligible

    render_hook(view, "set_admin_eligible", %{
      "user_id" => to_string(desk_admin.id),
      "on" => "true"
    })

    refute Accounts.get_user(desk_admin.id).admin_eligible

    render_hook(view, "delete_app", %{"id" => to_string(other.id)})
    assert Apps.get_by_slug("it-support")

    html = render_hook(view, "disable_auth", %{})
    assert html =~ "全体の管理画面"
  end

  test "a desk's screen doesn't change another desk's administrators", %{
    conn: conn,
    desk_admin: desk_admin
  } do
    # an administrator of both desks still acts on one desk from its own screen
    {:ok, _} = Accounts.add_app_admin(desk_admin, "it-support")
    {:ok, view, _html} = live(conn, "/hr/admin")

    render_hook(view, "add_app_admins", %{"app_slug" => "it-support", "emails" => "x@example.com"})

    refute Accounts.get_user_by_email("x@example.com")
  end

  test "the first desk's screen doesn't change the platform's settings", %{
    desk_admin: desk_admin
  } do
    # the first desk's settings are the platform's own row
    {:ok, _} = Accounts.add_app_admin(desk_admin, "it-support")
    conn = build_conn() |> log_in_user(desk_admin) |> log_in_app_admin(desk_admin, "it-support")
    before = AskDrive.Settings.platform_setting!()
    {:ok, view, _html} = live(conn, "/it-support/admin?tab=settings")

    render_hook(view, "save_settings", %{
      "setting" => %{
        "allowed_domain" => "evil.example",
        "admin_session_minutes" => "100000",
        "update_rc_enabled" => "true",
        "maintenance_message" => "点検中"
      }
    })

    after_save = AskDrive.Settings.platform_setting!()
    assert after_save.allowed_domain == before.allowed_domain
    assert after_save.admin_session_minutes == before.admin_session_minutes
    assert after_save.update_rc_enabled == before.update_rc_enabled
  end

  test "issuing a certificate for a group that no longer exists doesn't crash" do
    admin = user_fixture(admin_eligible: true)
    {:ok, view, _html} = live(build_conn() |> log_in_admin(admin), "/admin")
    render_hook(view, "issue_client_cert", %{"group_id" => "999999"})
    assert render(view) =~ "このグループはもうありません"
  end

  test "turning an account off closes its open screens (a chat too)" do
    admin = user_fixture(admin_eligible: true)
    other = user_fixture()
    Phoenix.PubSub.subscribe(AskDrive.PubSub, "users_sessions:#{other.id}")

    {:ok, _} = Accounts.update_user_status(admin, other, "disabled")
    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
  end

  test "the platform screen doesn't change the first desk's own data" do
    admin = user_fixture(admin_eligible: true)
    {:ok, view, _html} = live(build_conn() |> log_in_admin(admin), "/admin")
    before = AskDrive.Settings.platform_setting!()

    render_hook(view, "save_settings", %{
      "setting" => %{"embed_model" => "other-model", "maintenance_message" => "x"}
    })

    render_hook(view, "toggle_feature", %{"feature" => "maintenance_mode", "on" => "true"})
    render_hook(view, "trigger_batch", %{})

    after_save = AskDrive.Settings.platform_setting!()
    assert after_save.embed_model == before.embed_model
    assert after_save.maintenance_mode == before.maintenance_mode
    refute AskDrive.Batch.Scheduler.running?()
  end

  describe "an open admin screen keeps checking its rights (N-618)" do
    test "a desk admin taken off the desk is sent away on the next event or tick", %{
      conn: conn,
      desk_admin: desk_admin
    } do
      {:ok, view, _html} = live(conn, "/hr/admin")
      {:ok, _} = Accounts.remove_app_admin(desk_admin, "hr")

      assert {:error, {:redirect, %{to: "/hr/admin/elevate"}}} =
               render_hook(view, "trigger_batch", %{})
    end

    test "a platform admin whose rights were taken away is sent away at the next tick" do
      admin = user_fixture(admin_eligible: true)
      conn = build_conn() |> log_in_admin(admin)
      {:ok, view, _html} = live(conn, "/admin")

      {:ok, _} = admin |> Ecto.Changeset.change(admin_eligible: false) |> AskDrive.Repo.update()
      send(view.pid, :tick)
      assert_redirect(view, "/admin/elevate")
    end

    test "a disabled account's open screen is sent to the login page" do
      admin = user_fixture(admin_eligible: true)
      conn = build_conn() |> log_in_admin(admin)
      {:ok, view, _html} = live(conn, "/admin")

      {:ok, _} = admin |> Ecto.Changeset.change(status: "disabled") |> AskDrive.Repo.update()

      assert {:error, {:redirect, %{to: "/login"}}} =
               render_hook(view, "select_tab", %{"tab" => "users"})
    end
  end
end

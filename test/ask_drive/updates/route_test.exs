defmodule AskDrive.Updates.RouteTest do
  @moduledoc "The lower bound against a GitHub stand-in (spec 12.10, F-1520–F-1524)."
  use AskDrive.DataCase, async: false

  alias AskDrive.{Settings, Updates}
  alias Mix.Tasks.AskDrive.UpgradeCheck

  @current AskDrive.version()

  setup do
    on_exit(fn ->
      for key <- [:update_req_options, :notify_req_options],
          do: Application.delete_env(:ask_drive, key)
    end)
  end

  # releases: version => release.json (nil: an older release without one; :broken: unreadable)
  defp github(releases, test \\ self()) do
    Application.put_env(:ask_drive, :update_req_options,
      plug: fn conn ->
        send(test, {:github, conn.request_path})

        case conn.request_path do
          "/repos/kh813/ask-drive/releases/latest" ->
            latest = releases |> Map.keys() |> Enum.max_by(&Version.parse!/1, Version)
            Req.Test.json(conn, body(latest, releases[latest]))

          "/repos/kh813/ask-drive/releases/tags/v" <> v ->
            if Map.has_key?(releases, v),
              do: Req.Test.json(conn, body(v, releases[v])),
              else: Plug.Conn.send_resp(conn, 404, "{}")

          "/repos/kh813/ask-drive/releases" ->
            Req.Test.json(conn, Enum.map(releases, fn {v, info} -> body(v, info) end))

          "/download/" <> v ->
            case releases[String.trim_trailing(v, "/release.json")] do
              :broken -> Plug.Conn.send_resp(conn, 500, "oops")
              info -> Plug.Conn.send_resp(conn, 200, Jason.encode!(info))
            end
        end
      end
    )
  end

  defp body(v, info) do
    %{
      "tag_name" => "v#{v}",
      "body" => "notes of #{v}",
      "html_url" => "https://github.com/kh813/ask-drive/releases/tag/v#{v}",
      "prerelease" => String.contains?(v, "-"),
      "assets" =>
        if(info,
          do: [
            %{
              "name" => "release.json",
              "browser_download_url" => "https://github.com/download/#{v}/release.json"
            }
          ],
          else: [%{"name" => "ask-drive-v#{v}.zip"}]
        )
    }
  end

  defp info(min, extra \\ %{}),
    do: Map.merge(%{"min_upgrade_from" => min, "elixir" => "~> 1.17", "min_otp" => "27"}, extra)

  test "straight to the latest: no route, no reason to stop" do
    github(%{"99.0.0" => info(@current), "98.0.0" => nil})

    assert {:ok, %{version: "99.0.0", next: "99.0.0", route: ["99.0.0"], blocked: nil}} =
             Updates.check()

    setting = Settings.platform_setting!()
    assert Updates.next_version(setting) == "99.0.0"
    assert Updates.route(setting) == ["99.0.0"]
    assert Updates.blocked(setting) == nil
    # the list of releases is only fetched when a stepping stone is needed
    refute_received {:github, "/repos/kh813/ask-drive/releases"}
  end

  test "an older release without release.json has no lower bound" do
    github(%{"99.0.0" => nil})
    assert {:ok, %{next: "99.0.0", blocked: nil}} = Updates.check()
  end

  test "past a lower bound: the stepping stone first, and the whole route (F-1521)" do
    github(%{
      "99.0.0" => info("98.0.0"),
      "98.0.0" => info("97.0.0"),
      "97.0.0" => nil,
      "97.5.0-rc.1" => nil
    })

    assert {:ok, %{next: "97.0.0", route: ["97.0.0", "98.0.0", "99.0.0"], blocked: nil}} =
             Updates.check()

    setting = Settings.platform_setting!()
    assert setting.update_latest_version == "99.0.0"
    assert Updates.next_version(setting) == "97.0.0"
    assert Updates.available_version(setting) == "99.0.0"
  end

  test "no route, an unreadable release.json, too old an Elixir / Erlang: nothing to update to" do
    github(%{"99.0.0" => info("98.0.0"), "98.0.0" => info("98.0.0")})
    assert {:ok, %{next: nil, blocked: blocked}} = Updates.check()
    assert blocked =~ "v99.0.0"
    setting = Settings.platform_setting!()
    assert Updates.next_version(setting) == nil
    assert Updates.blocked(setting) == blocked

    github(%{"99.0.0" => :broken})
    assert {:error, message} = Updates.check()
    assert message =~ "release.json"
    assert Updates.next_version(Settings.platform_setting!()) == nil

    github(%{"99.0.0" => info(nil, %{"min_otp" => "999"})})
    assert {:ok, %{next: "99.0.0", blocked: blocked}} = Updates.check()
    assert blocked =~ "999"
    assert Updates.next_version(Settings.platform_setting!()) == nil
  end

  test "on the latest version nothing is kept to update to" do
    github(%{@current => info(nil)})
    assert {:ok, %{next: nil, route: [], blocked: nil}} = Updates.check()
    assert Updates.next_version(Settings.platform_setting!()) == nil
  end

  test "./app.sh update's check: straight, the route and its command, unreadable (F-1522)" do
    github(%{"99.0.0" => info("98.0.0"), "98.0.0" => nil})

    assert {:blocked, lines} = UpgradeCheck.check(@current, "v99.0.0")
    text = Enum.join(lines, "\n")
    assert text =~ "v#{@current} → v98.0.0 → v99.0.0"
    assert text =~ "./app.sh update --ver v98.0.0"

    assert {:ok, _} = UpgradeCheck.check(@current, "98.0.0")
    # a rollback or a branch isn't checked
    assert {:ok, _} = UpgradeCheck.check(@current, "0.0.1")
    assert {:ok, _} = UpgradeCheck.check(@current, "main")

    assert {:error, message} = UpgradeCheck.check(@current, "97.0.0")
    assert message =~ "v97.0.0"

    github(%{"99.0.0" => :broken})
    assert {:error, _} = UpgradeCheck.check(@current, "99.0.0")
  end

  describe "every night (F-1524)" do
    setup do
      test = self()
      Application.put_env(:ask_drive, :update_build_command, {"/bin/sh", ["-c", "exit 1"]})

      Application.put_env(:ask_drive, :notify_req_options,
        plug: fn conn ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          send(test, {:google_chat, Jason.decode!(body)["text"]})
          Req.Test.json(conn, %{})
        end
      )

      {:ok, _} =
        Settings.platform_setting!()
        |> Ecto.Changeset.change(%{
          update_auto_apply: true,
          update_checked_at: nil,
          google_chat_webhook_url: "https://chat.googleapis.com/v1/spaces/A/messages?key=k"
        })
        |> AskDrive.PlatformRepo.update()

      on_exit(fn ->
        Application.delete_env(:ask_drive, :update_build_command)
        :ok = Supervisor.terminate_child(AskDrive.Supervisor, AskDrive.Updates.Server)
        {:ok, _} = Supervisor.restart_child(AskDrive.Supervisor, AskDrive.Updates.Server)
      end)

      :ok
    end

    test "one step a night: to the stepping stone, saying how many are left" do
      github(%{"99.0.0" => info("98.0.0"), "98.0.0" => nil})

      Updates.maybe_nightly(~N[2026-10-06 00:30:00])

      status = Updates.status()
      assert status.to == "98.0.0"
      assert_receive {:google_chat, text}, 2_000
      assert text =~ "中継のバージョン"
      assert text =~ "v99.0.0"
      assert text =~ "1 段"
      # the stand-in build fails: wait for that notice too, so nothing is sent once the
      # Google Chat stand-in is gone
      assert_receive {:google_chat, failed}, 5_000
      assert failed =~ "失敗"
    end

    test "blocked: no update, a notice to look into it" do
      github(%{"99.0.0" => info(nil, %{"min_otp" => "999"})})

      Updates.maybe_nightly(~N[2026-10-06 00:30:00])

      assert Updates.status().phase == :idle
      assert_receive {:google_chat, text}, 2_000
      assert text =~ "要確認"
      assert text =~ "999"
    end
  end

  test "the build names the version, also for a Git checkout (spec 12.10)" do
    assert AskDrive.Updates.Server.build_args("0.2.30") ==
             ["update", "--yes", "--build-only", "--ver", "v0.2.30"]
  end
end

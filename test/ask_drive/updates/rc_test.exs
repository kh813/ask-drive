defmodule AskDrive.Updates.RcTest do
  @moduledoc "RC versions as candidates and the routes between versions (spec 12.9)."
  use AskDrive.DataCase, async: false

  alias AskDrive.{Settings, Updates}

  @current AskDrive.version()

  setup do
    on_exit(fn -> Application.delete_env(:ask_drive, :update_req_options) end)
  end

  defp github(releases) do
    Application.put_env(:ask_drive, :update_req_options,
      plug: fn conn ->
        case conn.request_path do
          "/repos/kh813/ask-drive/releases/latest" ->
            latest =
              releases
              |> Map.keys()
              |> Enum.reject(&String.contains?(&1, "-"))
              |> Enum.max_by(&Version.parse!/1, Version)

            Req.Test.json(conn, body(latest, releases[latest]))

          "/repos/kh813/ask-drive/releases" ->
            Req.Test.json(conn, Enum.map(releases, fn {v, info} -> body(v, info) end))

          "/download/" <> v ->
            Plug.Conn.send_resp(
              conn,
              200,
              Jason.encode!(releases[String.trim_trailing(v, "/release.json")])
            )
        end
      end
    )
  end

  defp body(v, info) do
    %{
      "tag_name" => "v#{v}",
      "body" => "notes of #{v}",
      "prerelease" => String.contains?(v, "-"),
      "assets" =>
        if(info,
          do: [
            %{
              "name" => "release.json",
              "browser_download_url" => "https://github.com/download/#{v}/release.json"
            }
          ],
          else: []
        )
    }
  end

  defp rc_on(on? \\ true) do
    {:ok, _} = Settings.update_setting(Settings.platform_setting!(), %{update_rc_enabled: on?})
  end

  test "versions: rc.1 < rc.2 < the release, rc.10 after rc.2" do
    assert Updates.newer?("1.0.0-rc.2", "1.0.0-rc.1")
    assert Updates.newer?("1.0.0", "1.0.0-rc.9")
    assert Updates.newer?("1.0.0-rc.10", "1.0.0-rc.2")
    assert Updates.rc?("v1.0.0-rc.1")
    refute Updates.rc?("1.0.0")
  end

  test "with RC versions taken, the newest RC newer than the latest stable is a candidate" do
    rc_on()
    github(%{"99.0.0" => nil, "99.1.0-rc.1" => nil, "99.1.0-rc.2" => nil, "98.0.0-rc.1" => nil})

    assert {:ok, %{version: "99.0.0", rc: %{version: "99.1.0-rc.2", blocked: nil}}} =
             Updates.check()

    setting = Settings.platform_setting!()
    assert setting.update_rc_version == "99.1.0-rc.2"
    assert Updates.rc_version(setting) == "99.1.0-rc.2"
  end

  test "an RC of a version already released, or RC versions not taken: no candidate" do
    github(%{"99.0.0" => nil, "99.0.0-rc.3" => nil})
    rc_on()
    assert {:ok, %{rc: nil}} = Updates.check()

    rc_on(false)
    github(%{"99.0.0" => nil, "99.1.0-rc.1" => nil})
    assert {:ok, %{rc: nil}} = Updates.check()
    assert Updates.rc_version(Settings.platform_setting!()) == nil
  end

  test "an RC past its lower bound is blocked: update the stable version first" do
    rc_on()
    github(%{"99.0.0" => nil, "99.1.0-rc.1" => %{"min_upgrade_from" => "99.0.0"}})

    assert {:ok, %{rc: %{blocked: blocked}}} = Updates.check()
    assert blocked =~ "99.1.0-rc.1"
    setting = Settings.platform_setting!()
    assert Updates.rc_version(setting) == nil
    assert Updates.rc_blocked(setting) == blocked
  end

  describe "the routes table (F-1516): what tonight's automatic update does" do
    setup do
      %{setting: %{update_auto_apply: true, update_rc_enabled: true}}
    end

    defp found(opts) do
      Map.merge(%{version: "2.0.0", next: nil, route: [], blocked: nil, rc: nil}, Map.new(opts))
    end

    defp rc(v), do: %{version: v, notes: "", url: nil, blocked: nil}

    test "stable → newer stable: yes", %{setting: s} do
      assert {:start, opts} =
               Updates.nightly_action(found(next: "2.0.0", route: ["2.0.0"]), s, "1.0.0")

      assert opts[:to] == "2.0.0"
    end

    test "stable → RC: never, even with RC versions taken", %{setting: s} do
      assert :none = Updates.nightly_action(found(rc: rc("2.1.0-rc.1")), s, "1.0.0")
    end

    test "RC → newer stable: yes, before a newer RC, whatever the RC setting", %{setting: s} do
      f = found(next: "2.0.0", route: ["2.0.0"], rc: rc("2.1.0-rc.1"))
      assert {:start, opts} = Updates.nightly_action(f, s, "2.0.0-rc.1")
      assert opts[:to] == "2.0.0"

      assert {:start, opts} =
               Updates.nightly_action(f, %{s | update_rc_enabled: false}, "2.0.0-rc.1")

      assert opts[:to] == "2.0.0"
    end

    test "RC → newer RC: with RC versions taken and no newer stable", %{setting: s} do
      f = found(version: "1.0.0", rc: rc("2.0.0-rc.2"))
      assert {:start, opts} = Updates.nightly_action(f, s, "2.0.0-rc.1")
      assert opts[:to] == "2.0.0-rc.2"

      assert :none = Updates.nightly_action(f, %{s | update_rc_enabled: false}, "2.0.0-rc.1")
    end

    test "never back to an older stable version; nothing without automatic updates", %{
      setting: s
    } do
      assert :none = Updates.nightly_action(found(version: "1.0.0"), s, "2.0.0-rc.1")

      assert :none =
               Updates.nightly_action(
                 found(next: "2.0.0"),
                 %{s | update_auto_apply: false},
                 "1.0.0"
               )
    end

    test "not again to a version gone back from (F-1513); a newer one, yes", %{setting: s} do
      s = Map.put(s, :update_skip_version, "2.0.0")
      assert :none = Updates.nightly_action(found(next: "2.0.0", route: ["2.0.0"]), s, "1.0.0")
      assert :none = Updates.nightly_action(found(blocked: "Erlang"), s, "1.0.0")

      assert {:start, opts} =
               Updates.nightly_action(
                 found(version: "2.0.1", next: "2.0.1", route: ["2.0.1"]),
                 s,
                 "1.0.0"
               )

      assert opts[:to] == "2.0.1"

      # gone back from an RC: not that RC again, a newer RC yes
      s = %{s | update_skip_version: "2.0.0-rc.2"}

      assert :none =
               Updates.nightly_action(
                 found(version: "1.0.0", rc: rc("2.0.0-rc.2")),
                 s,
                 "2.0.0-rc.1"
               )

      assert {:start, _} =
               Updates.nightly_action(
                 found(version: "1.0.0", rc: rc("2.0.0-rc.3")),
                 s,
                 "2.0.0-rc.1"
               )
    end
  end

  test "the update's kind: to an RC, back to a stable version, on to a stable version" do
    alias AskDrive.Updates.Server
    assert Server.kind("1.0.0", "1.1.0-rc.1") == :rc
    assert Server.kind("1.1.0-rc.1", "1.1.0-rc.2") == :rc
    assert Server.kind("1.1.0-rc.1", "1.0.0") == :rollback
    assert Server.kind("1.1.0-rc.1", "1.1.0") == :stable
    assert Server.kind("1.0.0", "1.1.0") == :stable
    assert @current
  end
end

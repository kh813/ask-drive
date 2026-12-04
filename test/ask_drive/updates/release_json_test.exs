defmodule Mix.Tasks.AskDrive.ReleaseJsonTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.AskDrive.ReleaseJson

  test "release.json: version, kind, lower bound, Elixir and Erlang (F-1519)" do
    assert {:ok, info} =
             ReleaseJson.build("0.2.22", "~> 1.17", %{
               "min_upgrade_from" => nil,
               "min_otp" => "27"
             })

    assert info == %{
             "version" => "0.2.22",
             "channel" => "stable",
             "min_upgrade_from" => nil,
             "elixir" => "~> 1.17",
             "min_otp" => "27"
           }

    assert {:ok, %{"channel" => "rc", "min_upgrade_from" => "0.2.8"}} =
             ReleaseJson.build("0.2.22-rc.1", "~> 1.17", %{"min_upgrade_from" => "0.2.8"})
  end

  test "a wrong release-requirements.json fails the release" do
    assert {:error, _} = ReleaseJson.build("0.2.22", "~> 1.17", %{"min_upgrade_from" => "0.2"})
    assert {:error, _} = ReleaseJson.build("0.2.22", "~> 1.17", %{"min_upgrade_from" => "0.2.22"})
    assert {:error, _} = ReleaseJson.build("0.2.22", "~> 1.17", %{"min_otp" => "OTP-27"})
  end

  test "the repository's release-requirements.json is valid for this version" do
    requirements = File.read!("release-requirements.json") |> Jason.decode!()
    project = Mix.Project.config()
    assert {:ok, _} = ReleaseJson.build(project[:version], project[:elixir], requirements)
  end
end

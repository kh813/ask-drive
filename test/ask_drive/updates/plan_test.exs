defmodule AskDrive.Updates.PlanTest do
  use ExUnit.Case, async: true

  alias AskDrive.Updates.Plan

  defp min(v), do: %{"min_upgrade_from" => v}

  test "the lower bound: at it, above, below, none, and an older release without release.json" do
    assert Plan.direct?("0.2.8", min("0.2.8"))
    assert Plan.direct?("0.2.9", min("0.2.8"))
    refute Plan.direct?("0.2.7", min("0.2.8"))
    refute Plan.direct?("v0.2.7", min("v0.2.8"))
    assert Plan.direct?("0.2.1", min(nil))
    assert Plan.direct?("0.2.1", nil)
    # an RC sorts before its release
    refute Plan.direct?("0.2.8-rc.2", min("0.2.8"))
  end

  test "one step: the target itself" do
    infos = %{"0.2.10" => min("0.2.0")}
    assert {:ok, ["0.2.10"]} = Plan.route("0.2.1", "0.2.10", ["0.2.5"], &infos[&1])
  end

  test "a stepping stone: the newest release reachable straight" do
    infos = %{"0.2.10" => min("0.2.8"), "0.2.9" => min("0.2.8"), "0.2.8" => nil, "0.2.5" => nil}
    versions = ["0.2.5", "0.2.8", "0.2.9", "0.2.10", "0.2.11", "0.2.0"]

    assert {:ok, ["0.2.8", "0.2.10"]} = Plan.route("0.2.1", "0.2.10", versions, &infos[&1])
  end

  test "several steps" do
    infos = %{
      "0.3.0" => min("0.2.9"),
      "0.2.9" => min("0.2.5"),
      "0.2.6" => min("0.2.5"),
      "0.2.5" => nil,
      "0.2.3" => nil
    }

    versions = Map.keys(infos)
    assert {:ok, ["0.2.5", "0.2.9", "0.3.0"]} = Plan.route("0.2.1", "0.3.0", versions, &infos[&1])
  end

  test "no route when nothing in between is reachable" do
    infos = %{"0.3.0" => min("0.2.9"), "0.2.9" => min("0.2.5")}

    assert {:error, :no_route} =
             Plan.route("0.2.1", "0.3.0", ["0.2.9", "0.3.0"], &infos[&1])
  end

  test "release.json is only asked for as needed" do
    test = self()

    info = fn v ->
      send(test, {:asked, v})
      if v == "0.3.0", do: min("0.2.0")
    end

    assert {:ok, ["0.3.0"]} = Plan.route("0.2.1", "0.3.0", ["0.2.5", "0.2.9"], info)
    assert_received {:asked, "0.3.0"}
    refute_received {:asked, _}
  end

  test "what the server lacks to build a release (F-1523)" do
    runtime = %{elixir: "1.17.3", otp: "27"}

    assert Plan.runtime_missing(nil, runtime) == nil
    assert Plan.runtime_missing(%{"elixir" => "~> 1.17", "min_otp" => "27"}, runtime) == nil

    assert Plan.runtime_missing(%{"elixir" => "~> 1.18", "min_otp" => "28"}, runtime) ==
             %{elixir: "~> 1.18", otp: "28"}

    assert Plan.runtime_missing(%{"elixir" => "~> 1.17", "min_otp" => "28"}, runtime) ==
             %{otp: "28"}
  end

  test "versions compare as SemVer, rc.10 after rc.2" do
    assert Plan.compare("0.2.20-rc.10", "0.2.20-rc.2") == :gt
    assert Plan.compare("0.2.20-rc.2", "0.2.20") == :lt
    assert Plan.compare("v0.2.10", "0.2.9") == :gt
  end
end

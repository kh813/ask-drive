defmodule Mix.Tasks.AskDrive.UpgradeCheck do
  @shortdoc "Checks that this version can be updated straight to another (spec F-1520)"

  @moduledoc """
  Run by `./app.sh update` before it downloads a release or checks out a tag (spec 12.10,
  F-1520, F-1522, F-1523), with the code of the running version:

      mix ask_drive.upgrade_check 0.2.30

  Reads the target's `release.json` from GitHub and exits with

    * 0 — it can be updated to straight (also for an older version, or a name that isn't a
      version: a rollback or a branch is not checked);
    * 1 — not straight: prints the route of stepping-stone versions and the command for the
      first one, or what Elixir / Erlang the server lacks;
    * 2 — `release.json` (or the release) couldn't be read: nothing is updated.
  """
  use Mix.Task

  alias AskDrive.Updates

  @impl Mix.Task
  def run([target]) do
    Mix.Task.run("compile")
    Application.load(:ask_drive)
    {:ok, _} = Application.ensure_all_started(:req)

    current = Mix.Project.config()[:version]

    case check(current, target) do
      {:ok, message} ->
        Mix.shell().info(message)

      {:blocked, lines} ->
        shell = Mix.shell()
        Enum.each(lines, &shell.error/1)
        exit({:shutdown, 1})

      {:error, message} ->
        Mix.shell().error(message)
        exit({:shutdown, 2})
    end
  end

  def run(_args), do: Mix.raise("usage: mix ask_drive.upgrade_check X.Y.Z")

  @doc false
  def check(current, target) do
    target = target |> String.trim() |> String.trim_leading("v")

    cond do
      Version.parse(target) == :error ->
        {:ok, "#{target} はバージョン番号ではないため、直接アップデートできるかの確認を省きます。"}

      not Updates.newer?(target, current) ->
        {:ok, "v#{target} は稼働中の v#{current} より新しくないため、直接アップデートできるかの確認を省きます。"}

      true ->
        with {:ok, release} <- Updates.fetch_release(target),
             {:ok, plan} <- Updates.plan(release, current) do
          verdict(current, target, plan)
        end
    end
  end

  defp verdict(current, target, %{route: [target], blocked: nil}),
    do: {:ok, "v#{current} から v#{target} へ直接アップデートできます。"}

  defp verdict(current, target, %{route: route, next: next, blocked: blocked}) do
    route_lines =
      if next && next != target do
        [
          "v#{target} へは v#{current} から直接アップデートできません（理由は v#{target} のリリースノートを参照）。",
          "道筋: " <> Enum.map_join([current | route], " → ", &"v#{&1}"),
          "まず中継のバージョンにアップデートしてください: ./app.sh update --ver v#{next}"
        ]
      else
        []
      end

    {:blocked, route_lines ++ List.wrap(blocked)}
  end
end

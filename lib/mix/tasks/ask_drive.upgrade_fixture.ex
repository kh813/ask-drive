defmodule Mix.Tasks.AskDrive.UpgradeFixture do
  @shortdoc "Writes the database of a released version for the upgrade test (spec 12.10)"

  @moduledoc """
  Writes `test/fixtures/upgrade/vX.Y.Z.db`: an empty database with the migrations of the
  released version `vX.Y.Z` applied, as an installation of that version has it. The upgrade
  test (`test/ask_drive/upgrade_path_test.exs`) migrates every such file with the current
  migrations and checks it ends up like a fresh database (spec 12.10).

      MIX_ENV=test mix ask_drive.upgrade_fixture v0.2.21

  Part of every release (README, release steps): add the previous stable version's file, and
  keep the one of the lowest version that can be updated from (`min_upgrade_from`).

  Released migrations are never edited (AGENTS.md), so the tag's migrations are the current
  ones up to the tag's newest: the task refuses when a migration file of the tag differs from
  the current one.
  """
  use Mix.Task

  alias AskDrive.Repo

  @dir "test/fixtures/upgrade"

  @impl Mix.Task
  def run([tag]) do
    tag = "v" <> String.trim_leading(tag, "v")
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:ecto_sql)

    files =
      case System.cmd("git", ["ls-tree", "--name-only", tag, "priv/repo/migrations/"]) do
        {out, 0} ->
          out
          |> String.split("\n", trim: true)
          |> Enum.filter(&(Path.basename(&1) =~ ~r/^\d+_.*\.exs$/))

        {out, _} ->
          Mix.raise("git ls-tree #{tag}: #{out}")
      end

    if files == [], do: Mix.raise("#{tag} has no migrations")

    case System.cmd("git", ["diff", "--quiet", tag, "--" | files]) do
      {_, 0} ->
        :ok

      _ ->
        Mix.raise(
          "a migration of #{tag} differs from the current file; released migrations must not change"
        )
    end

    last =
      files
      |> Enum.map(&(&1 |> Path.basename() |> String.split("_", parts: 2) |> hd()))
      |> Enum.map(&String.to_integer/1)
      |> Enum.max()

    File.mkdir_p!(@dir)
    path = Path.join(@dir, "#{tag}.db")
    for f <- [path, path <> "-wal", path <> "-shm"], do: File.rm(f)

    with_repo(path, fn -> migrate(to: last) end)
    Mix.shell().info("#{path}: #{length(files)} migrations, up to #{last}")
  end

  def run(_args), do: Mix.raise("usage: MIX_ENV=test mix ask_drive.upgrade_fixture vX.Y.Z")

  @doc """
  Runs `fun` with `AskDrive.Repo` on the database file `path` (its own pool, outside the test
  sandbox; journal in the file itself, so it is one file when closed).
  """
  def with_repo(path, fun) do
    {:ok, pid} =
      Repo.start_link(
        name: nil,
        database: path,
        pool: DBConnection.ConnectionPool,
        pool_size: 1,
        journal_mode: :delete
      )

    previous = Repo.get_dynamic_repo()
    Repo.put_dynamic_repo(pid)

    try do
      fun.()
    after
      Repo.put_dynamic_repo(previous)
      Supervisor.stop(pid)
    end
  end

  @doc "Applies the current migrations (all, or `to:` a version) to the repo of `with_repo/2`."
  def migrate(opts \\ []) do
    run_opts = if opts[:to], do: [to: opts[:to]], else: [all: true]

    Ecto.Migrator.run(
      Repo,
      AskDrive.Apps.Repos.migrations(),
      :up,
      run_opts ++ [dynamic_repo: Repo.get_dynamic_repo(), log: false]
    )
  end
end

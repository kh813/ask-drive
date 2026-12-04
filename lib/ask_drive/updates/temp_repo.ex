defmodule AskDrive.Updates.TempRepo do
  @moduledoc """
  `AskDrive.Repo` on one database file of its own, outside the supervision tree and the test
  sandbox: for the upgrade test (spec 12.10), the pre-boot check of the databases coming back
  from an RC version and the comparison with the database it left (spec 12.9).
  """
  alias AskDrive.Repo

  @doc """
  Runs `fun` with the repo on `path`. `journal: :delete` (default, for a file of its own: one
  file once closed) or `:wal` (an installation's database, left as it is).
  """
  def with_repo(path, fun, opts \\ []) do
    {:ok, pid} =
      Repo.start_link(
        name: nil,
        database: path,
        pool: DBConnection.ConnectionPool,
        pool_size: 1,
        journal_mode: Keyword.get(opts, :journal, :delete)
      )

    previous = Repo.put_dynamic_repo(pid)

    try do
      fun.()
    after
      Repo.put_dynamic_repo(previous)
      Supervisor.stop(pid)
    end
  end

  @doc "Applies this version's migrations (all, or `to:` a version) to the repo of `with_repo/3`."
  def migrate(opts \\ []) do
    run_opts = if opts[:to], do: [to: opts[:to]], else: [all: true]

    Ecto.Migrator.run(
      Repo,
      AskDrive.Apps.Repos.migrations(),
      :up,
      run_opts ++ [dynamic_repo: Repo.get_dynamic_repo(), log: false]
    )
  end

  @doc """
  The schema as the migrations make it (tables, indexes, triggers and their SQL), leaving out
  SQLite's own tables and the vector tables, which AskDrive recreates at run time when the
  embedding size changes.
  """
  def schema do
    %{rows: rows} =
      Repo.query!("""
      SELECT type, name, tbl_name, sql FROM sqlite_master
      WHERE name NOT LIKE 'sqlite_%' AND name NOT LIKE 'vec_%' AND tbl_name NOT LIKE 'vec_%'
      ORDER BY type, name
      """)

    rows
  end

  @doc "A consistent copy of the repo's database (`VACUUM INTO`), WAL included."
  def vacuum_into(dest) do
    File.rm(dest)
    Repo.query!("VACUUM INTO '#{String.replace(dest, "'", "''")}'")
    :ok
  end
end

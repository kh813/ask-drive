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

  A table is compared by what it holds, not by its `CREATE TABLE` text: its columns sorted by
  name (type, NOT NULL, default, primary key), its foreign keys and its UNIQUE constraints.
  The order of the columns depends on the order the migrations ran in: a database that took
  a migration later than its timestamp (in the history squashed into v0.2.0) has the same
  columns in another order, and Ecto reads columns by name. Virtual tables, indexes,
  triggers and views keep their SQL.
  """
  def schema do
    %{rows: rows} =
      Repo.query!("""
      SELECT type, name, tbl_name, sql FROM sqlite_master
      WHERE name NOT LIKE 'sqlite_%' AND name NOT LIKE 'vec_%' AND tbl_name NOT LIKE 'vec_%'
      ORDER BY type, name
      """)

    Enum.map(rows, fn
      ["table", name, tbl, "CREATE TABLE" <> _] -> ["table", name, tbl, table_shape(name)]
      row -> row
    end)
  end

  defp table_shape(name) do
    q = ident(name)

    columns =
      Repo.query!("PRAGMA table_xinfo(#{q})").rows
      # [cid, name, type, notnull, dflt_value, pk, hidden]: without the position
      |> Enum.map(fn [_cid | rest] -> rest end)
      |> Enum.sort()

    foreign_keys =
      Repo.query!("PRAGMA foreign_key_list(#{q})").rows
      # [id, seq, table, from, to, on_update, on_delete, match]
      |> Enum.map(fn [_id | rest] -> rest end)
      |> Enum.sort()

    unique =
      Repo.query!("PRAGMA index_list(#{q})").rows
      # [seq, name, unique, origin, partial]: the constraints' own indexes (origin u / pk)
      |> Enum.filter(fn [_seq, _name, _unique, origin, _partial] -> origin != "c" end)
      |> Enum.map(fn [_seq, index, _unique, origin, _partial] ->
        cols =
          Repo.query!("PRAGMA index_info(#{ident(index)})").rows
          |> Enum.sort()
          |> Enum.map(fn [_seqno, _cid, col] -> col end)

        {origin, cols}
      end)
      |> Enum.sort()

    %{columns: columns, foreign_keys: foreign_keys, unique: unique}
  end

  defp ident(name), do: "\"" <> String.replace(name, "\"", "\"\"") <> "\""

  @doc "A consistent copy of the repo's database (`VACUUM INTO`), WAL included."
  def vacuum_into(dest) do
    File.rm(dest)
    Repo.query!("VACUUM INTO '#{String.replace(dest, "'", "''")}'")
    :ok
  end
end

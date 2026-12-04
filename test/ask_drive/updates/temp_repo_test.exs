defmodule AskDrive.Updates.TempRepoTest do
  use ExUnit.Case, async: false

  alias AskDrive.Repo
  alias AskDrive.Updates.TempRepo

  setup do
    dir = Path.join(System.tmp_dir!(), "askdrive_temprepo_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  defp schema_of(dir, name, statements) do
    TempRepo.with_repo(Path.join(dir, name), fn ->
      Enum.each(statements, &Repo.query!/1)
      TempRepo.schema()
    end)
  end

  @base [
    "CREATE TABLE parents (id INTEGER PRIMARY KEY)",
    "CREATE TABLE t (id INTEGER PRIMARY KEY, parent_id INTEGER REFERENCES parents(id), code TEXT UNIQUE)",
    "CREATE INDEX t_code ON t (code)"
  ]

  test "the same columns added in another order are the same schema (F-1515)", %{dir: dir} do
    a =
      schema_of(
        dir,
        "a.db",
        @base ++
          [
            "ALTER TABLE t ADD COLUMN x TEXT",
            "ALTER TABLE t ADD COLUMN y INTEGER DEFAULT 1 NOT NULL"
          ]
      )

    b =
      schema_of(
        dir,
        "b.db",
        @base ++
          [
            "ALTER TABLE t ADD COLUMN y INTEGER DEFAULT 1 NOT NULL",
            "ALTER TABLE t ADD COLUMN x TEXT"
          ]
      )

    assert a == b
  end

  test "a different column, default, foreign key or index is a different schema", %{dir: dir} do
    base = schema_of(dir, "base.db", @base ++ ["ALTER TABLE t ADD COLUMN x TEXT"])

    for {extra, i} <-
          Enum.with_index([
            ["ALTER TABLE t ADD COLUMN x INTEGER"],
            ["ALTER TABLE t ADD COLUMN x TEXT DEFAULT 'a'"],
            ["ALTER TABLE t ADD COLUMN z TEXT"],
            ["ALTER TABLE t ADD COLUMN x TEXT", "CREATE INDEX t_x ON t (x)"]
          ]) do
      refute schema_of(dir, "other#{i}.db", @base ++ extra) == base
    end

    refute schema_of(dir, "nofk.db", [
             "CREATE TABLE parents (id INTEGER PRIMARY KEY)",
             "CREATE TABLE t (id INTEGER PRIMARY KEY, parent_id INTEGER, code TEXT UNIQUE)",
             "CREATE INDEX t_code ON t (code)",
             "ALTER TABLE t ADD COLUMN x TEXT"
           ]) == base

    refute schema_of(dir, "nouniq.db", [
             "CREATE TABLE parents (id INTEGER PRIMARY KEY)",
             "CREATE TABLE t (id INTEGER PRIMARY KEY, parent_id INTEGER REFERENCES parents(id), code TEXT)",
             "CREATE INDEX t_code ON t (code)",
             "ALTER TABLE t ADD COLUMN x TEXT"
           ]) == base
  end
end

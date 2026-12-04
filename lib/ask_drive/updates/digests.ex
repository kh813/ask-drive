defmodule AskDrive.Updates.Digests do
  @moduledoc """
  The migrations' fingerprints (spec F-1514): the SHA-256 of each migration file, recorded in
  every database (`schema_migration_digests`) for the migrations applied to it.

  A fingerprint is recorded once, by the version that applied the migration (or, for a
  database older than fingerprints, by the first version that has them: its files then —
  decided 2026-12-04), and never overwritten. Coming back from an RC version, a stable version
  compares them with its own files (`AskDrive.Updates.DbGuard`): a migration the database has
  but the stable version doesn't (an RC's own), or one whose file changed since it was applied,
  means the database doesn't match the stable code.

  Works on the repo of the current process (`AskDrive.Repo`'s dynamic repo).
  """
  alias AskDrive.Repo

  @doc "The migrations of this version: `%{version => sha256 hex}`."
  def files do
    case :persistent_term.get({__MODULE__, :files}, nil) do
      nil ->
        map =
          Ecto.Migrator.migrations_path(Repo)
          |> Path.join("*.exs")
          |> Path.wildcard()
          |> Enum.flat_map(fn file ->
            case Integer.parse(Path.basename(file)) do
              {version, "_" <> _} -> [{version, digest(File.read!(file))}]
              _ -> []
            end
          end)
          |> Map.new()

        :persistent_term.put({__MODULE__, :files}, map)
        map

      map ->
        map
    end
  end

  @doc false
  def digest(content), do: :crypto.hash(:sha256, content) |> Base.encode16(case: :lower)

  @doc """
  Records the fingerprints of the applied migrations that have none yet (with this version's
  files). Quietly does nothing before the table exists.
  """
  def record(files \\ files()) do
    if table?() do
      applied = versions("SELECT version FROM schema_migrations")
      known = versions("SELECT version FROM schema_migration_digests")
      now = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()

      for v <- applied, not MapSet.member?(known, v), digest = files[v] do
        Repo.query!(
          "INSERT INTO schema_migration_digests (version, digest, recorded_at) VALUES (?, ?, ?)",
          [v, digest, now]
        )
      end
    end

    :ok
  end

  @doc """
  How the database differs from this version's migrations (spec F-1515 (1)): a list of
  `{:unknown, version}` (applied, but this version doesn't have it: an RC's own) and
  `{:changed, version}` (its file changed since it was applied). Empty when it matches.
  """
  def mismatches(files \\ files()) do
    applied = versions("SELECT version FROM schema_migrations")

    recorded =
      if table?() do
        %{rows: rows} = Repo.query!("SELECT version, digest FROM schema_migration_digests")
        Map.new(rows, fn [v, d] -> {v, d} end)
      else
        %{}
      end

    applied
    |> Enum.sort()
    |> Enum.flat_map(fn v ->
      cond do
        not Map.has_key?(files, v) -> [{:unknown, v}]
        recorded[v] && recorded[v] != files[v] -> [{:changed, v}]
        true -> []
      end
    end)
  end

  defp table? do
    match?(
      %{rows: [_ | _]},
      Repo.query!(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'schema_migration_digests'"
      )
    )
  end

  defp versions(sql) do
    %{rows: rows} = Repo.query!(sql)
    MapSet.new(rows, fn [v] -> v end)
  end
end
